import Foundation
import TunaKit

struct HueConnection: Codable, Equatable, Sendable {
  let id: String
  let generation: UUID
  var address: String
  var name: String

  init(address: String, id: String) {
    generation = UUID()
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
  private static let settings = CatalogSettingStore(
    catalogIdentifier: Bundle(for: HueExtension.self).bundleIdentifier ?? "com.brnbw.tuna.plugins.hue"
  )
  private static let recordsKey = settings.key(for: "Bridges")
  private static let service = "\(settings.catalogIdentifier).bridges"

  @MainActor
  struct Access {
    let record: @MainActor (String) throws -> HueConnection?
    let key: @MainActor (String) -> String?
    let recovery: RecoveryDiscovery
    let client: @MainActor (HueConnection, String) throws -> HueBridge
    let saveChanges: @MainActor (HueConnection, HueConnection) throws -> Void
  }

  private static let liveAccess = Access(
    record: { try records()[$0] },
    key: { KeychainStore.stringValue(service: service, account: $0) },
    recovery: RecoveryDiscovery(load: DiscoveredHueBridge.discover),
    client: { try $0.client(key: $1) },
    saveChanges: saveChanges
  )

  static func records() throws -> [String: HueConnection] {
    guard let data = settings.defaults.data(forKey: recordsKey) else { return [:] }
    return try JSONDecoder().decode([String: HueConnection].self, from: data)
  }

  static func add(address: String, id: String, key: String) async throws -> String {
    var record = HueConnection(address: address, id: id)
    try requireNew(record.id)
    let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
    let client = try record.client(key: key)
    async let name = try? client.name()
    _ = try await client.groups()
    if let name = await name, !name.isEmpty { record.name = name }
    try Task.checkCancellation()

    var saved = try records()
    guard saved[record.id] == nil else { throw alreadyConnected }
    saved[record.id] = record
    let data = try JSONEncoder().encode(saved)
    try storeKey(key, for: record.id)
    settings.defaults.set(data, forKey: recordsKey)
    return record.name
  }

  static func requireNew(_ id: String) throws {
    if try records()[id] != nil { throw alreadyConnected }
  }

  static func disconnect(_ id: String) throws {
    var saved = try records()
    guard saved.removeValue(forKey: id) != nil else { return }
    let data = try JSONEncoder().encode(saved)

    guard KeychainStore.delete(service: service, account: id)
      || KeychainStore.readString(service: service, account: id) == .notFound else {
      throw HueError.configuration("Could not remove the Hue application key from Keychain.")
    }
    settings.defaults.set(data, forKey: recordsKey)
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
      guard var current = try access.record(id), current.generation == record.generation else {
        throw HueError.disconnected
      }
      var discoveredAddress: String?
      if current.address == record.address {
        let discovered = try await access.recovery.bridges(for: record.generation)
        discoveredAddress = discovered.first {
          $0.id.lowercased() == id && $0.internalipaddress != record.address
        }?.internalipaddress
        // A concurrent request may already have found a new address.
        guard let latest = try access.record(id), latest.generation == record.generation else {
          throw HueError.disconnected
        }
        current = latest
      }
      guard let retryAddress = current.address == record.address ? discoveredAddress : current.address else {
        throw error
      }
      guard let currentKey = access.key(id) else {
        throw HueError.disconnected
      }
      var updated = current
      updated.address = retryAddress
      let result = try await operation(access.client(updated, currentKey))
      try Task.checkCancellation()
      if updated.address != current.address, var latest = try access.record(id),
         latest.generation == current.generation, latest.address == current.address {
        let previous = latest
        latest.address = updated.address
        try access.saveChanges(previous, latest)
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

  static func updateName(_ name: String, for id: String, generation: UUID) throws {
    guard !name.isEmpty, let record = try records()[id], record.generation == generation else { return }
    var updated = record
    updated.name = name
    try saveChanges(from: record, to: updated)
  }

  private static let alreadyConnected = HueError.configuration(
    "This Hue bridge is already connected. Use Manage Hue Bridges to disconnect it first."
  )

  private static func saveChanges(from original: HueConnection, to updated: HueConnection) throws {
    guard original != updated else { return }
    var saved = try records()
    guard saved[original.id] == original else { return }
    saved[updated.id] = updated
    settings.defaults.set(try JSONEncoder().encode(saved), forKey: recordsKey)
  }

  private static func storeKey(_ key: String, for id: String) throws {
    guard KeychainStore.setString(key, service: service, account: id) else {
      throw HueError.configuration("Could not save the Hue application key in Keychain.")
    }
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
