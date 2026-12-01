import Foundation
import TunaKit
import XCTest

@testable import TunaHue

final class HueActionTests: XCTestCase {
  @MainActor
  func testDeclarationResolvesHueCatalogsTypesAndDefaultActions() throws {
    let hue = try HueExtension(bundle: Bundle(for: HueExtension.self))
    let declaration = try XCTUnwrap(hue.declaration)
    try declaration.validate()

    XCTAssertEqual(hue.catalogIdentifiers, ["hue.groups", "hue.bridge-commands", "hue.bridges"])
    let groups = try XCTUnwrap(declaration.catalogs.first { $0.id == "hue.groups" })
    let commands = try XCTUnwrap(declaration.catalogs.first { $0.id == "hue.bridge-commands" })
    let bridges = try XCTUnwrap(declaration.catalogs.first { $0.id == "hue.bridges" })
    XCTAssertEqual(groups.initialGlobalScope, .all)
    XCTAssertEqual(commands.initialGlobalScope, .none)
    XCTAssertEqual(bridges.presentation, .browseRoot(contents: commands.id))
    XCTAssertEqual(hue.actionCatalogIdentifiers, ["hue.actions"])
    let groupRegistration = try XCTUnwrap(hue.registeredCatalogs.first)
    let groupCatalog = groupRegistration.catalogType.init(definition: groupRegistration.definition)
    XCTAssertTrue(groupCatalog is HueCatalog)

    let actionRegistration = try XCTUnwrap(hue.registeredActionCatalogs.first)
    let actionCatalog = actionRegistration.catalogType.init(definition: actionRegistration.definition)
    let actionIDs = actionCatalog.actions.map(\.id)
    XCTAssertEqual(actionIDs.sorted(), ["check-connection", "off", "on"])

    let groupType = TypeID("com.tuna.type.hue-group")
    let groupOnType = TypeID("com.tuna.type.hue-group-on")
    let registeredTypes = hue.typeRegistrations.map(\.typeID)
    XCTAssertEqual(registeredTypes.count, 2)
    XCTAssertEqual(Set(registeredTypes), [groupType, groupOnType])
    XCTAssertEqual(hue.typeRegistrations.first { $0.typeID == groupType }?.inheritsFrom, [.entity])
    XCTAssertEqual(hue.typeRegistrations.first { $0.typeID == groupOnType }?.inheritsFrom, [groupType])

    let rankings = hue.defaultActionRankings
    XCTAssertEqual(rankings.count, 2)
    XCTAssertEqual(Set(rankings.map(\.typeID)), Set(registeredTypes))
    let expectedReferences = Set(actionIDs.map {
      ActionReference(catalogIdentifier: actionCatalog.identifier, actionID: $0)
    })
    for ranking in rankings {
      XCTAssertEqual(ranking.actions.count, expectedReferences.count, ranking.typeID.rawValue)
      XCTAssertEqual(Set(ranking.actions), expectedReferences, ranking.typeID.rawValue)
    }
  }

  @MainActor
  func testGroupStateRanksTheDefaultWithoutHidingEitherPowerAction() throws {
    let hue = try HueExtension(bundle: Bundle(for: HueExtension.self))
    let declaration = try XCTUnwrap(hue.declaration)
    for type in declaration.typeRegistrations {
      TypeRegistry.shared.register(type.typeID, inheritsFrom: type.inheritsFrom)
    }
    let catalog = HueActions(
      definition: ActionCatalogDefinition(identifier: "hue.actions", name: "Hue Actions")
    )
    let results = catalog.actions.map { action in
      ScoreResult(object: action, score: 1, ranges: [], sourceCatalogIdentifier: catalog.identifier)
    }
    let bridge = HueConnection(address: "hue-bridge.test", id: "001788fffe123456")
    let cases: [(isOn: Bool?, isOffline: Bool?, available: Set<String>, preferred: String)] = [
      (false, false, ["on", "off"], "on"),
      (true, false, ["on", "off"], "off"),
      (false, true, ["on", "off", "check-connection"], "check-connection"),
      (true, true, ["on", "off", "check-connection"], "check-connection"),
      (nil, nil, ["on", "off"], "on"),
    ]

    for state in cases {
      let group = HueGroup(
        id: UUID(), name: "Living Room", kind: .room, lightID: UUID(),
        isOn: state.isOn, isOffline: state.isOffline
      )
      let item = HueGroupItem(group: group, bridge: bridge, bridgeLabel: "Demo Hue Bridge") { _ in }
      let available = Set(SearchResultFiltering.filterActions(
        results, selectedSubject: item, resolvedSubjects: []
      ).map(\.object.id))

      XCTAssertEqual(available, state.available)
      let ranking = try XCTUnwrap(declaration.defaultActionRankings.first { $0.typeID == item.typeID })
      XCTAssertEqual(ranking.actions.first { available.contains($0.actionID) }?.actionID, state.preferred)
    }
  }
}
