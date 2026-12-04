import Foundation
import TunaKit

@objc(PasswordGeneratorExtension)
public final class PasswordGeneratorExtension: Extension {
  public override var declaration: ExtensionDeclaration? {
    ExtensionDeclaration(
      metadata: ExtensionMetadata(
        displayName: "Password Generator",
        author: "Nabeel Siddiqui",
        description: "Generate strong random passwords and copy them privately.",
        iconName: "key.fill"
      ),
      compatibility: ExtensionDeclarationCompatibility(minTuna: "0.113", minTunaKit: "1.22.0"),
      settings: PasswordSettings.definitions,
      catalogs: [
        // One browse root. Opening it only generates text in Tuna and changes nothing, so it may
        // stay in global search (P3).
        CatalogDeclaration(
          id: PasswordCatalog.identifier,
          type: PasswordCatalog.self,
          name: "Generate Password",
          presentation: .source,
          description: "Opens six freshly generated passwords.",
          enabledByDefault: true
        )
      ],
      actionCatalogs: [
        ActionCatalogDeclaration(
          id: PasswordActionsCatalog.identifier,
          type: PasswordActionsCatalog.self,
          name: "Password Actions"
        )
      ],
      typeRegistrations: [
        TypeRegistrationDefinition(
          typeID: .password, displayName: "Passwords", inheritsFrom: [.textSnippet])
      ],
      defaultActionRankings: [
        DefaultActionRankingDefinition(
          typeID: .password,
          actions: [
            ActionReference(
              catalogIdentifier: PasswordActionsCatalog.identifier,
              actionID: PasswordActionsCatalog.copyActionID)
          ]
        )
      ]
    )
  }
}

extension TypeID {
  static let password = TypeID("com.tuna.type.password")
}

enum PasswordSettings {
  static let letters = CatalogSettingDefinition(
    key: "Letters",
    type: .string,
    label: "Letters",
    defaultValue: String(PasswordRecipe.standard.letters),
    description: "How many letters (a–z, A–Z) each password has, from 0 to 256."
  )

  static let digits = CatalogSettingDefinition(
    key: "Digits",
    type: .string,
    label: "Digits",
    defaultValue: String(PasswordRecipe.standard.digits),
    description: "How many digits (0–9) each password has, from 0 to 256."
  )

  static let symbols = CatalogSettingDefinition(
    key: "Symbols",
    type: .string,
    label: "Symbols",
    defaultValue: String(PasswordRecipe.standard.symbols),
    description: "How many symbols each password has, from 0 to 256."
  )

  static let definitions = [letters, digits, symbols]

  static var bundleIdentifier: String {
    Bundle(for: PasswordGeneratorExtension.self).bundleIdentifier
      ?? "com.brnbw.tuna.plugins.passwordgenerator"
  }

  static var store: CatalogSettingStore {
    CatalogSettingStore(catalogIdentifier: bundleIdentifier)
  }

  /// The recipe from settings. A value that isn't a whole number falls back to its default; numbers
  /// are clamped to 0...256. If every count is 0, the default recipe is used.
  static func recipe(store: CatalogSettingStore = store) -> PasswordRecipe {
    let recipe = PasswordRecipe(
      letters: count(store.stringValue(for: letters), fallback: PasswordRecipe.standard.letters),
      digits: count(store.stringValue(for: digits), fallback: PasswordRecipe.standard.digits),
      symbols: count(store.stringValue(for: symbols), fallback: PasswordRecipe.standard.symbols)
    )
    return recipe.length == 0 ? .standard : recipe
  }

  static func count(_ text: String, fallback: Int) -> Int {
    guard let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
      return fallback
    }
    return min(max(value, 0), PasswordRecipe.maximumCount)
  }
}
