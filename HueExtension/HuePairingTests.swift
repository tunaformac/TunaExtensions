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

    XCTAssertTrue(catalog.bridgeCommand(manage: false).searchKeys.contains(alias))
    XCTAssertFalse(catalog.bridgeCommand(manage: false, first: true).searchKeys.contains(alias))
    XCTAssertFalse(catalog.bridgeCommand(manage: true).searchKeys.contains(alias))
  }

  @MainActor
  func testBridgeCommandsReturnBackgroundWorkBeforeInteraction() async throws {
    let catalog = HueCatalog(definition: .init(
      identifier: "hue.groups", name: "Hue Groups", enabledByDefault: true, settings: []
    ))

    let commands = [
      catalog.bridgeCommand(manage: false, first: true),
      catalog.bridgeCommand(manage: false),
      catalog.bridgeCommand(manage: true),
    ]
    for item in commands {
      let command = try XCTUnwrap(item as? any Runnable)
      guard case .background = await command.run() else {
        XCTFail("\(item.title) must return before its dialog opens.")
        continue
      }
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
