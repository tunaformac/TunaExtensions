import Foundation
import TunaKit

/// One generated password. The ID names only its slot in the list, so Tuna's ranking and command
/// history never record a password.
final class PasswordItem: CatalogItem, TextValueProviding, @unchecked Sendable {
  let textValue: String
  let recipe: PasswordRecipe
  let slot: Int

  init(password: String, recipe: PasswordRecipe, slot: Int) {
    textValue = password
    self.recipe = recipe
    self.slot = slot
    super.init(id: Self.id(slot: slot), title: password, type: .entity)
    typeID = .password
  }

  static func id(slot: Int) -> String { "passwordgen:slot:\(slot)" }

  override var detail: String? {
    "\(recipe.length) characters · \(recipe.summary)"
  }

  override var searchKeys: [String] { [title] }
}
