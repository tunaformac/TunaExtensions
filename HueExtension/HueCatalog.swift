import AppKit
import OSLog
import TunaKit

@MainActor
public final class HueCatalog: Catalog, CatalogDiagnosticsReporting {
  fileprivate static weak var active: HueCatalog?
  public let identifier: String
  public let name: String
  public private(set) var objects: [CatalogItem] = []

  private let logger = Logger(subsystem: "com.brnbw.tuna.plugins.hue", category: "catalog")
  private var scanID = UUID()
  private var status = "Waiting for first scan"
  private var bridgesWithoutReachability = 0
  private var connectionProblems: [String] = []

  public required init(definition: CatalogDefinition) {
    identifier = definition.identifier
    name = definition.name
  }

  public func scan() async {
    Self.active = self
    HueConnections.migrateLegacyBridges()
    let currentScan = UUID()
    scanID = currentScan
    var items: [CatalogItem] = []
    let initial = HueConnections.inventory()
    let keys = initial.targets.compactMapValues { HueConnections.key(for: $0.row) }
    let groupsByBridge = await withTaskGroup(
      of: (String, Result<HueGroupSnapshot, Error>).self
    ) { tasks in
      for id in initial.targets.keys {
        tasks.addTask {
          do {
            let snapshot = try await HueConnections.use(id) { try await $0.groups() }
            return (id, .success(snapshot))
          } catch {
            return (id, .failure(error))
          }
        }
      }
      var results: [String: Result<HueGroupSnapshot, Error>] = [:]
      for await (id, result) in tasks { results[id] = result }
      return results
    }
    guard scanID == currentScan, !Task.isCancelled else { return }
    let current = HueConnections.inventory()
    let records = current.targets.mapValues(\.connection)
    var groupCount = 0
    var loaded = 0
    var missingReachability = 0
    connectionProblems = current.problems
    if !current.pending.isEmpty {
      connectionProblems.append("Open Hue Bridges and run Verify Hue Bridge to finish adding saved application keys.")
    }
    for id in records.keys.sorted() {
      guard let target = current.targets[id], initial.targets[id] == target,
            HueConnections.key(for: target.row) == keys[id],
            let result = groupsByBridge[id] else { continue }
      let record = target.connection
      switch result {
      case .success(let snapshot):
        loaded += 1
        groupCount += snapshot.groups.count
        if !snapshot.hasReachabilityData { missingReachability += 1 }
        let bridgeLabel = Self.label(for: record, among: records)
        items += snapshot.groups.map { group in
          HueGroupItem(group: group, bridge: record, bridgeLabel: bridgeLabel) { [weak self] item in
            guard let self else { return }
            let group = item.group
            let current = objects.compactMap { $0 as? HueGroupItem }.first {
              $0.bridgeID == record.id && $0.group.id == group.id && $0.group.kind == group.kind
            }
            guard let current else { return }
            if current !== item { current.updateGroup(group) }
            reportScanFinished()
          }
        }
      case .failure(let error):
        connectionProblems.append("\(record.name): \(error.localizedDescription)")
        logger.error("Hue scan for \(record.name, privacy: .private) failed: \(error.localizedDescription, privacy: .private)")
      }
    }
    status = current.count == 0 ? "No Hue bridges connected"
      : "Loaded \(groupCount) Hue groups from \(loaded) of \(current.count) bridges"
    bridgesWithoutReachability = missingReachability
    objects = items
    reportScanFinished()
  }

  public func diagnosticsSnapshot() -> CatalogDiagnosticsSnapshot {
    var snapshot = CatalogDiagnosticsSnapshot(metrics: ["Hue": .text(status)])
    if !connectionProblems.isEmpty {
      snapshot.setAvailabilityStatus(.degraded(connectionProblems.joined(separator: "\n")))
    } else if bridgesWithoutReachability > 0 {
      let bridgeLabel = bridgesWithoutReachability == 1 ? "bridge" : "bridges"
      snapshot.setAvailabilityStatus(
        .degraded("Light reachability could not be loaded for \(bridgesWithoutReachability) Hue \(bridgeLabel).")
      )
    }
    return snapshot
  }

  private static func label(for record: HueConnection, among records: [String: HueConnection]) -> String {
    let duplicate = records.values.contains {
      $0.id != record.id && $0.name.localizedCaseInsensitiveCompare(record.name) == .orderedSame
    }
    return duplicate ? "\(record.name) (\(record.id.uppercased()))" : record.name
  }
}

@MainActor
public final class HueBridgeCommandsCatalog: Catalog {
  fileprivate static weak var active: HueBridgeCommandsCatalog?
  public let identifier: String
  public let name: String
  private var connecting = false

  public required init(definition: CatalogDefinition) {
    identifier = definition.identifier
    name = definition.name
    Self.active = self
  }

  public func scan() async {
    HueConnections.migrateLegacyBridges()
    reportBridgeCommandsChanged()
  }

  private func reportBridgeCommandsChanged() {
    reportScanFinished()
    HueBridgesBrowseCatalog.active?.reportScanFinished()
  }

  public var objects: [CatalogItem] {
    // Connections can change in Tuna Settings between scans.
    let inventory = HueConnections.inventory()
    var items = [bridgeCommand(first: inventory.count == 0)]
    if !inventory.pending.isEmpty { items.append(verificationCommand()) }
    if inventory.count > 0 { items.append(manageCommand()) }
    return items
  }

  func bridgeCommand(first: Bool = false) -> CatalogItem {
    let title = first ? "Connect First Hue Bridge" : "Add Hue Bridge"
    let command = connectionCommand(id: "connect-bridge", title: title, symbol: "link") { catalog in
      if first, HueConnections.inventory().count > 0 {
        throw HueError.configuration("A bridge is already configured. Open Hue Bridges to add another.")
      }
      try await catalog.connectBridge()
    }
    return first ? command : AddHueBridgeItem(command: command)
  }

  private func connectBridge() async throws {
    if let name = try await HuePairing.connect() {
      await refreshAfterBridgeChange()
      try await HuePairing.showConnectionConfirmation(for: name)
    }
  }

  /// Runs the Add Hue Bridge flow from the Hue Bridges window.
  private func connectBridgeFromWindow() async throws {
    guard !connecting else { throw HueError.configuration("A Hue bridge dialog is already open.") }
    connecting = true
    defer { connecting = false }
    try await connectBridge()
  }

  func verificationCommand() -> CommandItem {
    connectionCommand(id: "verify-bridge", title: "Verify Hue Bridge", symbol: "checkmark.shield") { catalog in
      if try await Self.verifyBridge() { await catalog.refreshAfterBridgeChange() }
    }
  }

  /// Opens the bridge manager window and brings it to the front.
  ///
  /// Returns `.success` right away instead of a background task, so Tuna does not
  /// open its task shelf for a window that lives on its own.
  func manageCommand() -> CommandItem {
    CommandItem(
      id: "manage-bridges", title: "Manage Hue Bridges", symbol: "gearshape",
      detail: "Philips Hue", tintColor: .systemOrange,
      headlessEligibility: .requiresInterface, executionPolicy: .dismiss
    ) { [weak self] in
      HueBridgeWindow.show(
        onChange: { [weak self] in Task { await self?.refreshAfterBridgeChange() } },
        onAdd: { [weak self] in try await self?.connectBridgeFromWindow() }
      )
      return .success
    }
  }

  private func connectionCommand(
    id: String, title: String, symbol: String, run: @escaping @MainActor (HueBridgeCommandsCatalog) async throws -> Void
  ) -> CommandItem {
    CommandItem(
      id: id, title: title, symbol: symbol,
      detail: "Philips Hue", tintColor: .systemOrange,
      headlessEligibility: .requiresInterface, executionPolicy: .dismiss
    ) { [weak self] in
      .background(CommandBackgroundTask(title: title) { [weak self] in
        guard let self else { return .failure(message: "Hue Bridges is no longer available.") }
        return await self.runConnectionCommand(run)
      })
    }
  }

  private func runConnectionCommand(
    _ run: @MainActor (HueBridgeCommandsCatalog) async throws -> Void
  ) async -> CommandTaskCompletion {
    guard !connecting else { return .failure(message: "A Hue bridge dialog is already open.") }
    connecting = true
    defer { connecting = false }
    do {
      try Task.checkCancellation()
      try await run(self)
      try Task.checkCancellation()
      return .successWithoutResult()
    } catch {
      return .failure(message: Task.isCancelled ? "Hue bridge task was cancelled." : error.localizedDescription)
    }
  }

  private func refreshAfterBridgeChange() async {
    // A saved connection change still needs a scan if the user cancels the task.
    await Task {
      reportBridgeCommandsChanged()
      await HueCatalog.active?.scan()
    }.value
  }

  private static func verifyBridge() async throws -> Bool {
    let rows = HueConnections.inventory().pending
    guard let row = try await chooseBridge(
      from: rows, title: "Choose a Hue bridge to verify", accessibilityLabel: "Hue connections awaiting verification"
    ) else { return false }

    let name = try await HueConnections.verificationCandidate(row)
    let id = row.fieldValue(for: HueConnections.bridgeIDField)
    let confirm = makeHueAlert()
    confirm.messageText = name.isEmpty ? "Verify Hue bridge?" : "Verify “\(name)”?"
    confirm.informativeText = "Bridge ID: \(id)\nAddress: \(row.trimmedBaseURLString)\n\n"
      + "Continue to verify the saved application key with this bridge."
    confirm.addButton(withTitle: "Verify")
    confirm.addButton(withTitle: "Cancel")
    guard try await presentHueAlert(confirm) == .alertFirstButtonReturn else { return false }
    try await HueConnections.verify(row)
    return true
  }

  private static func chooseBridge(
    from rows: [ExtensionConnectionRecord], title: String, accessibilityLabel: String
  ) async throws -> ExtensionConnectionRecord? {
    guard rows.count > 1 else { return rows.first }
    let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26))
    picker.setAccessibilityLabel(accessibilityLabel)
    for (index, row) in rows.enumerated() {
      picker.addItem(withTitle: "\(index + 1). \(row.trimmedDisplayName) · \(row.trimmedBaseURLString)")
    }
    let alert = makeHueAlert()
    alert.messageText = title
    alert.accessoryView = picker
    alert.addButton(withTitle: "Continue")
    alert.addButton(withTitle: "Cancel")
    guard try await presentHueAlert(alert) == .alertFirstButtonReturn,
          rows.indices.contains(picker.indexOfSelectedItem) else { return nil }
    return rows[picker.indexOfSelectedItem]
  }
}

@MainActor
public final class HueBridgesBrowseCatalog: Catalog {
  fileprivate static weak var active: HueBridgesBrowseCatalog?
  public let identifier: String
  public let name: String
  private let browseItem: BrowseCatalogItem

  public var objects: [CatalogItem] {
    // This first-run entry opens interactive setup. The bridge only creates a key
    // after the user chooses a bridge and presses its physical link button.
    if let commands = HueBridgeCommandsCatalog.active, HueConnections.inventory().count == 0 {
      return [commands.bridgeCommand(first: true), browseItem]
    }
    return [browseItem]
  }

  public required init(definition: CatalogDefinition) {
    identifier = definition.identifier
    name = definition.name
    browseItem = BrowseCatalogItem(
      title: definition.name, id: definition.identifier,
      detail: "Connect, verify, or manage Philips Hue bridges",
      catalogIcon: .init(symbolName: "lightbulb", color: .orange)
    ) { HueBridgeCommandsCatalog.active?.objects ?? [] }
    Self.active = self
  }

  public func scan() async { reportScanFinished() }
}
