import Foundation
import TunaKit
import XCTest

@testable import TunaHue

final class HueActionTests: XCTestCase {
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
