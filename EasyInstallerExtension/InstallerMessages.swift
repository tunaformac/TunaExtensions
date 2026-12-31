import Foundation

enum InstallerMessages {
  /// Why an app is not installed, or nil when it may be.
  static func refusal(for prepared: PreparedInstall, allowFromAnywhere: Bool) -> String? {
    switch prepared.assessment {
    case .trusted:
      return nil
    case .unidentified(let reason):
      return allowFromAnywhere
        ? nil
        : "\(prepared.displayName) is from an unidentified developer (\(reason)). To install it, turn on \"Allow apps from anywhere\" in Easy Installer's settings."
    case .refused(let reason):
      return InstallerError.refused(reason).errorDescription
    }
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
    case .notRestored: return "notRestored"
    case .detachFailed: return "detachFailed"
    case .openFailed: return "openFailed"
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
    if let error = result.sourceTrashError {
      parts.append("\(prepared.source.lastPathComponent) couldn't go to the Trash: \(error)")
    }
    if result.sourceChanged {
      parts.append("\(prepared.source.lastPathComponent) changed since, so it was kept")
    }
    if !result.opened { parts.append("it couldn't be opened") }
    return parts.joined(separator: " · ")
  }
}
