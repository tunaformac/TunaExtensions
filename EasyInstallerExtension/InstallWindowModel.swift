import AppKit
import Foundation
import Observation
import TunaKit

/// One install, from opening the disk image to opening the app, as its window shows it.
@MainActor @Observable
final class InstallWindowModel {
  enum State: Equatable {
    case working(InstallStep)
    /// The app is already installed. Nothing has moved; replacing it needs a yes.
    case confirming
    case cancelling
    case installed(note: String)
    case stopped(title: String, message: String)
  }

  enum Key { case enter, escape }

  let image: URL
  private(set) var state = State.working(.opening) {
    didSet { if isFinished { reportOutcome() } }
  }
  private(set) var prepared: PreparedInstall?
  /// The app's name once the image is open; the image's until then.
  private(set) var name: String
  private(set) var version: String?
  private(set) var icon: NSImage

  /// Closes the window.
  @ObservationIgnored var close: () -> Void = {}
  @ObservationIgnored private let installer: Installer
  @ObservationIgnored private let values: EasyInstallerSettings.Values
  @ObservationIgnored private let closeDelay: Duration
  @ObservationIgnored private var work: Task<Void, Never>?
  @ObservationIgnored private var isClosed = false
  @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []

  init(
    image: URL, installer: Installer, values: EasyInstallerSettings.Values,
    closeDelay: Duration = .seconds(1.5)
  ) {
    self.image = image
    self.installer = installer
    self.values = values
    self.closeDelay = closeDelay
    name = image.lastPathComponent
    icon = NSWorkspace.shared.icon(forFile: image.path)
  }

  // MARK: Install

  /// Prepares, checks and installs. Apps from unidentified developers install only when the
  /// "Allow apps from anywhere" setting is on; damaged or revoked apps never do. When an app with
  /// the same name is already installed, nothing moves until the person confirms.
  func start() {
    work = Task { await prepare() }
  }

  func waitForWork() async { await work?.value }

  /// Whether the window only shows a result. Running Install App again then starts over.
  var isFinished: Bool {
    switch state {
    case .installed, .stopped: true
    case .working, .confirming, .cancelling: false
    }
  }

  /// Waits until the app is installed, the install stopped, or the window closed. Cancelling the wait
  /// cancels the install.
  func waitForOutcome() async {
    await withTaskCancellationHandler {
      if isFinished || isClosed { return }
      await withCheckedContinuation { waiting.append($0) }
    } onCancel: {
      Task { @MainActor in if !self.isFinished { self.handle(.escape) } }
    }
  }

  /// How Tuna records the install.
  var completion: CommandTaskCompletion {
    if case .stopped(Self.notInstalled, let message) = state { return .failure(message: message) }
    return .successWithoutResult()
  }

  private func reportOutcome() {
    waiting.forEach { $0.resume() }
    waiting = []
  }

  private func prepare() async {
    let outcome: PrepareOutcome
    do {
      outcome = try await installer.prepare(
        source: image, installFolder: values.installFolder,
        onFound: { [weak self] app in await self?.show(app) },
        onStep: { [weak self] step in await self?.show(step) })
    } catch {
      return fail(error)
    }
    switch outcome {
    case .openedManually(let reason):
      state = .stopped(
        title: "Finish by Hand",
        message: "\(reason), so Easy Installer opened \(image.lastPathComponent) for you.")
    case .ready(let prepared):
      guard !Task.isCancelled else {
        await installer.discard(prepared)
        return fail(CancellationError())
      }
      self.prepared = prepared
      if let refusal = InstallerMessages.refusal(
        for: prepared, allowFromAnywhere: values.allowFromAnywhere)
      {
        await installer.discard(prepared)
        state = .stopped(title: Self.notInstalled, message: refusal)
      } else if prepared.replacesExisting {
        state = .confirming
      } else {
        await install(prepared)
      }
    }
  }

  /// The person confirmed. `Installer` replaces only the copy shown in the window: if it changed
  /// since, nothing moves.
  func replace() {
    guard state == .confirming, let prepared else { return }
    state = .working(.installing)
    work = Task { await install(prepared) }
  }

  /// Moves a prepared app into place, trashes the disk image and opens the app.
  private func install(_ prepared: PreparedInstall) async {
    state = .working(.installing)
    do {
      let result = try await installer.install(
        prepared, allowUnidentified: values.allowFromAnywhere, openAfterInstall: true,
        trashSource: true)
      state = .installed(note: InstallerMessages.installedNote(result, prepared: prepared))
      // The app opening is the sign it worked. Stay only when there is something to read.
      guard result.opened, !result.sourceChanged, result.sourceTrashError == nil else { return }
      try? await Task.sleep(for: closeDelay)
      if !Task.isCancelled { close() }
    } catch {
      await installer.discard(prepared)
      fail(error)
    }
  }

  /// Reads the app's own icon file. The first time macOS sees an app, `NSWorkspace` returns a blank
  /// stand-in, and every app here is new.
  static func icon(of app: URL) -> NSImage {
    if let name = Installer.infoDictionary(of: app)?["CFBundleIconFile"] as? String {
      let file = app.appendingPathComponent("Contents/Resources/\(name)")
      let icns = file.pathExtension.isEmpty ? file.appendingPathExtension("icns") : file
      if let image = NSImage(contentsOf: icns) { return image }
    }
    return NSWorkspace.shared.icon(forFile: app.path)
  }

  private func show(_ app: URL) {
    let info = Installer.infoDictionary(of: app)
    name = Installer.displayName(of: app, info: info)
    version = info?["CFBundleShortVersionString"] as? String
    icon = Self.icon(of: app)
  }

  private func show(_ step: InstallStep) {
    if case .working = state { state = .working(step) }
  }

  private static let notInstalled = "Not Installed"

  private func fail(_ error: Error) {
    // Only the person cancels, and they already know.
    if error is CancellationError { return close() }
    // The message names files, so only the kind of failure is logged (P5).
    AppLog.error(.plugins, "[EasyInstaller] install failed: \(InstallerMessages.logCategory(error))")
    state = .stopped(title: Self.notInstalled, message: InstallerMessages.failure(error))
  }

  // MARK: Keys and closing

  func handle(_ key: Key) {
    switch (state, key) {
    // The system's dialog asks, and Return must not answer it.
    case (.confirming, .enter): break
    // Files are moving, and that is quick: there is nothing left to cancel.
    case (.working(.installing), _), (.cancelling, _), (.working, .enter): break
    case (.working, .escape):
      // Takes effect when the tool that is running finishes.
      state = .cancelling
      work?.cancel()
    case (.confirming, .escape), (.installed, _), (.stopped, _): close()
    }
  }

  /// However the window closed, an unfinished install stops and leaves no staging copy.
  func windowClosed() {
    isClosed = true
    work?.cancel()
    if state == .confirming, let prepared {
      state = .cancelling
      work = Task { await installer.discard(prepared) }
    }
    reportOutcome()
  }
}
