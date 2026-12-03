import Foundation
import TunaKit
import XCTest
@testable import PasswordStoreExtension

final class DeclarationTests: XCTestCase {
    private let expectedActions: [TypeID: [String]] = [
        .passwordStoreRoot: ["browse"],
        .passwordStoreEntry: ["show-fields", "rename", "delete"],
        .passwordStoreField: ["paste", "copy"],
        .passwordStoreInsert: ["insert"],
        .passwordStoreGenerate: ["generate"],
    ]

    @MainActor
    func testDeclarationResolvesStoreCatalogsTypesAndDefaultActions() throws {
        let plugin = try PasswordStoreExtension(bundle: Bundle(for: PasswordStoreExtension.self))
        let declaration = try XCTUnwrap(plugin.declaration)
        try declaration.validate()

        XCTAssertEqual(plugin.bundleIdentifier, "com.brnbw.tuna.plugins.password-store")
        XCTAssertEqual(plugin.catalogIdentifiers, ["password-store"])
        XCTAssertEqual(plugin.actionCatalogIdentifiers, ["password-store-actions"])
        let source = try XCTUnwrap(plugin.registeredCatalogs.first)
        XCTAssertTrue(source.catalogType.init(definition: source.definition) is PasswordStoreCatalog)
        let registration = try XCTUnwrap(plugin.registeredActionCatalogs.first)
        let catalog = registration.catalogType.init(definition: registration.definition)
        XCTAssertTrue(catalog is PasswordStoreActionsCatalog)
        XCTAssertEqual(catalog.actions.map(\.id).sorted(), expectedActions.values.flatMap { $0 }.sorted())

        let typeIDs = plugin.typeRegistrations.map(\.typeID)
        XCTAssertEqual(typeIDs.count, expectedActions.count)
        XCTAssertEqual(Set(typeIDs), Set(expectedActions.keys))
        XCTAssertTrue(plugin.typeRegistrations.allSatisfy {
            $0.typeID.rawValue.hasPrefix("com.brnbw.tuna.plugins.password-store.") && $0.inheritsFrom.isEmpty
        })

        let rankings = plugin.defaultActionRankings
        XCTAssertEqual(rankings.count, expectedActions.count)
        XCTAssertEqual(Set(rankings.map(\.typeID)), Set(expectedActions.keys))
        for ranking in rankings {
            let ids = try XCTUnwrap(expectedActions[ranking.typeID])
            XCTAssertEqual(ranking.actions, ids.map { ActionReference(catalogIdentifier: catalog.identifier, actionID: $0) })
        }
    }

    @MainActor
    func testActionsApplyOnlyToTheirDeclaredSubjectsWithoutTargets() throws {
        let plugin = try PasswordStoreExtension(bundle: Bundle(for: PasswordStoreExtension.self))
        let registration = try XCTUnwrap(plugin.registeredActionCatalogs.first)
        let catalog = registration.catalogType.init(definition: registration.definition)
        var candidates = catalog.actions.map {
            ScoreResult(object: $0, score: 1, ranges: [], sourceCatalogIdentifier: catalog.identifier)
        }
        let foreignAction = CatalogAction(id: "foreign-action", title: "Foreign Action") { _, _ in .cancelled }
        foreignAction.supportedSubjectTypes = Set(expectedActions.keys)
        candidates.append(ScoreResult(object: foreignAction, score: 1, ranges: [], sourceCatalogIdentifier: "fixture"))

        for (type, ids) in expectedActions {
            let subject = PasswordStoreCatalogItem(id: "subject", title: "Fixture", symbol: "lock", type: type)
            let available = SearchResultFiltering.filterActions(candidates, selectedSubject: subject, resolvedSubjects: [])
            XCTAssertEqual(available.map(\.object.id).sorted(), ids.sorted(), type.rawValue)
            for action in available.compactMap({ $0.object as? CatalogAction }) {
                XCTAssertEqual(action.resolvedTargetRequirement(for: subject), .none, action.id)
                XCTAssertFalse(action.allowsTargetSelection(for: subject), action.id)
            }
        }

        let unrelated = CatalogItem(id: "unrelated", title: "Unrelated", type: .entity)
        XCTAssertTrue(SearchResultFiltering.filterActions(candidates, selectedSubject: unrelated, resolvedSubjects: []).isEmpty)
    }

    func testIdenticalEntryNamesInDifferentStoresHaveDifferentIDs() throws {
        let base = FileManager.default.temporaryDirectory
        let first = PasswordStoreContext(root: base.appendingPathComponent("first-store"), pasteTarget: nil)
        let second = PasswordStoreContext(root: base.appendingPathComponent("second-store"), pasteTarget: nil)
        let name = try EntryName(rawValue: "Folder/Demo")
        let item = PasswordStoreEntryItem(entry: name, context: first)

        XCTAssertEqual(item.id, PasswordStoreEntryItem(entry: name, context: first).id)
        XCTAssertNotEqual(item.id, PasswordStoreEntryItem(entry: name, context: second).id)
        XCTAssertFalse(item.id.contains(first.root.path))
        XCTAssertEqual(item.title, name.rawValue)
    }
}
