import Foundation
import TunaKit
import XCTest

@testable import TunaHue

final class HuePairingTests: XCTestCase {
  @MainActor
  func testOnlyAddBridgeCommandOffersConnectHueBridgeSearchKey() {
    let catalog = HueCatalog(definition: .init(
      identifier: "hue.groups", name: "Hue Groups", enabledByDefault: true, settings: []
    ))
    let alias = "Connect Hue Bridge"

    XCTAssertTrue(catalog.bridgeCommand().searchKeys.contains(alias))
    XCTAssertFalse(catalog.bridgeCommand(first: true).searchKeys.contains(alias))
    XCTAssertFalse(catalog.verificationCommand().searchKeys.contains(alias))
  }

  @MainActor
  func testBridgeCommandsReturnBackgroundWorkBeforeInteraction() async throws {
    let catalog = HueCatalog(definition: .init(
      identifier: "hue.groups", name: "Hue Groups", enabledByDefault: true, settings: []
    ))

    let commands = [
      catalog.bridgeCommand(first: true),
      catalog.bridgeCommand(),
      catalog.verificationCommand(),
    ]
    for item in commands {
      let command = try XCTUnwrap(item as? any Runnable)
      guard case .background = await command.run() else {
        XCTFail("\(item.title) must return before its dialog opens.")
        continue
      }
    }
  }

  @MainActor
  func testSettingsRowsRequireVerificationAndKeepTheirVerifiedBridgeIdentity() {
    let originalID = "001788fffe123456"
    let replacementID = "001788fffe654321"
    let field = HueConnections.bridgeIDField
    var row = ExtensionConnectionRecord(
      id: "settings-row", providerIdentifier: HueConnections.providerIdentifier,
      displayName: "Downstairs", baseURLString: "https://192.0.2.10"
    )
    row.fieldValues[field.key] = originalID.uppercased()
    let unverified = HueConnections.inventory(rows: [row], pins: [:])
    XCTAssertTrue(unverified.targets.isEmpty)
    XCTAssertEqual(unverified.pending, [row])

    let pin = HueConnections.Pin(createdAt: row.createdAt, bridgeID: originalID, generation: UUID())
    row.displayName = "Kitchen"
    row.baseURLString = "hue-bridge.local"
    let edited = HueConnections.inventory(rows: [row], pins: [row.id: pin])
    XCTAssertEqual(edited.targets[originalID]?.connection.name, "Kitchen")
    XCTAssertEqual(edited.targets[originalID]?.connection.address, "hue-bridge.local")
    XCTAssertEqual(edited.targets[originalID]?.connection.generation, pin.generation)

    row.fieldValues[field.key] = replacementID
    let replaced = HueConnections.inventory(rows: [row], pins: [row.id: pin])
    XCTAssertTrue(replaced.targets.isEmpty)
    XCTAssertTrue(replaced.pending.isEmpty)
    XCTAssertEqual(replaced.problems.count, 1)
  }

  @MainActor
  func testAddressFieldUsesTheBareHostAndComparesParsedHosts() {
    let row = ExtensionConnectionRecord(
      providerIdentifier: HueConnections.providerIdentifier, displayName: "Bridge",
      baseURLString: "https://192.0.2.10"
    )
    XCTAssertEqual(HueConnections.host(of: row), "192.0.2.10")
    for same in ["192.0.2.10", " 192.0.2.10 ", "https://192.0.2.10", "HTTPS://192.0.2.10/"] {
      XCTAssertTrue(HueConnections.hasSameAddress(same, as: row), same)
    }
    for different in ["192.0.2.11", "http://192.0.2.10", ""] {
      XCTAssertFalse(HueConnections.hasSameAddress(different, as: row), different)
    }
  }

  func testSavedConnectionStatusCountsRoomsAndZones() {
    func groups(rooms: Int, zones: Int) -> [HueGroup] {
      (Array(repeating: HueGroupKind.room, count: rooms) + Array(repeating: .zone, count: zones)).map {
        HueGroup(id: UUID(), name: "Group", kind: $0, lightID: UUID(), isOn: nil, isOffline: nil)
      }
    }
    let text = HueBridgeManagerModel.reachableText(for:)
    XCTAssertEqual(text(groups(rooms: 0, zones: 0)), "Reachable · no rooms or zones")
    XCTAssertEqual(text(groups(rooms: 1, zones: 0)), "Reachable · 1 room")
    XCTAssertEqual(text(groups(rooms: 3, zones: 0)), "Reachable · 3 rooms")
    XCTAssertEqual(text(groups(rooms: 0, zones: 1)), "Reachable · 1 zone")
    XCTAssertEqual(text(groups(rooms: 9, zones: 5)), "Reachable · 14 rooms and zones")
  }

  @MainActor
  func testDuplicateBridgeIDsAndUnsafeOriginsDoNotBecomeTargets() {
    let field = HueConnections.bridgeIDField
    let bridgeID = "001788fffe123456"
    var first = ExtensionConnectionRecord(
      providerIdentifier: HueConnections.providerIdentifier, displayName: "First",
      baseURLString: "https://192.0.2.10"
    )
    var second = ExtensionConnectionRecord(
      providerIdentifier: HueConnections.providerIdentifier, displayName: "Second",
      baseURLString: "https://192.0.2.20"
    )
    first.fieldValues[field.key] = bridgeID
    second.fieldValues[field.key] = bridgeID.uppercased()
    let pins = [first.id: HueConnections.Pin(createdAt: first.createdAt, bridgeID: bridgeID, generation: UUID())]
    let duplicates = HueConnections.inventory(rows: [first, second], pins: pins)
    XCTAssertTrue(duplicates.targets.isEmpty)
    XCTAssertTrue(duplicates.pending.isEmpty)

    for address in ["http://192.0.2.10", "https://u@192.0.2.10", "https://192.0.2.10:443",
                    "https://192.0.2.10/?x=1", "https://192.0.2.10/%2F", "https://192.0.2.10/#"] {
      first.baseURLString = address
      let invalid = HueConnections.inventory(rows: [first], pins: pins)
      XCTAssertTrue(invalid.targets.isEmpty, address)
      XCTAssertEqual(invalid.problems.count, 1, address)
    }
  }

  func testPairingRetriesAfterLinkButtonRequiredAndReturnsApplicationKey() async throws {
    let fixture = PairingFixture()
    let bridge = try makeHueTestBridge(key: nil) { request in
      try await fixture.respond(to: request)
    }

    let key = try await bridge.pair()
    XCTAssertEqual(key, "paired-fixture-key")

    let requests = await fixture.requests
    XCTAssertEqual(requests.count, 2)
    for request in requests {
      XCTAssertEqual(request.url?.path, "/api")
      XCTAssertEqual(request.httpMethod, "POST")
      XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
      XCTAssertNil(request.value(forHTTPHeaderField: "hue-application-key"))
      let body = try XCTUnwrap(request.httpBody)
      let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
      XCTAssertEqual(payload, ["devicetype": "tuna-hue#mac"])
    }
  }
}

private actor PairingFixture {
  private(set) var requests: [URLRequest] = []

  func respond(to request: URLRequest) throws -> (status: Int, body: String) {
    requests.append(request)
    switch requests.count {
    case 1:
      return (200, #"[{"error":{"type":101,"address":"","description":"link button not pressed"}}]"#)
    case 2:
      return (200, #"[{"success":{"username":"paired-fixture-key"}}]"#)
    default:
      throw URLError(.badServerResponse)
    }
  }
}
