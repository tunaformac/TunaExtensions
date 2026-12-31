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
    present: @escaping @MainActor (URL) -> InstallWindowModel = { image in
      InstallWindow.show(
        image: image, installer: Installer(), values: EasyInstallerSettings.current())
    }
  ) -> [CatalogAction] {
    [installAppAction(present: present)]
  }

  // MARK: Install App

  /// Opens the install window and returns a background task that lasts as long as the install, so Tuna's
  /// command queue is free and cancelling the task cancels the install (P7). The task is detached
  /// because the window itself shows progress, refusals and failures.
  static func installAppAction(
    present: @escaping @MainActor (URL) -> InstallWindowModel
  ) -> CatalogAction {
    let action = PredicateAwareAction(
      id: ID.installApp, title: "Install App", headlessEligibility: .requiresInterface
    ) { subject, _ in
      guard let image = diskImage(of: subject) else { return .failure("Choose a disk image") }
      let model = present(image)
      return .background(
        CommandBackgroundTask(title: "Install App", routing: .detached) {
          await model.waitForOutcome()
          return await model.completion
        })
    }
    action.systemSymbolName = "arrow.down.app"
    action.supportedSubjectTypes = [.file]
    action.subjectPredicate = { subject in subject.flatMap(diskImage(of:)) != nil }
    action.targetRequirement = .none
    action.executionPolicy = .dismiss
    return action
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
