import AppKit
import Foundation
import TunaKit

enum InstallerError: LocalizedError, Equatable {
  case unsupportedFile(String)
  case missingFile(String)
  case unreadableToolOutput(String)
  case toolFailed(tool: String, message: String)
  case noMountPoint
  case refused(String)
  case notAFolder(String)
  case destinationNotWritable(String)
  case replaceFailed(name: String, message: String)
  case moveFailed(name: String, message: String)
  case destinationChanged(name: String, folder: String)

  var errorDescription: String? {
    switch self {
    case .unsupportedFile(let name):
      return "\(name) is not a disk image"
    case .missingFile(let name): return "\(name) no longer exists"
    case .unreadableToolOutput(let tool): return "Couldn't read the output of \(tool)"
    case .toolFailed(let tool, let message): return "\(tool) failed: \(message)"
    case .noMountPoint: return "The disk image has no volume that macOS could open"
    case .refused(let reason): return "\(reason)."
    case .notAFolder(let path): return "\(path) is not a folder"
    case .destinationNotWritable(let path):
      return "You can't write to \(path). Choose another folder in Easy Installer's settings."
    case .replaceFailed(let name, let message):
      return
        "Couldn't move the old \(name) to the Trash: \(message). If macOS blocked it, allow Tuna under App Management in System Settings > Privacy & Security."
    case .moveFailed(let name, let message):
      return "Couldn't install \(name): \(message)"
    case .destinationChanged(let name, let folder):
      return
        "\(name) in \(folder) changed after Easy Installer checked it, so nothing was moved. Run Install App again to review what's there now."
    }
  }
}

enum DiskImage {
  static func isDiskImage(_ url: URL) -> Bool { url.pathExtension.lowercased() == "dmg" }
}

/// The apps and installer packages at the top of a mounted volume.
struct BundleContents: Equatable, Sendable {
  var apps: [URL]
  var packages: [URL]

  enum Plan: Equatable, Sendable {
    case installApp(URL)
    case manual(reason: String)
  }

  /// Installs only when the choice is unambiguous: exactly one app and no installer package.
  var plan: Plan {
    switch (apps.count, packages.count) {
    case (1, 0): return .installApp(apps[0])
    case (0, 0): return .manual(reason: "It contains no app")
    case (_, 0): return .manual(reason: "It contains \(apps.count) apps")
    default: return .manual(reason: "It contains an installer package")
    }
  }

  /// Lists `folder`. Symbolic links (such as the usual `Applications` alias) and hidden items are
  /// skipped.
  static func scan(_ folder: URL, fileManager: FileManager = .default) -> BundleContents {
    let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey]
    let entries =
      (try? fileManager.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
    let visible = entries.filter { url in
      let values = try? url.resourceValues(forKeys: Set(keys))
      return values?.isSymbolicLink != true
    }.sorted { $0.lastPathComponent < $1.lastPathComponent }

    let apps = visible.filter { $0.pathExtension.lowercased() == "app" }
    let packages = visible.filter { ["pkg", "mpkg"].contains($0.pathExtension.lowercased()) }
    return BundleContents(apps: apps, packages: packages)
  }
}

/// Identifies one particular copy of a file or app, so a later step can tell whether something else
/// has taken its place. Extended attributes and access times are left out: opening an app or
/// mounting an image can change those.
struct FileFingerprint: Sendable, Equatable {
  struct Entry: Sendable, Equatable {
    var device: Int32
    var inode: UInt64
    /// Zero for folders, whose size and date change with unrelated items such as `.DS_Store`.
    var size: Int64
    var modifiedSeconds: Int
    var modifiedNanoseconds: Int

    init?(_ url: URL) {
      var info = stat()
      guard lstat(url.path, &info) == 0 else { return nil }
      let isFolder = info.st_mode & S_IFMT == S_IFDIR
      device = info.st_dev
      inode = info.st_ino
      size = isFolder ? 0 : info.st_size
      modifiedSeconds = isFolder ? 0 : info.st_mtimespec.tv_sec
      modifiedNanoseconds = isFolder ? 0 : info.st_mtimespec.tv_nsec
    }
  }

  var item: Entry
  /// The parts of an app that an update in place rewrites, by path inside the bundle.
  var parts: [String: Entry] = [:]
  var bundleIdentifier: String?
  var version: String?
  var build: String?

  /// Nil when nothing exists at `url`.
  static func file(at url: URL) -> FileFingerprint? {
    Entry(url).map { FileFingerprint(item: $0) }
  }

  /// Nil when nothing exists at `url`.
  static func app(at url: URL) -> FileFingerprint? {
    guard var fingerprint = file(at: url) else { return nil }
    var paths = ["Contents", "Contents/Info.plist", "Contents/_CodeSignature/CodeResources"]
    let info = Installer.infoDictionary(of: url)
    if let executable = info?["CFBundleExecutable"] as? String {
      paths.append("Contents/MacOS/\(executable)")
    }
    for path in paths {
      fingerprint.parts[path] = Entry(url.appendingPathComponent(path))
    }
    fingerprint.bundleIdentifier = info?["CFBundleIdentifier"] as? String
    fingerprint.version = info?["CFBundleShortVersionString"] as? String
    fingerprint.build = info?["CFBundleVersion"] as? String
    return fingerprint
  }
}

/// An app copied into Easy Installer's staging folder, checked, and ready to move into place.
struct PreparedInstall: Sendable, Equatable {
  var id: String
  var source: URL
  var stagingDirectory: URL
  var stagedApp: URL
  var destination: URL
  var displayName: String
  var version: String?
  /// The disk image the app was copied from. Only this copy may go to the Trash.
  var sourceFingerprint: FileFingerprint?
  /// The installed copy found while preparing, or nil when there was none. Only this copy may be
  /// replaced.
  var existing: FileFingerprint?
  var assessment: Assessment

  var replacesExisting: Bool { existing != nil }
  var existingVersion: String? { existing?.version }
}

/// Where an install is, for the window.
enum InstallStep: Sendable, Equatable {
  case opening, copying, checking, installing

  var title: String {
    switch self {
    case .opening: "Opening the disk image…"
    case .copying: "Copying the app…"
    case .checking: "Checking the app with macOS…"
    case .installing: "Moving the app into place…"
    }
  }
}

enum PrepareOutcome: Sendable {
  case ready(PreparedInstall)
  /// Easy Installer opened the file the usual way, because it couldn't install it safely.
  case openedManually(reason: String)
}

struct InstallResult: Sendable, Equatable {
  var app: URL
  var opened: Bool
  var trashedSource: Bool
  /// A different file took the disk image's place, so it was kept.
  var sourceChanged: Bool
}

/// Opens files and apps. Tests record the calls instead.
struct InstallerWorkspace: Sendable {
  var open: @Sendable (URL) async -> Bool
  var launchApp: @Sendable (URL) async -> Bool
  var trash: @Sendable (URL) throws -> Void = { url in
    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
  }

  static let live = InstallerWorkspace(
    open: { url in await MainActor.run { NSWorkspace.shared.open(url) } },
    launchApp: { url in
      await withCheckedContinuation { continuation in
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
          continuation.resume(returning: error == nil)
        }
      }
    }
  )
}

struct Installer: Sendable {
  var shell: InstallerShell = LiveInstallerShell()
  var workspace: InstallerWorkspace = .live
  var stagingRoot: URL = Installer.defaultStagingRoot

  static var defaultStagingRoot: URL {
    RuntimeEnvironment.cachesDirectory()
      .appendingPathComponent(EasyInstallerSettings.bundleIdentifier, isDirectory: true)
      .appendingPathComponent("Staging", isDirectory: true)
  }

  /// Staging folders older than this are left over from an install nobody finished.
  static let staleStagingAge: TimeInterval = 24 * 60 * 60

  // MARK: Prepare

  typealias StepHandler = @Sendable (InstallStep) async -> Void
  /// Gets the app on the mounted image, before it is copied or checked.
  typealias FoundHandler = @Sendable (URL) async -> Void

  func prepare(
    source: URL, installFolder: URL, onFound: FoundHandler = { _ in },
    onStep: StepHandler = { _ in }
  ) async throws -> PrepareOutcome {
    let fileManager = FileManager.default
    guard DiskImage.isDiskImage(source) else {
      throw InstallerError.unsupportedFile(source.lastPathComponent)
    }
    guard fileManager.fileExists(atPath: source.path) else {
      throw InstallerError.missingFile(source.lastPathComponent)
    }
    try checkFolder(installFolder)
    removeStaleStaging()

    return try await prepareDiskImage(
      source, installFolder: installFolder, onFound: onFound, onStep: onStep)
  }

  private func prepareDiskImage(
    _ image: URL, installFolder: URL, onFound: FoundHandler, onStep: StepHandler
  ) async throws -> PrepareOutcome {
    // Taken before the image is read, so a swap at any later point is noticed.
    let sourceFingerprint = FileFingerprint.file(at: image)
    let info = try await imageInfo(image)
    if info.hasLicenseAgreement {
      return await openManually(image, reason: "It shows a license agreement")
    }
    if info.isEncrypted {
      return await openManually(image, reason: "It is password-protected")
    }

    let mountPoint = try await attach(image)
    let contents = BundleContents.scan(mountPoint)
    switch contents.plan {
    case .manual(let reason):
      await detach(mountPoint)
      return await openManually(image, reason: reason)
    case .installApp(let app):
      let folder: URL
      let staged: URL
      do {
        try Task.checkCancellation()
        await onFound(app)
        await onStep(.copying)
        folder = try makeStagingDirectory()
        staged = folder.appendingPathComponent(app.lastPathComponent, isDirectory: true)
        do {
          try await run(Tool.ditto, [app.path, staged.path], timeout: Timeouts.copy)
        } catch {
          try? FileManager.default.removeItem(at: folder)
          throw error
        }
      } catch {
        await detach(mountPoint)
        throw error
      }
      // The copy is all the check needs, so the image can unmount meanwhile.
      async let detached: Void = detach(mountPoint)
      do {
        try Task.checkCancellation()
        await onStep(.checking)
        let prepared = try await check(
          staged, source: image, sourceFingerprint: sourceFingerprint, staging: folder,
          installFolder: installFolder)
        await detached
        return .ready(prepared)
      } catch {
        await detached
        try? FileManager.default.removeItem(at: folder)
        throw error
      }
    }
  }

  private func check(
    _ app: URL, source: URL, sourceFingerprint: FileFingerprint?, staging: URL, installFolder: URL
  ) async throws -> PreparedInstall {
    let assessment = try await assess(app, from: source)
    let destination = installFolder.appendingPathComponent(
      app.lastPathComponent, isDirectory: true)
    let info = Self.infoDictionary(of: app)
    return PreparedInstall(
      id: staging.lastPathComponent,
      source: source,
      stagingDirectory: staging,
      stagedApp: app,
      destination: destination,
      displayName: Self.displayName(of: app, info: info),
      version: info?["CFBundleShortVersionString"] as? String,
      sourceFingerprint: sourceFingerprint,
      existing: FileFingerprint.app(at: destination),
      assessment: assessment
    )
  }

  static func displayName(of app: URL, info: [String: Any]?) -> String {
    (info?["CFBundleDisplayName"] as? String)
      ?? (info?["CFBundleName"] as? String)
      ?? app.deletingPathExtension().lastPathComponent
  }

  /// Reads Info.plist directly. `Bundle(url:)` caches by path, so it would report the old version
  /// of an app replaced while Tuna runs.
  static func infoDictionary(of app: URL) -> [String: Any]? {
    let plist = app.appendingPathComponent("Contents/Info.plist")
    guard let data = try? Data(contentsOf: plist) else { return nil }
    return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
  }

  // MARK: Install

  /// Moves a prepared app into place. `allowUnidentified` removes the quarantine flag so macOS opens
  /// an app from an unidentified developer; it is only set after the person confirmed it.
  ///
  /// Stops before moving anything when the destination no longer holds what `prepare` found there:
  /// another copy, an updated one, none, or one where there was none.
  func install(
    _ prepared: PreparedInstall, allowUnidentified: Bool, openAfterInstall: Bool,
    trashSource: Bool
  ) async throws -> InstallResult {
    guard prepared.assessment.allowsInstall else {
      try? FileManager.default.removeItem(at: prepared.stagingDirectory)
      throw InstallerError.refused(prepared.assessment.summary)
    }
    let fileManager = FileManager.default
    guard fileManager.fileExists(atPath: prepared.stagedApp.path) else {
      throw InstallerError.missingFile(prepared.stagedApp.lastPathComponent)
    }
    // Last point to stop: after this, files move.
    try Task.checkCancellation()

    guard FileFingerprint.app(at: prepared.destination) == prepared.existing else {
      throw InstallerError.destinationChanged(
        name: prepared.destination.lastPathComponent,
        folder: prepared.destination.deletingLastPathComponent().path)
    }
    if prepared.replacesExisting {
      do {
        try workspace.trash(prepared.destination)
      } catch {
        throw InstallerError.replaceFailed(
          name: prepared.destination.lastPathComponent, message: error.localizedDescription)
      }
    }
    do {
      try fileManager.moveItem(at: prepared.stagedApp, to: prepared.destination)
    } catch {
      throw InstallerError.moveFailed(
        name: prepared.destination.lastPathComponent, message: error.localizedDescription)
    }
    try? fileManager.removeItem(at: prepared.stagingDirectory)

    if allowUnidentified, case .unidentified = prepared.assessment {
      try await removeQuarantine(prepared.destination)
    }

    var trashed = false
    var sourceChanged = false
    if trashSource, let source = FileFingerprint.file(at: prepared.source) {
      if source == prepared.sourceFingerprint {
        trashed = (try? workspace.trash(prepared.source)) != nil
      } else {
        sourceChanged = true
      }
    }
    var opened = false
    if openAfterInstall {
      opened = await workspace.launchApp(prepared.destination)
    }
    return InstallResult(
      app: prepared.destination, opened: opened, trashedSource: trashed,
      sourceChanged: sourceChanged)
  }

  func discard(_ prepared: PreparedInstall) {
    try? FileManager.default.removeItem(at: prepared.stagingDirectory)
  }

  static func isQuarantined(_ url: URL) -> Bool {
    getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0) >= 0
  }

  // MARK: Tools

  func assess(_ app: URL, from image: URL) async throws -> Assessment {
    async let signature = shell.run(
      Tool.codesign, ["--verify", "--deep", "--strict", app.path], timeout: Timeouts.assess)
    async let gatekeeper = shell.run(
      Tool.spctl, ["--assess", "-vv", "--type", "execute", app.path], timeout: Timeouts.assess)
    let (codesign, spctl) = try await (signature, gatekeeper)
    // Nothing in an unsigned app shows whether it is intact, so here the image's checksum is needed.
    if AssessmentParser.isUnsigned(codesign) {
      let checksum = try await shell.run(
        Tool.hdiutil, ["verify", image.path, "-quiet"], timeout: Timeouts.attach)
      guard checksum.succeeded else { return .refused(reason: "The disk image is damaged") }
    }
    return AssessmentParser.assessment(codesign: codesign, spctl: spctl)
  }

  private func imageInfo(_ image: URL) async throws -> DiskImageInfo {
    let encryption = try await run(
      Tool.hdiutil, ["isencrypted", "-plist", image.path], timeout: Timeouts.quick)
    if try DiskImageParser.isEncrypted(
      fromPlist: DiskImageParser.plistData(from: encryption.standardOutput))
    {
      return DiskImageInfo(hasLicenseAgreement: false, isEncrypted: true)
    }
    let result = try await run(
      Tool.hdiutil, ["imageinfo", "-plist", image.path], timeout: Timeouts.quick)
    return try DiskImageParser.imageInfo(
      fromPlist: DiskImageParser.plistData(from: result.standardOutput))
  }

  /// Skips the image's checksum, which means reading all of it and is most of the wait. `codesign`
  /// checks every file of a signed app after the copy, so a damaged one is still refused, and `assess`
  /// checks the image when the app is unsigned.
  private func attach(_ image: URL) async throws -> URL {
    let result = try await run(
      Tool.hdiutil,
      ["attach", "-noverify", "-nobrowse", "-readonly", "-noautoopen", "-plist", image.path],
      timeout: Timeouts.attach)
    let mountPoints = try DiskImageParser.mountPoints(
      fromAttachPlist: DiskImageParser.plistData(from: result.standardOutput))
    guard let mountPoint = mountPoints.first else { throw InstallerError.noMountPoint }
    return mountPoint
  }

  private func detach(_ mountPoint: URL) async {
    let result = try? await shell.run(
      Tool.hdiutil, ["detach", mountPoint.path, "-quiet"], timeout: Timeouts.detach)
    if result?.succeeded != true {
      _ = try? await shell.run(
        Tool.hdiutil, ["detach", mountPoint.path, "-force", "-quiet"], timeout: Timeouts.detach)
    }
  }

  private func removeQuarantine(_ app: URL) async throws {
    try await run(Tool.xattr, ["-dr", "com.apple.quarantine", app.path], timeout: Timeouts.quick)
  }

  @discardableResult
  private func run(_ tool: String, _ arguments: [String], timeout: TimeInterval) async throws
    -> CLIProcessResult
  {
    let result = try await shell.run(tool, arguments, timeout: timeout)
    guard result.succeeded else {
      throw InstallerError.toolFailed(
        tool: URL(fileURLWithPath: tool).lastPathComponent,
        message: result.preferredErrorMessage)
    }
    return result
  }

  private func openManually(_ file: URL, reason: String) async -> PrepareOutcome {
    _ = await workspace.open(file)
    return .openedManually(reason: reason)
  }

  // MARK: Folders

  private func checkFolder(_ folder: URL) throws {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
      isDirectory.boolValue
    else { throw InstallerError.notAFolder(folder.path) }
    guard FileManager.default.isWritableFile(atPath: folder.path) else {
      throw InstallerError.destinationNotWritable(folder.path)
    }
  }

  private func makeStagingDirectory() throws -> URL {
    let folder = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  func removeStaleStaging(now: Date = Date()) {
    let fileManager = FileManager.default
    guard
      let entries = try? fileManager.contentsOfDirectory(
        at: stagingRoot, includingPropertiesForKeys: [.creationDateKey])
    else { return }
    for entry in entries {
      let created = (try? entry.resourceValues(forKeys: [.creationDateKey]))?.creationDate
      if let created, now.timeIntervalSince(created) > Self.staleStagingAge {
        try? fileManager.removeItem(at: entry)
      }
    }
  }
}
