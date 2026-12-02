import Foundation
import OSLog
import TunaKit

struct HueConnection: Equatable, Sendable {
  let id: String
  let generation: UUID
  var address: String
  var settingsRevision: Date?
  var name: String

  init(address: String, id: String, generation: UUID = UUID()) {
    self.generation = generation
    self.id = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    self.address = address.trimmingCharacters(in: .whitespacesAndNewlines)
    name = "Hue Bridge \(self.id.uppercased())"
  }

  func client(key: String) throws -> HueBridge {
    try HueBridge(address: address, id: id, key: key)
  }
}

@MainActor
enum HueConnections {
  nonisolated static let providerIdentifier = "hue-bridge"
  nonisolated static let bridgeIDField = CatalogSettingDefinition(
    key: "BridgeID", type: .string, label: "Bridge ID", defaultValue: "",
    description: "The 16 hexadecimal digits identifying your Philips Hue bridge."
  )

  private static let bundleID = Bundle(for: HueExtension.self).bundleIdentifier ?? "com.brnbw.tuna.plugins.hue"
  private static let store = ExtensionConnectionStore(
    extensionIdentifier: bundleID, providerIdentifier: providerIdentifier
  )
  private static let settings = CatalogSettingStore(catalogIdentifier: bundleID)
  private static let pinsKey = settings.key(for: "VerifiedBridgeIdentities")

  struct Pin: Codable {
    let createdAt: Date
    let bridgeID: String
    let generation: UUID
  }

  struct Target: Equatable, Sendable {
    let row: ExtensionConnectionRecord
    let connection: HueConnection
  }

  struct Inventory {
    var count = 0
    var targets: [String: Target] = [:]
    var pending: [ExtensionConnectionRecord] = []
    var problems: [String] = []
  }

  // The host and SDK do not expose a conditional write. Keep recovered addresses
  // in memory so a rediscovery cannot overwrite a Settings edit or restore a deletion.
  private struct RecoveredAddress {
    let row: ExtensionConnectionRecord
    let address: String
  }

  private static var recoveredAddresses: [UUID: RecoveredAddress] = [:]

  @MainActor
  struct Access {
    let record: @MainActor (String) throws -> HueConnection?
    let key: @MainActor (String) -> String?
    let recovery: RecoveryDiscovery
    let client: @MainActor (HueConnection, String) throws -> HueBridge
    let rememberAddress: @MainActor (HueConnection) -> Void
  }

  private static let liveAccess = Access(
    record: { id in
      guard let target = inventory().targets[id] else { return nil }
      var connection = target.connection
      if let recovered = recoveredAddresses[connection.generation], recovered.row == target.row {
        connection.address = recovered.address
      }
      return connection
    },
    key: { id in inventory().targets[id].flatMap { key(for: $0.row) } },
    recovery: RecoveryDiscovery(load: DiscoveredHueBridge.discover),
    client: { try $0.client(key: $1) },
    rememberAddress: { updated in
      guard let target = inventory().targets[updated.id],
            target.connection.generation == updated.generation else { return }
      recoveredAddresses[updated.generation] = RecoveredAddress(row: target.row, address: updated.address)
    }
  )

  private static var pins: [String: Pin] {
    pins(in: settings.defaults, key: pinsKey)
  }

  static func pins(in defaults: UserDefaults, key: String) -> [String: Pin] {
    guard let data = defaults.data(forKey: key) else { return [:] }
    return (try? JSONDecoder().decode([String: Pin].self, from: data)) ?? [:]
  }

  private static func bridgeID(for row: ExtensionConnectionRecord) -> String {
    row.fieldValue(for: bridgeIDField).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  private static func pin(_ row: ExtensionConnectionRecord, bridgeID: String, generation: UUID) throws {
    try pin(row, bridgeID: bridgeID, generation: generation, among: store.records(), in: settings.defaults, key: pinsKey)
  }

  private static func pin(
    _ row: ExtensionConnectionRecord, bridgeID: String, generation: UUID,
    among rows: [ExtensionConnectionRecord], in defaults: UserDefaults, key: String
  ) throws {
    var current = pins(in: defaults, key: key).filter { id, pin in
      rows.contains { $0.id == id && $0.createdAt == pin.createdAt }
    }
    current[row.id] = Pin(createdAt: row.createdAt, bridgeID: bridgeID, generation: generation)
    defaults.set(try JSONEncoder().encode(current), forKey: key)
  }

  static func key(for row: ExtensionConnectionRecord) -> String? {
    store.accessToken(for: row)
  }

  static func managementRows() -> [ExtensionConnectionRecord] {
    store.orderedRecords()
  }

  struct TestedAddress {
    fileprivate let host: String
    fileprivate let key: String
    fileprivate let generation: UUID
    fileprivate let row: ExtensionConnectionRecord
  }

  static func testAddress(_ input: String, for row: ExtensionConnectionRecord) async throws -> TestedAddress {
    try await connect(input, for: row).tested
  }

  /// Reads the groups of a saved bridge at its saved address, with its saved key and
  /// pinned Bridge ID. Unlike `use(_:operation:)`, it never falls back to discovery.
  static func checkSaved(_ row: ExtensionConnectionRecord) async throws -> HueGroupSnapshot {
    try await connect(row.trimmedBaseURLString, for: row).groups
  }

  private static func connect(
    _ input: String, for row: ExtensionConnectionRecord
  ) async throws -> (tested: TestedAddress, groups: HueGroupSnapshot) {
    let pin = try verifiedPin(for: row, among: currentRows(containing: row))
    let host = try address(from: input)
    guard let key = key(for: row) else {
      throw HueError.configuration("The bridge has no saved application key.")
    }
    let client = try HueBridge(address: host, id: pin.bridgeID, key: key)
    let groups = try await client.groups()
    try Task.checkCancellation()
    let currentPin = try verifiedPin(for: row, among: currentRows(containing: row))
    guard currentPin.generation == pin.generation, self.key(for: row) == key else { throw changedConnection }
    return (TestedAddress(host: host, key: key, generation: pin.generation, row: row), groups)
  }

  static func update(
    _ row: ExtensionConnectionRecord, name: String, address input: String, tested: TestedAddress?
  ) async throws -> Bool {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let addressChanged = !hasSameAddress(input, as: row)
    guard !name.isEmpty else { throw HueError.configuration("Enter a name for the bridge.") }
    guard name != row.trimmedDisplayName || addressChanged else { return false }

    var updated = row
    updated.displayName = name
    var checked: TestedAddress?
    if addressChanged {
      let host = try address(from: input)
      if let tested, tested.host == host, tested.row == row {
        checked = tested
      } else {
        checked = try await testAddress(input, for: row)
      }
      updated.baseURLString = "https://\(host)"
    }

    try Task.checkCancellation()
    let rows = try currentRows(containing: row)
    guard let key = key(for: row) else {
      throw HueError.configuration("The bridge has no saved application key.")
    }
    if let checked {
      let pin = try verifiedPin(for: row, among: rows)
      guard checked.key == key, pin.generation == checked.generation else { throw changedConnection }
    }
    try store.save(updated, accessToken: key, refreshToken: store.refreshToken(for: row))
    return true
  }

  static func remove(_ row: ExtensionConnectionRecord) throws {
    _ = try currentRows(containing: row)
    try store.delete(recordID: row.id)
    if let generation = pins[row.id]?.generation {
      recoveredAddresses.removeValue(forKey: generation)
    }
  }

  private static let changedConnection = HueError.configuration(
    "This connection changed. Reopen Manage Hue Bridges and try again."
  )

  private static func currentRows(containing row: ExtensionConnectionRecord) throws -> [ExtensionConnectionRecord] {
    let rows = store.records()
    guard rows.contains(row) else { throw changedConnection }
    return rows
  }

  private static func verifiedPin(for row: ExtensionConnectionRecord, among rows: [ExtensionConnectionRecord]) throws -> Pin {
    let id = bridgeID(for: row)
    guard let pin = pins[row.id], pin.createdAt == row.createdAt, pin.bridgeID == id else {
      throw HueError.configuration("Verify this bridge before testing its address.")
    }
    guard rows.filter({ bridgeID(for: $0) == id }).count == 1 else {
      throw HueError.configuration("Remove duplicate connections for this Bridge ID before testing.")
    }
    return pin
  }

  static func address(from input: String) throws -> String {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    let candidate = value.contains("://") ? value : "https://\(value)"
    if let url = URLComponents(string: candidate), url.scheme?.lowercased() == "https",
       url.user == nil, url.password == nil, url.port == nil,
       url.query == nil, url.fragment == nil,
       url.percentEncodedPath.isEmpty || url.percentEncodedPath == "/",
       let host = url.host, url.percentEncodedHost == host,
       (try? HueBridge.origin(address: host, port: nil)) != nil {
      return host.lowercased()
    }
    throw HueError.configuration("Enter a bridge IPv4 address or local hostname using HTTPS.")
  }

  /// The bridge host shown for a saved connection, or its raw address when that is invalid.
  static func host(of row: ExtensionConnectionRecord) -> String {
    (try? address(from: row.trimmedBaseURLString)) ?? row.trimmedBaseURLString
  }

  /// Whether the entered bare host or HTTPS URL names the saved bridge address.
  static func hasSameAddress(_ input: String, as row: ExtensionConnectionRecord) -> Bool {
    host(of: row) == ((try? address(from: input)) ?? input.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  static func inventory() -> Inventory {
    inventory(rows: store.orderedRecords(), pins: pins)
  }

  static func inventory(rows: [ExtensionConnectionRecord], pins: [String: Pin]) -> Inventory {
    let byBridgeID = Dictionary(grouping: rows, by: bridgeID(for:))
    var result = Inventory(count: rows.count)
    for row in rows {
      let id = bridgeID(for: row)
      let name = row.trimmedDisplayName.isEmpty ? "Hue Bridge \(id.uppercased())" : row.trimmedDisplayName
      guard HueBridge.isCanonicalID(id) else {
        result.problems.append("\(name): Enter a valid Bridge ID in Connections.")
        continue
      }
      guard byBridgeID[id]?.count == 1 else {
        result.problems.append("\(name): Remove duplicate connections for Bridge ID \(id.uppercased()).")
        continue
      }
      guard let address = try? address(from: row.trimmedBaseURLString) else {
        result.problems.append("\(name): Enter a valid HTTPS address in Connections.")
        continue
      }
      guard let pin = pins[row.id], pin.createdAt == row.createdAt else {
        result.pending.append(row)
        continue
      }
      guard pin.bridgeID == id else {
        result.problems.append("\(name): Restore the original Bridge ID or remove and add the connection again.")
        continue
      }
      var connection = HueConnection(address: address, id: id, generation: pin.generation)
      connection.name = name
      connection.settingsRevision = row.updatedAt
      result.targets[id] = Target(row: row, connection: connection)
    }
    return result
  }

  static func add(address: String, id: String, key: String) async throws -> String {
    var connection = HueConnection(address: address, id: id)
    try requireNew(connection.id)
    let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
    let client = try connection.client(key: key)
    async let name = try? client.name()
    _ = try await client.groups()
    if let name = await name, !name.isEmpty { connection.name = name }
    try Task.checkCancellation()
    try requireNew(connection.id)

    var row = ExtensionConnectionRecord(
      providerIdentifier: providerIdentifier, displayName: connection.name,
      baseURLString: "https://\(connection.address)"
    )
    row.fieldValues[bridgeIDField.key] = connection.id
    try store.save(row, accessToken: key)
    guard let saved = store.records().first(where: { $0.id == row.id }), self.key(for: saved) == key else {
      throw HueError.configuration("Could not read back the saved Hue connection. Check it in Tuna Settings.")
    }
    try pin(saved, bridgeID: connection.id, generation: connection.generation)
    return connection.name
  }

  static func savedBridgeIDs() -> Set<String> {
    Set(store.records().map(bridgeID(for:)))
  }

  static func requireNew(_ id: String) throws {
    guard !savedBridgeIDs().contains(id) else {
      throw HueError.configuration("This Hue bridge already has a connection. Check Hue Control in Tuna’s Sources settings.")
    }
  }

  static func verificationCandidate(_ row: ExtensionConnectionRecord) async throws -> String {
    let client = try HueBridge(address: address(from: row.trimmedBaseURLString), id: bridgeID(for: row))
    return try await client.name() ?? ""
  }

  static func verify(_ row: ExtensionConnectionRecord) async throws {
    let id = bridgeID(for: row)
    guard inventory().pending.contains(row), let key = key(for: row) else {
      throw HueError.configuration("The connection changed or has no application key. Check it in Tuna Settings.")
    }
    let client = try HueBridge(address: address(from: row.trimmedBaseURLString), id: id, key: key)
    _ = try await client.groups()
    try Task.checkCancellation()
    guard inventory().pending.contains(row), self.key(for: row) == key else {
      throw HueError.configuration("The connection changed during verification. Try again.")
    }
    try pin(row, bridgeID: id, generation: UUID())
  }

  static func use<T: Sendable>(
    _ id: String, access: Access = liveAccess, operation: (HueBridge) async throws -> T
  ) async throws -> T {
    guard let record = try access.record(id) else { throw HueError.disconnected }
    guard let key = access.key(id) else {
      throw HueError.configuration("Could not read the Hue key for \(record.name) from Keychain.")
    }
    let client = try access.client(record, key)
    do {
      return try await operation(client)
    } catch let error as URLError {
      try Task.checkCancellation()
      guard canRecoverAddress(after: error) else { throw error }
      guard var current = try access.record(id), current.generation == record.generation,
            current.settingsRevision == record.settingsRevision else {
        throw HueError.disconnected
      }
      var discoveredAddress: String?
      if current.address == record.address {
        let discovered = try await access.recovery.bridges(for: record.generation)
        discoveredAddress = discovered.first {
          $0.id.lowercased() == id && $0.internalipaddress != record.address
        }?.internalipaddress
        // A concurrent request may already have found a new address.
        guard let latest = try access.record(id), latest.generation == record.generation,
              latest.settingsRevision == record.settingsRevision else {
          throw HueError.disconnected
        }
        current = latest
      }
      guard let retryAddress = current.address == record.address ? discoveredAddress : current.address else {
        throw error
      }
      guard access.key(id) == key else {
        throw HueError.disconnected
      }
      var updated = current
      updated.address = retryAddress
      let result = try await operation(access.client(updated, key))
      try Task.checkCancellation()
      if updated.address != current.address, try access.record(id) == current, access.key(id) == key {
        access.rememberAddress(updated)
      }
      return result
    }
  }

  private static func canRecoverAddress(after error: URLError) -> Bool {
    switch error.code {
    case .timedOut, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .networkConnectionLost:
      return true
    default:
      return false
    }
  }
}

// MARK: - Hue Control 0.1 bridges

extension HueConnections {
  /// A bridge as Hue Control 0.1 saved it: a JSON object keyed by Bridge ID in the
  /// `Bridges` setting, with the application key in Keychain under `<bundle ID>.bridges`.
  struct LegacyBridge: Codable, Equatable {
    let id: String
    let generation: UUID
    let address: String
    let name: String
  }

  /// Where 0.1 bridges are read from and migrated bridges are written to.
  @MainActor
  struct LegacyStorage {
    let defaults: UserDefaults
    let bridgesKey: String
    let pinsKey: String
    let readKey: @MainActor (String) -> KeychainReadResult
    let deleteKey: @MainActor (String) -> Bool
    let records: @MainActor () -> [ExtensionConnectionRecord]
    let save: @MainActor (ExtensionConnectionRecord, String) throws -> Void
    let accessToken: @MainActor (ExtensionConnectionRecord) -> String?

    // Same bundle ID derivation as 0.1, so Dev builds migrate their own Dev data.
    static let live = LegacyStorage(
      defaults: settings.defaults,
      bridgesKey: settings.key(for: "Bridges"),
      pinsKey: HueConnections.pinsKey,
      readKey: { KeychainStore.readString(service: legacyService, account: $0) },
      deleteKey: { KeychainStore.delete(service: legacyService, account: $0) },
      records: { store.records() },
      save: { try store.save($0, accessToken: $1) },
      accessToken: { store.accessToken(for: $0) }
    )

    private static let legacyService = "\(settings.catalogIdentifier).bridges"
  }

  private static let migrationLogger = Logger(subsystem: "com.brnbw.tuna.plugins.hue", category: "migration")

  /// Moves bridges saved by Hue Control 0.1 into trusted Tuna connections.
  ///
  /// Without 0.1 data this is a single defaults read. A bridge whose Bridge ID already has a
  /// connection keeps that connection and loses its old copy. Old data for a bridge is removed
  /// only after its connection and pin are saved; anything that fails stays for the next scan.
  static func migrateLegacyBridges(_ legacy: LegacyStorage = .live) {
    guard let data = legacy.defaults.data(forKey: legacy.bridgesKey) else { return }
    let bridges: [String: LegacyBridge]
    do {
      bridges = try JSONDecoder().decode([String: LegacyBridge].self, from: data)
    } catch {
      migrationLogger.error("Could not read Hue Control 0.1 bridges: \(error, privacy: .private)")
      return
    }

    var remaining = bridges
    for (storedID, bridge) in bridges.sorted(by: { $0.key < $1.key }) {
      let id = bridge.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      // Reuse the legacy generation to recognize our own row if a previous save was interrupted.
      let migratedID = "hue-legacy-\(bridge.generation.uuidString.lowercased())"
      let matches = legacy.records().filter { bridgeID(for: $0) == id }
      // Settings may have added a second row. Keep the legacy copy until the duplicate is resolved.
      guard matches.count <= 1 else { continue }
      let existing = matches.first
      if let existing, existing.id != migratedID {
        // A connection created separately takes precedence.
        if removeLegacyKey(storedID, from: legacy) { remaining.removeValue(forKey: storedID) }
        continue
      }
      let existingKey = existing.flatMap(legacy.accessToken)
      if let existing, let pin = pins(in: legacy.defaults, key: legacy.pinsKey)[existing.id],
         pin.createdAt == existing.createdAt, pin.bridgeID == id {
        // A pinned row may have been edited since migration. Only retry legacy cleanup.
        if existingKey?.isEmpty == false, removeLegacyKey(storedID, from: legacy) {
          remaining.removeValue(forKey: storedID)
        }
        continue
      }
      // TunaKit cannot distinguish a missing key from an unreadable one for an existing row.
      if existing != nil, existingKey == nil { continue }
      guard let key = legacy.readKey(storedID).value?.trimmingCharacters(in: .whitespacesAndNewlines),
            !key.isEmpty else {
        migrationLogger.error("No readable 0.1 application key for Hue bridge \(id, privacy: .private)")
        continue
      }

      let address = bridge.address.trimmingCharacters(in: .whitespacesAndNewlines)
      let name = bridge.name.trimmingCharacters(in: .whitespacesAndNewlines)
      // 0.1 only saved hosts that `address(from:)` accepts. Should one not parse, keep it as
      // typed so the connection reports an invalid address that can be fixed in Settings.
      var row = existing ?? ExtensionConnectionRecord(
        id: migratedID,
        providerIdentifier: providerIdentifier,
        displayName: name.isEmpty ? "Hue Bridge \(id.uppercased())" : name,
        baseURLString: "https://\((try? self.address(from: address)) ?? address)"
      )
      row.fieldValues[bridgeIDField.key] = id
      do {
        if existing == nil { try legacy.save(row, key) }
        let rows = legacy.records()
        guard let saved = rows.first(where: { $0.id == row.id }), legacy.accessToken(saved) == key else {
          throw HueError.configuration("Could not read back the migrated Hue connection.")
        }
        // 0.1 already trusted this key for this Bridge ID, so pin it like a fresh pairing.
        try pin(saved, bridgeID: id, generation: bridge.generation, among: rows,
                in: legacy.defaults, key: legacy.pinsKey)
      } catch {
        migrationLogger.error(
          "Could not migrate Hue bridge \(id, privacy: .private): \(error.localizedDescription, privacy: .private)"
        )
        continue
      }
      if removeLegacyKey(storedID, from: legacy) { remaining.removeValue(forKey: storedID) }
    }

    guard remaining.count != bridges.count else { return }
    if remaining.isEmpty {
      legacy.defaults.removeObject(forKey: legacy.bridgesKey)
    } else if let data = try? JSONEncoder().encode(remaining) {
      legacy.defaults.set(data, forKey: legacy.bridgesKey)
    }
    migrationLogger.info("Migrated \(bridges.count - remaining.count, privacy: .public) Hue Control 0.1 bridge(s); \(remaining.count, privacy: .public) left for a later attempt")
  }

  /// Whether the 0.1 Keychain item is gone. A failure keeps the old record for a retry.
  private static func removeLegacyKey(_ id: String, from legacy: LegacyStorage) -> Bool {
    if legacy.deleteKey(id) || legacy.readKey(id) == .notFound { return true }
    migrationLogger.error("Could not remove the 0.1 application key for Hue bridge \(id, privacy: .private)")
    return false
  }
}

@MainActor
final class RecoveryDiscovery {
  private static let cooldown: Duration = .seconds(120)
  private let load: @MainActor () async throws -> [DiscoveredHueBridge]
  private let clock = ContinuousClock()
  private var cooldowns: [UUID: ContinuousClock.Instant] = [:]
  private var request: (id: UUID, task: Task<Void, Never>)?
  private var waiters: [UUID: CheckedContinuation<[DiscoveredHueBridge], Never>] = [:]

  init(load: @escaping @MainActor () async throws -> [DiscoveredHueBridge]) {
    self.load = load
  }

  func bridges(for generation: UUID) async throws -> [DiscoveredHueBridge] {
    try Task.checkCancellation()
    let now = clock.now
    cooldowns = cooldowns.filter { $0.value > now }
    // Joining an in-flight lookup does not make another request to the discovery service.
    guard request != nil || cooldowns[generation] == nil else { return [] }
    cooldowns[generation] = now.advanced(by: Self.cooldown)

    let waiterID = UUID()
    let bridges: [DiscoveredHueBridge] = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        waiters[waiterID] = continuation
        if request == nil { startRequest() }
      }
    } onCancel: {
      Task { @MainActor in self.cancel(waiterID) }
    }
    try Task.checkCancellation()
    return bridges
  }

  private func startRequest() {
    let requestID = UUID()
    request = (requestID, Task {
      let bridges = (try? await load()) ?? []
      guard request?.id == requestID else { return }
      request = nil
      let pending = waiters.values
      waiters.removeAll()
      for waiter in pending { waiter.resume(returning: bridges) }
    })
  }

  private func cancel(_ waiterID: UUID) {
    guard let waiter = waiters.removeValue(forKey: waiterID) else { return }
    if waiters.isEmpty {
      request?.task.cancel()
      request = nil
    }
    waiter.resume(returning: [])
  }
}
