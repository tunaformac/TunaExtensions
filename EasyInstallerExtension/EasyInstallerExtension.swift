import Foundation
import TunaKit

@objc(EasyInstallerExtension)
public final class EasyInstallerExtension: Extension {
  public override var declaration: ExtensionDeclaration? {
    ExtensionDeclaration(
      metadata: ExtensionMetadata(
        displayName: "Easy Installer",
        author: "Nabeel Siddiqui",
        description: "Install apps from disk images, after the same check macOS runs.",
        iconName: "arrow.down.app"
      ),
      compatibility: ExtensionDeclarationCompatibility(minTuna: "0.113", minTunaKit: "1.22.0"),
      settings: EasyInstallerSettings.definitions,
      actionCatalogs: [
        ActionCatalogDeclaration(
          id: EasyInstallerActionsCatalog.identifier,
          type: EasyInstallerActionsCatalog.self,
          name: "Easy Installer Actions"
        )
      ],
      typeRegistrations: [
        TypeRegistrationDefinition(
          typeID: .pendingReplacement, displayName: "Pending App Replacements", inheritsFrom: [])
      ],
      defaultActionRankings: [
        DefaultActionRankingDefinition(
          typeID: .pendingReplacement,
          actions: [
            ActionReference(
              catalogIdentifier: EasyInstallerActionsCatalog.identifier,
              actionID: EasyInstallerActionsCatalog.ID.replaceApp)
          ]
        )
      ]
    )
  }
}

enum EasyInstallerSettings {
  static let installFolder = CatalogSettingDefinition(
    key: "InstallFolder",
    type: .string,
    label: "Install apps in",
    defaultValue: "/Applications",
    description: "The folder apps are copied to. Use a full path, or ~ for your home folder."
  )

  static let allowFromAnywhere = CatalogSettingDefinition(
    key: "AllowFromAnywhere",
    type: .bool,
    label: "Allow apps from anywhere",
    defaultValue: "false",
    description:
      "Install apps from unidentified developers and let them open. macOS can't check who made them. Apps macOS finds damaged or revoked are never installed."
  )

  static let definitions = [installFolder, allowFromAnywhere]

  static var bundleIdentifier: String {
    Bundle(for: EasyInstallerExtension.self).bundleIdentifier
      ?? "com.brnbw.tuna.plugins.easyinstaller"
  }

  static var store: CatalogSettingStore {
    CatalogSettingStore(catalogIdentifier: bundleIdentifier)
  }

  struct Values: Sendable, Equatable {
    var installFolder: URL
    var allowFromAnywhere: Bool
  }

  static func current(store: CatalogSettingStore = store) -> Values {
    Values(
      installFolder: folderURL(from: store.stringValue(for: installFolder)),
      allowFromAnywhere: store.boolValue(for: allowFromAnywhere)
    )
  }

  /// A full or `~` path; anything else falls back to /Applications.
  static func folderURL(from text: String) -> URL {
    let expanded = (text.trimmingCharacters(in: .whitespacesAndNewlines) as NSString)
      .expandingTildeInPath
    let path = expanded.hasPrefix("/") ? expanded : "/Applications"
    return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
  }
}
