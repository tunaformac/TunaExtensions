import Foundation
import TunaKit

/// "Generate Password": a browse root whose children are generated when it is opened. Nothing is
/// generated at launch and nothing is stored.
public final class PasswordCatalog: NSObject, Catalog, CatalogSortingProviding {
  static let identifier = "passwordgen.generate"

  /// Keeps the generated order: the two configured-size passwords first, then the shifted sizes.
  static let generatedOrder = CatalogSortOption(id: "generated", title: "Generated Order") {
    ($0 as? PasswordItem)?.slot ?? .max < ($1 as? PasswordItem)?.slot ?? .max
  }

  public let identifier: String
  public let name: String
  public let sortOptions = [PasswordCatalog.generatedOrder]

  private lazy var rootItem = BrowseCatalogItem(
    title: "Generate Password",
    id: Self.identifier,
    detail: "Six new random passwords",
    catalogIcon: .init(symbolName: "key.fill", color: .yellow),
    childrenProvider: { Self.makeItems(recipe: PasswordSettings.recipe()) }
  )

  public var objects: [CatalogItem] { [rootItem] }

  public required init(definition: CatalogDefinition) {
    identifier = definition.identifier
    name = definition.name
    super.init()
  }

  public func scan() async {
    reportScanFinished()
  }

  static func makeItems(recipe: PasswordRecipe) -> [CatalogItem] {
    recipe.variants.enumerated().map { slot, variant in
      PasswordItem(password: PasswordGenerator.generate(variant), recipe: variant, slot: slot)
    }
  }
}
