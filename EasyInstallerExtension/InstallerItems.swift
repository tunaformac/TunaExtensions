import AppKit
import Foundation
import TunaKit

/// The installed app, returned as the result so it can be opened or revealed from Tuna.
final class InstalledAppItem: FileSystemEntity, @unchecked Sendable {
  let note: String?

  init(url: URL, note: String?) {
    self.note = note
    super.init(
      displayName: url.deletingPathExtension().lastPathComponent, url: url, kind: .package)
  }

  override var detail: String? { note ?? url.deletingLastPathComponent().path }
}

/// An app ready to replace an installed one. Nothing has moved yet: **Replace App** asks for
/// confirmation, then installs. An item nobody acts on leaves its staging copy, which the next
/// install removes once it is a day old.
final class PendingReplacementItem: CatalogItem, @unchecked Sendable {
  let prepared: PreparedInstall
  let allowFromAnywhere: Bool

  init(prepared: PreparedInstall, allowFromAnywhere: Bool) {
    self.prepared = prepared
    self.allowFromAnywhere = allowFromAnywhere
    super.init(
      id: "easyinstaller:pending:\(prepared.id)", title: "Replace \(prepared.displayName)",
      type: .entity)
    typeID = .pendingReplacement
  }

  override var detail: String? {
    let installed = prepared.existingVersion.map { "version \($0)" } ?? "a copy"
    return
      "\(prepared.destination.deletingLastPathComponent().path) already has \(installed). Press Enter to review."
  }

  override func image(size: Int) -> NSImage? {
    let icon = NSWorkspace.shared.icon(forFile: prepared.stagedApp.path)
    icon.size = NSSize(width: size, height: size)
    return icon
  }
}

extension TypeID {
  static let pendingReplacement = TypeID("com.tuna.type.easyinstaller.pending-replacement")
}

enum InstallerMessages {
  static func manual(_ reason: String, file: URL) -> CatalogMessageItem {
    CatalogMessageItem(
      title: "Opened \(file.lastPathComponent)",
      message: "\(reason), so Easy Installer opened it for you to finish by hand.",
      symbolName: "hand.raised",
      tintColor: .systemOrange
    )
  }

  /// A log-safe name for the failure: no file names or paths.
  static func logCategory(_ error: Error) -> String {
    guard let error = error as? InstallerError else { return String(describing: type(of: error)) }
    switch error {
    case .unsupportedFile: return "unsupportedFile"
    case .missingFile: return "missingFile"
    case .unreadableToolOutput(let tool): return "unreadableToolOutput(\(tool))"
    case .toolFailed(let tool, _): return "toolFailed(\(tool))"
    case .noMountPoint: return "noMountPoint"
    case .refused: return "refused"
    case .notAFolder: return "notAFolder"
    case .destinationNotWritable: return "destinationNotWritable"
    case .replaceFailed: return "replaceFailed"
    case .moveFailed: return "moveFailed"
    case .destinationChanged: return "destinationChanged"
    }
  }

  static func failure(_ error: Error) -> String {
    (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
  }

  static func installedNote(_ result: InstallResult, prepared: PreparedInstall) -> String {
    var parts = ["Installed in \(result.app.deletingLastPathComponent().path)"]
    if prepared.replacesExisting {
      parts.append("old version moved to Trash")
    }
    if case .unidentified = prepared.assessment {
      parts.append("unidentified developer allowed")
    }
    if result.trashedSource { parts.append("\(prepared.source.lastPathComponent) moved to Trash") }
    if result.sourceChanged {
      parts.append("\(prepared.source.lastPathComponent) changed since, so it was kept")
    }
    return parts.joined(separator: " · ")
  }
}
