import AppKit
import Foundation
import TunaKit

public final class EasyInstallerActionsCatalog: ActionCatalog {
  static let identifier = "easyinstaller.actions"

  enum ID {
    static let installApp = "install-app"
    static let replaceApp = "replace-app"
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
    [
      installAppAction(installer: installer, settings: settings),
      replaceAppAction(installer: installer),
    ]
  }

  // MARK: Install App

  static func installAppAction(
    installer: Installer, settings: @escaping @Sendable () -> EasyInstallerSettings.Values
  ) -> CatalogAction {
    let action = PredicateAwareAction(id: ID.installApp, title: "Install App") { subject, _ in
      guard let image = diskImage(of: subject) else { return .failure("Choose a disk image") }
      let chosen = settings()
      // Shelf routing, so refusals, failures and manual-open reasons reach the person.
      return .background(
        CommandBackgroundTask(title: "Installing \(image.lastPathComponent)") {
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
  /// "Allow apps from anywhere" setting is on; damaged or revoked apps never do. When an app with
  /// the same name is already installed, nothing moves: the result is a **Replace** item that asks
  /// for confirmation first.
  nonisolated static func run(
    image: URL, installer: Installer, values: EasyInstallerSettings.Values
  ) async
    -> CommandTaskCompletion
  {
    let outcome: PrepareOutcome
    do {
      outcome = try await installer.prepare(source: image, installFolder: values.installFolder)
    } catch {
      return failure(error)
    }
    switch outcome {
    case .openedManually(let reason):
      return .success(results: [InstallerMessages.manual(reason, file: image)])
    case .ready(let prepared):
      if let refusal = refusal(for: prepared, allowFromAnywhere: values.allowFromAnywhere) {
        installer.discard(prepared)
        return .failure(message: refusal)
      }
      if prepared.replacesExisting {
        return .success(results: [
          PendingReplacementItem(prepared: prepared, allowFromAnywhere: values.allowFromAnywhere)
        ])
      }
      return await finish(prepared, installer: installer, allowFromAnywhere: values.allowFromAnywhere)
    }
  }

  /// Moves a prepared app into place, trashes the disk image and opens the app.
  nonisolated static func finish(
    _ prepared: PreparedInstall, installer: Installer, allowFromAnywhere: Bool
  ) async -> CommandTaskCompletion {
    do {
      let result = try await installer.install(
        prepared, allowUnidentified: allowFromAnywhere,
        // Opening the app is the sign the install finished.
        openAfterInstall: true, trashSource: true)
      return .success(results: [
        InstalledAppItem(
          url: result.app, note: InstallerMessages.installedNote(result, prepared: prepared))
      ])
    } catch {
      installer.discard(prepared)
      return failure(error)
    }
  }

  private nonisolated static func failure(_ error: Error) -> CommandTaskCompletion {
    if error is CancellationError {
      return .failure(message: "Install cancelled. Nothing was changed.")
    }
    // The message names files, so only the kind of failure is logged (P5).
    AppLog.error(.plugins, "[EasyInstaller] install failed: \(InstallerMessages.logCategory(error))")
    return .failure(message: InstallerMessages.failure(error))
  }

  // MARK: Replace App

  /// Runs on the Replace item from a finished Install App. Replacing moves the installed app to
  /// the Trash, so it goes through Tuna's confirmation first (P8).
  static func replaceAppAction(installer: Installer) -> CatalogAction {
    let action = PredicateAwareAction(id: ID.replaceApp, title: "Replace App") { subject, _ in
      guard let pending = subject as? PendingReplacementItem else {
        return .failure("Install the disk image first")
      }
      return .review(replacementReview(for: pending, installer: installer))
    }
    action.systemSymbolName = "arrow.triangle.2.circlepath"
    action.supportedSubjectTypes = [.pendingReplacement]
    action.subjectPredicate = { $0 is PendingReplacementItem }
    action.targetRequirement = .none
    action.executionPolicy = .keepVisible
    return action
  }

  static func replacementReview(for pending: PendingReplacementItem, installer: Installer)
    -> ActionReviewSession
  {
    let prepared = pending.prepared
    let allow = pending.allowFromAnywhere
    let existing = prepared.existingVersion.map { "Version \($0)" } ?? "The installed copy"
    return ActionReviewSession(
      presentation: ActionReviewPresentation(
        title: "Replace \(prepared.displayName)?",
        message:
          "\(prepared.destination.lastPathComponent) is already in \(prepared.destination.deletingLastPathComponent().path). The installed copy moves to the Trash, then \(prepared.source.lastPathComponent) does too.",
        sections: [
          ActionReviewSection(
            id: "replace",
            title: "Moves to the Trash",
            rows: [
              ActionReviewRow(
                id: prepared.id,
                title: prepared.destination.lastPathComponent,
                detail: "\(existing), replaced by \(prepared.version.map { "version \($0)" } ?? "the new copy")"
              )
            ]
          )
        ],
        confirmButtonTitle: "Replace",
        isDestructive: true
      )
    ) { response in
      guard case .confirm = response else {
        installer.discard(prepared)
        return .success
      }
      return .background(
        CommandBackgroundTask(title: "Installing \(prepared.displayName)") {
          await finish(prepared, installer: installer, allowFromAnywhere: allow)
        })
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
