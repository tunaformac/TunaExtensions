import Foundation
import Network
import os
import Security
import XCTest

@testable import TunaHue

final class HueTLSTests: XCTestCase {
  private static let bridgeID = "001788fffe123456"
  private static let applicationKey = "synthetic-hue-test-key"
  private static let lightID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 0x11))

  func testTrustedCertificateForBridgeReceivesApplicationKey() async throws {
    let server = try HueTLSServer(identity: "leaf")
    defer { server.stop() }
    let bridge = try await makeBridge(server: server)

    try await bridge.setPower(true, lightID: Self.lightID)

    XCTAssertEqual(server.applicationKeys, [Self.applicationKey])
  }

  func testCredentialedPowerRequestRefusesRedirect() async throws {
    let server = try HueTLSServer(identity: "leaf", redirectsPowerRequest: true)
    defer { server.stop() }
    let bridge = try await makeBridge(server: server)

    do {
      try await bridge.setPower(true, lightID: Self.lightID)
      XCTFail("Expected the redirect response to be returned as an HTTP error.")
    } catch HueError.http(let status) {
      XCTAssertEqual(status, 307)
    }

    XCTAssertEqual(server.applicationKeys, [Self.applicationKey])
  }

  func testCertificateFromWrongCAIsRejectedBeforeSendingApplicationKey() async throws {
    try await assertTrustRejected(identity: "leaf", anchor: "other")
  }

  func testTrustedCertificateForWrongBridgeIsRejectedBeforeSendingApplicationKey() async throws {
    try await assertTrustRejected(identity: "leaf", bridgeID: "001788fffe654321")
  }

  func testSelfSignedCertificateIsRejectedBeforeSendingApplicationKey() async throws {
    try await assertTrustRejected(identity: "self-signed")
  }

  private func assertTrustRejected(
    identity: String, anchor: String = "trusted", bridgeID: String = bridgeID,
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let server = try HueTLSServer(identity: identity)
    defer { server.stop() }
    let bridge = try await makeBridge(server: server, anchor: anchor, bridgeID: bridgeID)

    do {
      try await bridge.setPower(true, lightID: Self.lightID)
      XCTFail("Expected TLS trust rejection.", file: file, line: line)
    } catch let error as URLError {
      XCTAssertTrue(
        [.cancelled, .serverCertificateUntrusted, .secureConnectionFailed].contains(error.code),
        "Expected TLS trust rejection, got \(error).", file: file, line: line
      )
    }

    XCTAssertTrue(server.applicationKeys.isEmpty, "The server received the application key.", file: file, line: line)
  }

  private func makeBridge(
    server: HueTLSServer, anchor: String = "trusted", bridgeID: String = bridgeID
  ) async throws -> HueBridge {
    let port = try await server.start()
    let caPEM = try String(contentsOf: HueTLSFixture.url(anchor, extension: "pem"), encoding: .utf8)
    return try HueBridge(
      address: "127.0.0.1", id: bridgeID, key: Self.applicationKey, caPEM: caPEM, port: Int(port)
    )
  }
}

private enum HueTLSFixture {
  static func url(_ name: String, extension suffix: String) throws -> URL {
    try XCTUnwrap(Bundle(for: HueTLSTests.self).url(
      forResource: name, withExtension: suffix, subdirectory: "HueTLSFixtures"
    ))
  }

  static func serverIdentity(_ name: String) throws -> sec_identity_t {
    let data = try Data(contentsOf: url(name, extension: "p12"))
    // Synthetic identities used only by this test target. Keep them out of the user's Keychain.
    let options: [String: Any] = [
      kSecImportExportPassphrase as String: "hue-tls-test",
      kSecImportToMemoryOnly as String: true,
    ]
    var items: CFArray?
    let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
    guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    let entries = try XCTUnwrap(items as? [[String: Any]])
    let identity = try XCTUnwrap(entries.first?[kSecImportItemIdentity as String])
    return try XCTUnwrap(sec_identity_create(identity as! SecIdentity))
  }
}

private final class HueTLSServer: Sendable {
  private let listener: NWListener
  private let redirectsPowerRequest: Bool
  private let queue = DispatchQueue(label: "HueTLSTests")
  private let keys = OSAllocatedUnfairLock(initialState: [String]())

  var applicationKeys: [String] { keys.withLock { $0 } }

  init(identity: String, redirectsPowerRequest: Bool = false) throws {
    self.redirectsPowerRequest = redirectsPowerRequest
    let tls = NWProtocolTLS.Options()
    sec_protocol_options_set_local_identity(
      tls.securityProtocolOptions, try HueTLSFixture.serverIdentity(identity)
    )
    // Each case must evaluate the presented certificate, even if a port is reused.
    sec_protocol_options_set_tls_tickets_enabled(tls.securityProtocolOptions, false)
    sec_protocol_options_set_tls_resumption_enabled(tls.securityProtocolOptions, false)
    let parameters = NWParameters(tls: tls)
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: parameters)
  }

  func start() async throws -> UInt16 {
    let ready = XCTestExpectation(description: "Loopback TLS listener ready")
    listener.stateUpdateHandler = { state in
      if case .ready = state { ready.fulfill() }
    }
    listener.newConnectionHandler = { [weak self] connection in
      guard let self else { connection.cancel(); return }
      connection.start(queue: queue)
      receiveRequest(from: connection)
    }
    listener.start(queue: queue)
    let result = await XCTWaiter.fulfillment(of: [ready], timeout: 5)
    XCTAssertEqual(result, .completed)
    return try XCTUnwrap(listener.port?.rawValue)
  }

  func stop() {
    listener.cancel()
  }

  private func receiveRequest(from connection: NWConnection, buffered: Data = Data()) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, complete, error in
      guard let self, let data, error == nil else { connection.cancel(); return }
      let request = buffered + data
      if let endOfHeaders = request.range(of: Data("\r\n\r\n".utf8)) {
        let headers = String(decoding: request[..<endOfHeaders.lowerBound], as: UTF8.self)
        for header in headers.components(separatedBy: "\r\n") {
          let parts = header.split(separator: ":", maxSplits: 1)
          if parts.count == 2, parts[0].lowercased() == "hue-application-key" {
            let key = parts[1].trimmingCharacters(in: .whitespaces)
            keys.withLock { $0.append(key) }
          }
        }
        let response: String
        if redirectsPowerRequest, headers.hasPrefix("PUT /clip/v2/resource/grouped_light/") {
          response = "HTTP/1.1 307 Temporary Redirect\r\nLocation: /redirected\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        } else {
          let body = #"{"errors":[],"data":[{"rid":"00000000-0000-4000-8000-000000000011","rtype":"grouped_light"}]}"#
          response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        }
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
      } else if !complete && request.count < 16_384 {
        receiveRequest(from: connection, buffered: request)
      } else {
        connection.cancel()
      }
    }
  }
}
