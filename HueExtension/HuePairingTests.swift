import Foundation
import TunaKit
import XCTest

@testable import TunaHue

final class HuePairingTests: XCTestCase {
  @MainActor
  func testOnlyAddBridgeCommandOffersConnectHueBridgeSearchKey() {
    let catalog = HueBridgeCommandsCatalog(definition: .init(
      identifier: "hue.bridge-commands", name: "Hue Bridge Commands", enabledByDefault: true, settings: []
    ))
    let alias = "Connect Hue Bridge"

    XCTAssertTrue(catalog.bridgeCommand().searchKeys.contains(alias))
    XCTAssertFalse(catalog.bridgeCommand(first: true).searchKeys.contains(alias))
    XCTAssertFalse(catalog.verificationCommand().searchKeys.contains(alias))
  }

  @MainActor
  func testBridgeCommandsReturnBackgroundWorkBeforeInteraction() async throws {
    let catalog = HueBridgeCommandsCatalog(definition: .init(
      identifier: "hue.bridge-commands", name: "Hue Bridge Commands", enabledByDefault: true, settings: []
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

final class HueLegacyMigrationTests: XCTestCase {
  private static let bridgeA = "001788fffe123456"
  private static let bridgeB = "001788fffeabcdef"
  private static let generationA = "11111111-2222-3333-4444-555555555555"
  private static let generationB = "66666666-7777-8888-9999-000000000000"
  // Exactly what Hue Control 0.1 wrote: `JSONEncoder().encode([String: HueConnection])`.
  private static let legacyJSON = """
    {"\(bridgeA)":{"id":"\(bridgeA)","generation":"\(generationA)","address":"192.168.1.20","name":"Living Room Bridge"},\
    "\(bridgeB)":{"id":"\(bridgeB)","generation":"\(generationB)","address":"Hue-Bridge.local","name":"Hue Bridge 001788FFFEABCDEF"}}
    """

  @MainActor
  func testMigratesLegacyBridgesAsTrustedConnections() throws {
    let fixture = try MigrationFixture()
    fixture.seedLegacy()

    HueConnections.migrateLegacyBridges(fixture.storage)

    let a = try XCTUnwrap(fixture.row(for: Self.bridgeA))
    XCTAssertEqual(a.providerIdentifier, HueConnections.providerIdentifier)
    XCTAssertEqual(a.displayName, "Living Room Bridge")
    XCTAssertEqual(a.baseURLString, "https://192.168.1.20")
    XCTAssertEqual(fixture.tokens[a.id], "key-a")
    let b = try XCTUnwrap(fixture.row(for: Self.bridgeB))
    XCTAssertEqual(b.displayName, "Hue Bridge 001788FFFEABCDEF")
    XCTAssertEqual(b.baseURLString, "https://hue-bridge.local")
    XCTAssertEqual(fixture.tokens[b.id], "key-b")

    let inventory = HueConnections.inventory(rows: fixture.rows, pins: fixture.pins)
    XCTAssertEqual(Set(inventory.targets.keys), [Self.bridgeA, Self.bridgeB])
    XCTAssertEqual(inventory.pending, [])
    XCTAssertEqual(inventory.problems, [])
    XCTAssertEqual(inventory.targets[Self.bridgeA]?.connection.address, "192.168.1.20")
    XCTAssertEqual(inventory.targets[Self.bridgeA]?.connection.generation, UUID(uuidString: Self.generationA))

    XCTAssertNil(fixture.defaults.object(forKey: fixture.storage.bridgesKey))
    XCTAssertEqual(fixture.keychain, [:])
  }

  @MainActor
  func testKeepsExistingConnectionAndDropsLegacyCopy() throws {
    let fixture = try MigrationFixture()
    var existing = ExtensionConnectionRecord(
      providerIdentifier: HueConnections.providerIdentifier, displayName: "Already Connected",
      baseURLString: "https://192.168.1.99"
    )
    existing.fieldValues[HueConnections.bridgeIDField.key] = Self.bridgeA.uppercased()
    fixture.rows = [existing]
    fixture.tokens[existing.id] = "existing-key"
    fixture.seedLegacy()

    HueConnections.migrateLegacyBridges(fixture.storage)

    XCTAssertEqual(fixture.rows.filter { $0.fieldValue(for: HueConnections.bridgeIDField).lowercased() == Self.bridgeA }, [existing])
    XCTAssertEqual(fixture.tokens[existing.id], "existing-key")
    XCTAssertNil(fixture.pins[existing.id])
    XCTAssertNotNil(fixture.row(for: Self.bridgeB))
    XCTAssertNil(fixture.defaults.object(forKey: fixture.storage.bridgesKey))
    XCTAssertEqual(fixture.keychain, [:])
  }

  @MainActor
  func testDoesNothingWithoutLegacyData() throws {
    let fixture = try MigrationFixture()
    var existing = ExtensionConnectionRecord(
      providerIdentifier: HueConnections.providerIdentifier, displayName: "Bridge", baseURLString: "https://192.168.1.20"
    )
    existing.fieldValues[HueConnections.bridgeIDField.key] = Self.bridgeA
    fixture.rows = [existing]

    HueConnections.migrateLegacyBridges(fixture.storage)

    XCTAssertEqual(fixture.keychainReads, 0)
    XCTAssertEqual(fixture.saves, 0)
    XCTAssertEqual(fixture.rows, [existing])
    XCTAssertTrue(fixture.defaults.persistentDomain(forName: fixture.suiteName)?.isEmpty ?? true)
  }

  @MainActor
  func testFailedSaveKeepsThatBridgeForRetryAndMigratesOthers() throws {
    let fixture = try MigrationFixture()
    fixture.seedLegacy()
    fixture.failingBridgeIDs = [Self.bridgeA]

    HueConnections.migrateLegacyBridges(fixture.storage)

    XCTAssertNil(fixture.row(for: Self.bridgeA))
    XCTAssertNotNil(fixture.row(for: Self.bridgeB))
    XCTAssertEqual(try Set(fixture.legacyBridges().keys), [Self.bridgeA])
    XCTAssertEqual(fixture.keychain, [Self.bridgeA: "key-a"])

    fixture.failingBridgeIDs = []
    HueConnections.migrateLegacyBridges(fixture.storage)

    XCTAssertEqual(fixture.rows.count, 2)
    XCTAssertEqual(Set(HueConnections.inventory(rows: fixture.rows, pins: fixture.pins).targets.keys), [Self.bridgeA, Self.bridgeB])
    XCTAssertNil(fixture.defaults.object(forKey: fixture.storage.bridgesKey))
    XCTAssertEqual(fixture.keychain, [:])
  }

  @MainActor
  func testRetriesMigrationWhenTheSavedConnectionKeyWasUnreadable() throws {
    let fixture = try MigrationFixture()
    fixture.seedLegacy()
    fixture.unreadableBridgeIDs = [Self.bridgeA]

    HueConnections.migrateLegacyBridges(fixture.storage)

    let saved = try XCTUnwrap(fixture.row(for: Self.bridgeA))
    XCTAssertNil(fixture.pins[saved.id])
    XCTAssertEqual(fixture.keychain[Self.bridgeA], "key-a")

    fixture.tokens[saved.id] = "replacement-key"
    HueConnections.migrateLegacyBridges(fixture.storage)
    XCTAssertEqual(fixture.tokens[saved.id], "replacement-key")
    XCTAssertEqual(fixture.keychain[Self.bridgeA], "key-a")

    fixture.unreadableBridgeIDs = []
    HueConnections.migrateLegacyBridges(fixture.storage)
    XCTAssertEqual(fixture.tokens[saved.id], "replacement-key")
    XCTAssertEqual(fixture.keychain[Self.bridgeA], "key-a")
    XCTAssertNil(fixture.pins[saved.id])

    fixture.tokens[saved.id] = "key-a"
    HueConnections.migrateLegacyBridges(fixture.storage)

    XCTAssertEqual(fixture.row(for: Self.bridgeA)?.id, saved.id)
    XCTAssertEqual(fixture.pins[saved.id]?.bridgeID, Self.bridgeA)
    XCTAssertNil(fixture.keychain[Self.bridgeA])
    XCTAssertNil(fixture.defaults.object(forKey: fixture.storage.bridgesKey))
  }

  @MainActor
  func testCleanupRetryDoesNotOverwriteAnUnreadableReplacementKey() throws {
    let fixture = try MigrationFixture()
    fixture.seedLegacy()
    fixture.keychainDeleteFails = true
    HueConnections.migrateLegacyBridges(fixture.storage)

    let saved = try XCTUnwrap(fixture.row(for: Self.bridgeA))
    fixture.tokens[saved.id] = "replacement-key"
    fixture.unreadableBridgeIDs = [Self.bridgeA]
    fixture.keychainDeleteFails = false
    HueConnections.migrateLegacyBridges(fixture.storage)

    XCTAssertEqual(fixture.tokens[saved.id], "replacement-key")
    XCTAssertEqual(fixture.keychain[Self.bridgeA], "key-a")

    fixture.unreadableBridgeIDs = []
    HueConnections.migrateLegacyBridges(fixture.storage)

    XCTAssertEqual(fixture.tokens[saved.id], "replacement-key")
    XCTAssertNil(fixture.keychain[Self.bridgeA])
  }

  @MainActor
  func testFailedKeychainDeleteKeepsLegacyRecordUntilRetryRemovesIt() throws {
    let fixture = try MigrationFixture()
    fixture.seedLegacy()
    fixture.keychainDeleteFails = true

    HueConnections.migrateLegacyBridges(fixture.storage)

    XCTAssertEqual(fixture.rows.count, 2)
    XCTAssertEqual(try Set(fixture.legacyBridges().keys), [Self.bridgeA, Self.bridgeB])

    fixture.keychainDeleteFails = false
    HueConnections.migrateLegacyBridges(fixture.storage)

    XCTAssertEqual(fixture.rows.count, 2)
    XCTAssertEqual(fixture.saves, 2)
    XCTAssertNil(fixture.defaults.object(forKey: fixture.storage.bridgesKey))
    XCTAssertEqual(fixture.keychain, [:])
  }

  @MainActor
  func testSecondRunIsANoOp() throws {
    let fixture = try MigrationFixture()
    fixture.seedLegacy()
    HueConnections.migrateLegacyBridges(fixture.storage)
    let rows = fixture.rows
    let tokens = fixture.tokens
    let domain = fixture.defaults.persistentDomain(forName: fixture.suiteName) as? [String: Data]
    let reads = fixture.keychainReads

    HueConnections.migrateLegacyBridges(fixture.storage)

    XCTAssertEqual(fixture.rows, rows)
    XCTAssertEqual(fixture.tokens, tokens)
    XCTAssertEqual(fixture.saves, 2)
    XCTAssertEqual(fixture.keychainReads, reads)
    XCTAssertEqual(fixture.defaults.persistentDomain(forName: fixture.suiteName) as? [String: Data], domain)
  }

  @MainActor
  private final class MigrationFixture {
    let suiteName = "com.brnbw.tuna.plugins.hue.tests.migration.\(UUID().uuidString)"
    let defaults: UserDefaults
    var keychain: [String: String] = [:]
    var rows: [ExtensionConnectionRecord] = []
    var tokens: [String: String] = [:]
    var failingBridgeIDs: Set<String> = []
    var unreadableBridgeIDs: Set<String> = []
    var keychainDeleteFails = false
    private(set) var keychainReads = 0
    private(set) var saves = 0

    init() throws {
      defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    deinit {
      UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    var storage: HueConnections.LegacyStorage {
      HueConnections.LegacyStorage(
        defaults: defaults, bridgesKey: "hue.Bridges", pinsKey: "hue.VerifiedBridgeIdentities",
        readKey: { [unowned self] account in
          keychainReads += 1
          return keychain[account].map(KeychainReadResult.found) ?? .notFound
        },
        deleteKey: { [unowned self] account in
          guard !keychainDeleteFails else { return false }
          return keychain.removeValue(forKey: account) != nil
        },
        records: { [unowned self] in rows },
        save: { [unowned self] row, token in
          if failingBridgeIDs.contains(row.fieldValue(for: HueConnections.bridgeIDField)) {
            throw HueError.configuration("Save failed.")
          }
          saves += 1
          rows.removeAll { $0.id == row.id }
          rows.append(row)
          tokens[row.id] = token
        },
        accessToken: { [unowned self] row in
          unreadableBridgeIDs.contains(row.fieldValue(for: HueConnections.bridgeIDField)) ? nil : tokens[row.id]
        }
      )
    }

    var pins: [String: HueConnections.Pin] {
      HueConnections.pins(in: defaults, key: storage.pinsKey)
    }

    func seedLegacy() {
      defaults.set(Data(HueLegacyMigrationTests.legacyJSON.utf8), forKey: storage.bridgesKey)
      keychain[HueLegacyMigrationTests.bridgeA] = "key-a"
      keychain[HueLegacyMigrationTests.bridgeB] = "key-b"
    }

    func legacyBridges() throws -> [String: HueConnections.LegacyBridge] {
      let data = try XCTUnwrap(defaults.data(forKey: storage.bridgesKey))
      return try JSONDecoder().decode([String: HueConnections.LegacyBridge].self, from: data)
    }

    func row(for bridgeID: String) -> ExtensionConnectionRecord? {
      rows.first { $0.fieldValue(for: HueConnections.bridgeIDField) == bridgeID }
    }
  }
}
