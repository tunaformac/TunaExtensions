import AppKit
import Foundation
import TunaKit
import XCTest

@testable import PasswordGeneratorExtension

final class PasswordGeneratorExtensionTests: XCTestCase {
  private var suiteName: String!
  private var defaults: UserDefaults!
  private var pasteboard: NSPasteboard!

  override func setUp() {
    suiteName = "PasswordGeneratorTests-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)
    pasteboard = NSPasteboard.withUniqueName()
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
    pasteboard.releaseGlobally()
  }

  // MARK: Declaration

  @MainActor
  func testDeclarationIsValidAndIDsResolve() throws {
    let declaration = try XCTUnwrap(
      try PasswordGeneratorExtension(bundle: Bundle(for: PasswordGeneratorExtension.self))
        .declaration)
    try declaration.validate()

    XCTAssertEqual(declaration.catalogs.map(\.id), ["passwordgen.generate"])
    XCTAssertEqual(declaration.catalogs.first?.presentation, .source)
    XCTAssertEqual(declaration.catalogs.first?.enabledByDefault, true)
    XCTAssertEqual(declaration.actionCatalogs.map(\.id), ["passwordgen.actions"])
    XCTAssertEqual(declaration.settings.map(\.key), ["Letters", "Digits", "Symbols"])
    XCTAssertEqual(declaration.typeRegistrations.map(\.typeID), [.password])
    XCTAssertEqual(declaration.typeRegistrations.first?.inheritsFrom, [.textSnippet])

    let ranking = try XCTUnwrap(declaration.defaultActionRankings.first)
    XCTAssertEqual(ranking.typeID, .password)
    XCTAssertEqual(
      ranking.actions,
      [ActionReference(catalogIdentifier: "passwordgen.actions", actionID: "copy-password")])
    let actionIDs = PasswordActionsCatalog(
      definition: ActionCatalogDefinition(identifier: "passwordgen.actions", name: "Actions")
    ).actions.map(\.id)
    XCTAssertEqual(actionIDs, ["copy-password"])
    XCTAssertEqual(declaration.compatibility?.minTuna, "0.113")
    XCTAssertEqual(declaration.compatibility?.minTunaKit, "1.22.0")
  }

  // MARK: Settings

  func testSettingsDefaultToFifteenSixSix() {
    XCTAssertEqual(PasswordSettings.letters.defaultValue, "15")
    XCTAssertEqual(PasswordSettings.digits.defaultValue, "6")
    XCTAssertEqual(PasswordSettings.symbols.defaultValue, "6")
    XCTAssertEqual(PasswordSettings.recipe(store: store()), .standard)
  }

  func testSettingsAreReadClampedAndFallBack() {
    let store = store()
    store.setStringValue(" 20 ", for: PasswordSettings.letters)
    store.setStringValue("0", for: PasswordSettings.digits)
    store.setStringValue("9999", for: PasswordSettings.symbols)
    XCTAssertEqual(
      PasswordSettings.recipe(store: store), PasswordRecipe(letters: 20, digits: 0, symbols: 256))

    store.setStringValue("lots", for: PasswordSettings.letters)
    store.setStringValue("-3", for: PasswordSettings.digits)
    store.setStringValue("", for: PasswordSettings.symbols)
    XCTAssertEqual(
      PasswordSettings.recipe(store: store), PasswordRecipe(letters: 15, digits: 0, symbols: 6))
  }

  func testAllZeroSettingsUseTheStandardRecipe() {
    let store = store()
    for setting in PasswordSettings.definitions {
      store.setStringValue("0", for: setting)
    }
    XCTAssertEqual(PasswordSettings.recipe(store: store), .standard)
  }

  // MARK: Recipes and generation

  func testVariantsMatchAlfredSpread() {
    XCTAssertEqual(
      PasswordRecipe.standard.variants.map(\.length), [27, 27, 21, 24, 30, 33])
    XCTAssertEqual(
      PasswordRecipe.standard.variants[2], PasswordRecipe(letters: 13, digits: 4, symbols: 4))
  }

  func testVariantsKeepZeroCountsAndStayInRange() {
    let variants = PasswordRecipe(letters: 1, digits: 0, symbols: 256).variants
    XCTAssertEqual(variants.map(\.letters), [1, 1, 1, 1, 2, 3])
    XCTAssertEqual(variants.map(\.digits), [0, 0, 0, 0, 0, 0])
    XCTAssertEqual(variants.map(\.symbols), [256, 256, 254, 255, 256, 256])
  }

  func testPasswordsHaveExactCountsFromEachPool() {
    let recipe = PasswordRecipe(letters: 40, digits: 25, symbols: 30)
    let password = PasswordGenerator.generate(recipe)
    XCTAssertEqual(password.count, 95)
    XCTAssertEqual(password.filter { PasswordGenerator.letters.contains($0) }.count, 40)
    XCTAssertEqual(password.filter { PasswordGenerator.digits.contains($0) }.count, 25)
    XCTAssertEqual(password.filter { PasswordGenerator.symbols.contains($0) }.count, 30)
  }

  func testPoolsMatchAlfredAndDoNotOverlap() {
    XCTAssertEqual(PasswordGenerator.letters.count, 52)
    XCTAssertEqual(String(PasswordGenerator.digits), "0123456789")
    XCTAssertEqual(String(PasswordGenerator.symbols), "!#$%&*+,-.:;<=>?@^_`~|")
    let all = PasswordGenerator.letters + PasswordGenerator.digits + PasswordGenerator.symbols
    XCTAssertEqual(Set(all).count, all.count)
  }

  func testCharactersAreShuffledNotGrouped() {
    // With letters first and digits last unshuffled, every password would start with a letter.
    let recipe = PasswordRecipe(letters: 1, digits: 30, symbols: 0)
    let firsts = (0..<50).map { _ in PasswordGenerator.generate(recipe).first! }
    XCTAssertTrue(firsts.contains { PasswordGenerator.digits.contains($0) })
  }

  func testPasswordsDiffer() {
    let passwords = (0..<20).map { _ in PasswordGenerator.generate(.standard) }
    XCTAssertEqual(Set(passwords).count, 20)
  }

  // MARK: Catalog and items

  @MainActor
  func testCatalogExposesOnlyTheBrowseRootAndDoesNoWorkAtScan() async throws {
    let catalog = PasswordCatalog(
      definition: CatalogDefinition(
        identifier: "passwordgen.generate", name: "Generate Password", enabledByDefault: true,
        initialGlobalScope: .all, settings: []))
    await catalog.scan()
    XCTAssertEqual(catalog.objects.map(\.id), ["passwordgen.generate"])
    XCTAssertEqual(catalog.objects.map(\.title), ["Generate Password"])
    let root = try XCTUnwrap(catalog.objects.first as? BrowseCatalogItem)
    XCTAssertEqual(root.hierarchyChildren().count, 6)
    XCTAssertEqual(catalog.sortOptions.map(\.id), ["generated"])
    XCTAssertEqual(catalog.defaultSortOptionID, "generated")

    let shuffled = PasswordCatalog.makeItems(recipe: .standard).reversed().map { $0 }
    let sorted = PasswordCatalog.generatedOrder.sort(shuffled)
    XCTAssertEqual(sorted.compactMap { ($0 as? PasswordItem)?.slot }, [0, 1, 2, 3, 4, 5])
  }

  @MainActor
  func testItemsUseSlotIDsAndNeverContainThePassword() throws {
    let items = PasswordCatalog.makeItems(recipe: .standard).compactMap { $0 as? PasswordItem }
    XCTAssertEqual(items.count, 6)
    XCTAssertEqual(items.map(\.id), (0..<6).map { "passwordgen:slot:\($0)" })
    for item in items {
      XCTAssertFalse(item.id.contains(item.textValue))
      XCTAssertEqual(item.title, item.textValue)
      XCTAssertEqual(item.typeID, .password)
      XCTAssertEqual(item.textValue.count, item.recipe.length)
    }
    XCTAssertEqual(items[0].detail, "27 characters · 15 letters, 6 digits, 6 symbols")
    XCTAssertEqual(
      PasswordItem(password: "a1", recipe: PasswordRecipe(letters: 1, digits: 1, symbols: 0), slot: 0)
        .detail,
      "2 characters · 1 letter, 1 digit")
  }

  // MARK: Copy Password

  @MainActor
  func testCopyPasswordAcceptsOnlyGeneratedPasswords() throws {
    let action = PasswordActionsCatalog.makeCopyAction()
    let predicate = try XCTUnwrap((action as? PredicateAwareAction)?.subjectPredicate)
    XCTAssertEqual(action.title, "Copy Password")
    XCTAssertEqual(action.supportedSubjectTypes, [.password])
    XCTAssertEqual(action.targetRequirement, .none)
    XCTAssertFalse(action.recordsCommandHistory)

    let item = PasswordItem(password: "x", recipe: .standard, slot: 0)
    XCTAssertTrue(predicate(item))
    XCTAssertFalse(predicate(TextSnippetItem(text: "not generated")))
    XCTAssertFalse(predicate(nil))
  }

  @MainActor
  func testCopyPasswordRefusesOtherSubjects() async {
    let action = PasswordActionsCatalog.makeCopyAction()
    let result = await action.callback(TextSnippetItem(text: "hello"), nil)
    guard case .failure = result else { return XCTFail("Expected a failure") }
  }

  @MainActor
  func testCopyMarksTheClipboardEntryConcealed() {
    XCTAssertTrue(PasswordActionsCatalog.copy("s3cret!", to: pasteboard))
    XCTAssertEqual(pasteboard.string(forType: .string), "s3cret!")
    XCTAssertEqual(
      pasteboard.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")),
      true)
  }

  // MARK: Helpers

  private func store() -> CatalogSettingStore {
    CatalogSettingStore(catalogIdentifier: "test.passwordgenerator", defaults: defaults)
  }
}
