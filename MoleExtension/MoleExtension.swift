import Foundation
import TunaKit

@objc(MoleExtension)
public final class MoleExtension: Extension {
  public override var declaration: ExtensionDeclaration? {
    ExtensionDeclaration(
      metadata: ExtensionMetadata(
        displayName: "Mole",
        author: "Nabeel Siddiqui",
        description: "Clean, check and tidy your Mac with the Mole command-line tool.",
        iconName: "bubbles.and.sparkles"
      ),
      compatibility: ExtensionDeclarationCompatibility(minTuna: "0.113", minTunaKit: "1.22.0"),
      settings: MoleSettings.definitions,
      catalogs: [
        // The only item opens a window. Nothing is changed until it is confirmed there.
        CatalogDeclaration(
          id: "mole.window", type: MoleCatalog.self, name: "Mole", presentation: .source,
          description: "Opens the Mole window.",
          enabledByDefault: true, initialGlobalScope: .all)
      ]
    )
  }
}

enum MoleSettings {
  static let molePath = CatalogSettingDefinition(
    key: "MolePath",
    type: .string,
    label: "Mole path (optional)",
    defaultValue: "",
    description: "The full path to mo. Leave it empty to find a Homebrew or script install."
  )

  static let analyzeFolder = CatalogSettingDefinition(
    key: "AnalyzeFolder",
    type: .string,
    label: "Analyze Disk starts in (optional)",
    defaultValue: "",
    description: "A full path, or ~ for your home folder. Leave it empty to choose each time."
  )

  static let refreshSeconds = CatalogSettingDefinition(
    key: "RefreshSeconds",
    type: .string,
    label: "Refresh System Status every (seconds)",
    defaultValue: "5",
    description: "From 2 to 60. Status refreshes only while it is on screen."
  )

  static let definitions = [molePath, analyzeFolder, refreshSeconds]

  struct Values: Sendable, Equatable {
    var molePath = ""
    var analyzeFolder: String?
    var refreshSeconds = 5
  }

  static var bundleIdentifier: String {
    Bundle(for: MoleExtension.self).bundleIdentifier ?? "com.brnbw.tuna.plugins.mole"
  }

  static func current() -> Values {
    let store = CatalogSettingStore(catalogIdentifier: bundleIdentifier)
    return values(
      molePath: store.stringValue(for: molePath),
      analyzeFolder: store.stringValue(for: analyzeFolder),
      refreshSeconds: store.stringValue(for: refreshSeconds))
  }

  static func values(molePath: String, analyzeFolder: String, refreshSeconds: String) -> Values {
    let folder = expanded(analyzeFolder)
    let seconds = Int(refreshSeconds.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 5
    return Values(
      molePath: expanded(molePath),
      analyzeFolder: folder.hasPrefix("/") ? folder : nil,
      refreshSeconds: min(max(seconds, 2), 60))
  }

  private static func expanded(_ text: String) -> String {
    (text.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
  }
}
