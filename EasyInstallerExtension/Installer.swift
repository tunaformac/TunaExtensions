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

  var errorDescription: String? {
    switch self {
    case .unsupportedFile(let name):
      return "\(name) is not a disk image"
    case .missingFile(let name): return "\(name) no longer exists"
    case .unreadableToolOutput(let tool): return "Couldn't read the output of \(tool)"
    case .toolFailed(let tool, let message): return "\(tool) failed: \(message)"
    case .noMountPoint: return "The disk image has no volume that macOS could open"
    case .refused(let reason): return "Not installed. \(reason)."
    case .notAFolder(let path): return "\(path) is not a folder"
    case .destinationNotWritable(let path):
      return "You can't write to \(path). Choose another folder in Easy Installer's settings."
    case .replaceFailed(let name, let message):
      return
        "Couldn't move the old \(name) to the Trash: \(message). If macOS blocked it, allow Tuna under App Management in System Settings > Privacy & Security."
    case .moveFailed(let name, let message):
      return "Couldn't install \(name): \(message)"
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

/// An app copied into Easy Installer's staging folder, checked, and ready to move into place.
struct PreparedInstall: Sendable, Equatable {
  var id: String
  var source: URL
  var stagingDirectory: URL
  var stagedApp: URL
  var destination: URL
  var displayName: String
  var version: String?
  var existingVersion: String?
  var replacesExisting: Bool
  var assessment: Assessment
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

  func prepare(source: URL, installFolder: URL) async throws -> PrepareOutcome {
    let fileManager = FileManager.default
    guard DiskImage.isDiskImage(source) else {
      throw InstallerError.unsupportedFile(source.lastPathComponent)
    }
    guard fileManager.fileExists(atPath: source.path) else {
      throw InstallerError.missingFile(source.lastPathComponent)
    }
    try checkFolder(installFolder)
    removeStaleStaging()

    return try await prepareDiskImage(source, installFolder: installFolder)
  }

  private func prepareDiskImage(_ image: URL, installFolder: URL) async throws -> PrepareOutcome {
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
      var staging: URL?
      do {
        let folder = try makeStagingDirectory()
        staging = folder
        let staged = folder.appendingPathComponent(app.lastPathComponent, isDirectory: true)
        try await run(Tool.ditto, [app.path, staged.path], timeout: Timeouts.copy)
        await detach(mountPoint)
        try Task.checkCancellation()
        return .ready(
          try await check(
            staged, source: image, staging: folder, installFolder: installFolder))
      } catch {
        await detach(mountPoint)
        if let staging { try? FileManager.default.removeItem(at: staging) }
        throw error
      }
    }
  }

  private func check(_ app: URL, source: URL, staging: URL, installFolder: URL) async throws
    -> PreparedInstall
  {
    let assessment = try await assess(app)
    let destination = installFolder.appendingPathComponent(
      app.lastPathComponent, isDirectory: true)
    let info = Self.infoDictionary(of: app)
    let existingInfo = Self.infoDictionary(of: destination)
    let replaces = FileManager.default.fileExists(atPath: destination.path)
    return PreparedInstall(
      id: staging.lastPathComponent,
      source: source,
      stagingDirectory: staging,
      stagedApp: app,
      destination: destination,
      displayName: (info?["CFBundleDisplayName"] as? String)
        ?? (info?["CFBundleName"] as? String)
        ?? app.deletingPathExtension().lastPathComponent,
      version: info?["CFBundleShortVersionString"] as? String,
      existingVersion: replaces ? existingInfo?["CFBundleShortVersionString"] as? String : nil,
      replacesExisting: replaces,
      assessment: assessment
    )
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

    if fileManager.fileExists(atPath: prepared.destination.path) {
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
    if trashSource, fileManager.fileExists(atPath: prepared.source.path) {
      trashed = (try? workspace.trash(prepared.source)) != nil
    }
    var opened = false
    if openAfterInstall {
      opened = await workspace.launchApp(prepared.destination)
    }
    return InstallResult(app: prepared.destination, opened: opened, trashedSource: trashed)
  }

  func discard(_ prepared: PreparedInstall) {
    try? FileManager.default.removeItem(at: prepared.stagingDirectory)
  }

  static func isQuarantined(_ url: URL) -> Bool {
    getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0) >= 0
  }

  // MARK: Tools

  func assess(_ app: URL) async throws -> Assessment {
    let codesign = try await shell.run(
      Tool.codesign, ["--verify", "--deep", "--strict", app.path], timeout: Timeouts.assess)
    let spctl = try await shell.run(
      Tool.spctl, ["--assess", "-vv", "--type", "execute", app.path], timeout: Timeouts.assess)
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

  private func attach(_ image: URL) async throws -> URL {
    let result = try await run(
      Tool.hdiutil,
      ["attach", "-nobrowse", "-readonly", "-noautoopen", "-plist", image.path],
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
