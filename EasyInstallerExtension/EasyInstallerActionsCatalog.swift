import AppKit
import Foundation
import TunaKit

public final class EasyInstallerActionsCatalog: ActionCatalog {
  static let identifier = "easyinstaller.actions"

  enum ID {
    static let installApp = "install-app"
  }

  public let identifier: String
  public let name: String
  public private(set) lazy var actions: [CatalogAction] = Self.makeActions()

  public required init(definition: ActionCatalogDefinition) {
    identifier = definition.identifier
    name = definition.name
  }

  static func makeActions(
    installer: Installer = Installer(),
    settings: @escaping @Sendable () -> EasyInstallerSettings.Values = {
      EasyInstallerSettings.current()
    }
  ) -> [CatalogAction] {
    [installAppAction(installer: installer, settings: settings)]
  }

  // MARK: Install App

  static func installAppAction(
    installer: Installer, settings: @escaping @Sendable () -> EasyInstallerSettings.Values
  ) -> CatalogAction {
    let action = PredicateAwareAction(id: ID.installApp, title: "Install App") { subject, _ in
      guard let image = diskImage(of: subject) else { return .failure("Choose a disk image") }
      let chosen = settings()
      return .background(
        // Detached: the install runs without opening Tuna's shelf.
        CommandBackgroundTask(title: "Installing \(image.lastPathComponent)", routing: .detached) {
          await run(image: image, installer: installer, values: chosen)
        })
    }
    action.systemSymbolName = "arrow.down.app"
    action.supportedSubjectTypes = [.file]
    action.subjectPredicate = { subject in subject.flatMap(diskImage(of:)) != nil }
    action.targetRequirement = .none
    action.executionPolicy = .dismiss
    return action
  }

  /// Prepares, checks and installs. Apps from unidentified developers install only when the
  /// "Allow apps from anywhere" setting is on; damaged or revoked apps never do.
  nonisolated static func run(
    image: URL, installer: Installer, values: EasyInstallerSettings.Values
  ) async
    -> CommandTaskCompletion
  {
    do {
      let outcome = try await installer.prepare(source: image, installFolder: values.installFolder)
      switch outcome {
      case .openedManually(let reason):
        return .success(results: [InstallerMessages.manual(reason, file: image)])
      case .ready(let prepared):
        if let refusal = refusal(for: prepared, allowFromAnywhere: values.allowFromAnywhere) {
          installer.discard(prepared)
          return .failure(message: refusal)
        }
        let result: InstallResult
        do {
          result = try await installer.install(
            prepared, allowUnidentified: values.allowFromAnywhere,
            // Opening the app is the sign the install finished.
            openAfterInstall: true, trashSource: true)
        } catch {
          installer.discard(prepared)
          throw error
        }
        return .success(results: [
          InstalledAppItem(
            url: result.app, note: InstallerMessages.installedNote(result, prepared: prepared))
        ])
      }
    } catch is CancellationError {
      return .failure(message: "Install cancelled. Nothing was changed.")
    } catch {
      // The message names files, so only the kind of failure is logged (P5).
      AppLog.error(.plugins, "[EasyInstaller] install failed: \(InstallerMessages.logCategory(error))")
      return .failure(message: InstallerMessages.failure(error))
    }
  }

  /// Why an app is not installed, or nil when it may be.
  nonisolated static func refusal(for prepared: PreparedInstall, allowFromAnywhere: Bool)
    -> String?
  {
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

  // MARK: Subjects

  static func diskImage(of item: CatalogItem) -> URL? {
    guard let url = fileURL(of: item), DiskImage.isDiskImage(url) else { return nil }
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
      !isDirectory.boolValue
    else { return nil }
    return url
  }

  private static func fileURL(of item: CatalogItem) -> URL? {
    if let entity = item as? FileSystemEntity { return entity.url.standardizedFileURL }
    if let path = (item as? CatalogEntity)?.path, path.hasPrefix("/") {
      return URL(fileURLWithPath: path).standardizedFileURL
    }
    return item.existingFilesystemURL()?.standardizedFileURL
  }
}
