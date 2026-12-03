import Foundation
import XCTest

@testable import TunaHue

final class HueRecoveryTests: XCTestCase {
  @MainActor
  func testRetriesMatchingBridgeAtNewAddressAndSavesAfterSuccess() async throws {
    let fixture = RecoveryFixture()

    try await fixture.setPower(
      beforeRetryResponse: { XCTAssertEqual($0.record?.address, RecoveryFixture.oldAddress) }
    )

    XCTAssertEqual(fixture.attempts, [
      .init(host: RecoveryFixture.oldAddress, key: "old-key"),
      .init(host: RecoveryFixture.newAddress, key: "old-key"),
    ])
    XCTAssertEqual(fixture.record?.address, RecoveryFixture.newAddress)
  }

  @MainActor
  func testDoesNotRetryAfterKeyChangesDuringDiscovery() async throws {
    let fixture = RecoveryFixture()
    do {
      try await fixture.setPower(duringDiscovery: { $0.key = "new-key" })
      XCTFail("Expected recovery to stop when the application key changes.")
    } catch HueError.disconnected {
      XCTAssertEqual(fixture.attempts.map(\.host), [RecoveryFixture.oldAddress])
      XCTAssertEqual(fixture.record?.address, RecoveryFixture.oldAddress)
    }
  }

  @MainActor
  func testKeepsSavedAddressWhenRetryFails() async throws {
    let fixture = RecoveryFixture()
    let original = fixture.record

    do {
      try await fixture.setPower(beforeRetryResponse: { _ in throw URLError(.notConnectedToInternet) })
      XCTFail("Expected the failed retry to reach the caller.")
    } catch let error as URLError {
      XCTAssertEqual(error.code, .notConnectedToInternet)
    }

    XCTAssertEqual(fixture.attempts.map(\.host), [RecoveryFixture.oldAddress, RecoveryFixture.newAddress])
    XCTAssertEqual(fixture.record, original)
  }

  @MainActor
  func testDoesNotRestoreBridgeDisconnectedDuringSuccessfulRetry() async throws {
    let fixture = RecoveryFixture()

    try await fixture.setPower(beforeRetryResponse: { $0.record = nil })

    XCTAssertEqual(fixture.attempts.map(\.host), [RecoveryFixture.oldAddress, RecoveryFixture.newAddress])
    XCTAssertNil(fixture.record)
  }

  @MainActor
  func testDoesNotRetryWhenBridgeWasReconnectedDuringDiscovery() async throws {
    let fixture = RecoveryFixture()
    let replacement = HueConnection(address: "192.0.2.30", id: RecoveryFixture.id)

    do {
      try await fixture.setPower(duringDiscovery: { $0.record = replacement })
      XCTFail("Expected the outdated request to stop after discovery.")
    } catch HueError.disconnected {
      XCTAssertEqual(fixture.attempts.map(\.host), [RecoveryFixture.oldAddress])
      XCTAssertEqual(fixture.record, replacement)
    }
  }

  @MainActor
  func testTrustFailureDoesNotTriggerAddressRecovery() async throws {
    let fixture = RecoveryFixture()
    fixture.addressError = .serverCertificateUntrusted

    do {
      try await fixture.setPower()
      XCTFail("Expected the TLS error to reach the caller.")
    } catch let error as URLError {
      XCTAssertEqual(error.code, .serverCertificateUntrusted)
    }

    XCTAssertEqual(fixture.discoveryCount, 0)
    XCTAssertEqual(fixture.attempts.map(\.host), [RecoveryFixture.oldAddress])
  }

  @MainActor
  func testRepeatedFailuresRespectCooldownAndReconnectingResetsIt() async throws {
    let fixture = RecoveryFixture()
    fixture.discoveryResults = []

    for _ in 0..<2 {
      do {
        try await fixture.setPower()
        XCTFail("Expected the original timeout to reach the caller.")
      } catch let error as URLError {
        XCTAssertEqual(error.code, .timedOut)
      }
    }

    XCTAssertEqual(fixture.discoveryCount, 1)
    XCTAssertEqual(fixture.attempts.map(\.host), [RecoveryFixture.oldAddress, RecoveryFixture.oldAddress])

    fixture.record = HueConnection(address: RecoveryFixture.oldAddress, id: RecoveryFixture.id)
    fixture.discoveryResults = [.init(id: RecoveryFixture.id, internalipaddress: RecoveryFixture.newAddress)]
    try await fixture.setPower()

    XCTAssertEqual(fixture.discoveryCount, 2)
    XCTAssertEqual(fixture.record?.address, RecoveryFixture.newAddress)
  }

  @MainActor
  func testOverlappingLookupsShareDiscoveryAndCancelIndependently() async throws {
    let started = expectation(description: "Discovery request started")
    let cancelled = expectation(description: "First lookup cancelled while discovery is still pending")
    let release = AsyncStream<Void>.makeStream()
    let expected = [DiscoveredHueBridge(id: RecoveryFixture.id, internalipaddress: RecoveryFixture.newAddress)]
    var requests = 0
    let recovery = RecoveryDiscovery {
      requests += 1
      if requests == 1 {
        started.fulfill()
        for await _ in release.stream { break }
      }
      return expected
    }
    let first = Task {
      do {
        _ = try await recovery.bridges(for: UUID())
        XCTFail("Expected the first lookup to be cancelled.")
      } catch is CancellationError {
        cancelled.fulfill()
      }
    }
    await fulfillment(of: [started], timeout: 2)

    // The second caller enters on the main actor before the cancellation task can run.
    let finish = Task {
      first.cancel()
      await fulfillment(of: [cancelled], timeout: 2)
      release.continuation.finish()
    }
    let secondResult = try await recovery.bridges(for: UUID())
    try await first.value
    await finish.value

    XCTAssertEqual(secondResult, expected)
    XCTAssertEqual(requests, 1)
  }
}

@MainActor
private final class RecoveryFixture {
  static let id = "001788fffe123456"
  static let oldAddress = "192.0.2.10"
  static let newAddress = "192.0.2.20"

  struct Attempt: Equatable {
    let host: String?
    let key: String?
  }

  var record: HueConnection? = HueConnection(address: oldAddress, id: id)
  var key = "old-key"
  var addressError: URLError.Code = .timedOut
  var discoveryResults = [
    DiscoveredHueBridge(id: "001788fffe654321", internalipaddress: "192.0.2.40"),
    DiscoveredHueBridge(id: id.uppercased(), internalipaddress: newAddress),
  ]
  private(set) var discoveryCount = 0
  private(set) var attempts: [Attempt] = []
  private var duringDiscovery: @MainActor (RecoveryFixture) -> Void = { _ in }
  private lazy var recovery = RecoveryDiscovery { [unowned self] in
    discoveryCount += 1
    duringDiscovery(self)
    return discoveryResults
  }

  func setPower(
    duringDiscovery: @escaping @MainActor (RecoveryFixture) -> Void = { _ in },
    beforeRetryResponse: @escaping @MainActor (RecoveryFixture) throws -> Void = { _ in }
  ) async throws {
    let lightID = try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-000000000011"))
    self.duringDiscovery = duringDiscovery
    let access = HueConnections.Access(
      record: { self.record?.id == $0 ? self.record : nil },
      key: { self.record?.id == $0 ? self.key : nil },
      recovery: recovery,
      client: { record, key in
        try HueBridge(address: record.address, id: record.id, key: key, caPEM: hueRootCertificates) { request in
          try await self.respond(to: request, beforeRetryResponse: beforeRetryResponse)
        }
      },
      rememberAddress: { self.record = $0 }
    )
    try await HueConnections.use(Self.id, access: access) { bridge in
      try await bridge.setPower(true, lightID: lightID)
    }
  }

  private func respond(
    to request: URLRequest, beforeRetryResponse: @MainActor (RecoveryFixture) throws -> Void
  ) throws -> (Data, URLResponse) {
    let url = try XCTUnwrap(request.url)
    attempts.append(.init(host: url.host, key: request.value(forHTTPHeaderField: "hue-application-key")))
    if url.host == Self.oldAddress { throw URLError(addressError) }
    try beforeRetryResponse(self)
    let data = Data(#"{"errors":[],"data":[{"rid":"00000000-0000-4000-8000-000000000011","rtype":"grouped_light"}]}"#.utf8)
    let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (data, response)
  }
}
