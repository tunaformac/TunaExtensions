import AppKit
import OSLog
import TunaKit

@MainActor
public final class HueCatalog: Catalog, CatalogDiagnosticsReporting {
  public let identifier: String
  public let name: String
  public private(set) var objects: [CatalogItem] = []

  private let logger = Logger(subsystem: "com.brnbw.tuna.plugins.hue", category: "catalog")
  private var scanID = UUID()
  private var status = "Waiting for first scan"
  private var bridgesWithoutReachability = 0
  private var connecting = false
  private var connectionProblems: [String] = []

  public required init(definition: CatalogDefinition) {
    identifier = definition.identifier
    name = definition.name
  }

  public func scan() async {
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
      connectionProblems.append("Run Verify Hue Bridge to finish adding saved application keys.")
      items.append(verificationCommand())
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
    items.append(bridgeCommand(first: current.count == 0))
    if current.count > 0 { items.append(manageCommand()) }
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

  func bridgeCommand(first: Bool = false) -> CatalogItem {
    let title = first ? "Connect First Hue Bridge" : "Add Hue Bridge"
    let command = connectionCommand(id: "connect-bridge", title: title, symbol: "link") { catalog in
      if let name = try await HuePairing.connect() {
        await catalog.refreshAfterBridgeChange()
        try await HuePairing.showConnectionConfirmation(for: name)
      }
    }
    return first ? command : AddHueBridgeItem(command: command)
  }

  func verificationCommand() -> CommandItem {
    connectionCommand(id: "verify-bridge", title: "Verify Hue Bridge", symbol: "checkmark.shield") { catalog in
      if try await Self.verifyBridge() { await catalog.refreshAfterBridgeChange() }
    }
  }

  func manageCommand() -> CommandItem {
    connectionCommand(id: "manage-bridges", title: "Manage Hue Bridges", symbol: "gearshape") { catalog in
      try await catalog.manageBridges()
    }
  }

  private func connectionCommand(
    id: String, title: String, symbol: String, run: @escaping @MainActor (HueCatalog) async throws -> Void
  ) -> CommandItem {
    CommandItem(
      id: id, title: title, symbol: symbol,
      detail: "Philips Hue", tintColor: .systemOrange,
      headlessEligibility: .requiresInterface, executionPolicy: .dismiss
    ) { [weak self] in
      .background(CommandBackgroundTask(title: title) { [weak self] in
        guard let self else { return .failure(message: "Hue Groups is no longer available.") }
        return await self.runConnectionCommand(run)
      })
    }
  }

  private func runConnectionCommand(
    _ run: @MainActor (HueCatalog) async throws -> Void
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
    await Task { await scan() }.value
  }

  private func manageBridges() async throws {
    while let row = try await Self.chooseBridge(
      from: HueConnections.managementRows(), title: "Manage Hue Bridges",
      accessibilityLabel: "Saved Hue bridges", skipSingle: false
    ) {
      if try await HueBridgeEditor(row: row).edit() {
        await refreshAfterBridgeChange()
      }
    }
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
    from rows: [ExtensionConnectionRecord], title: String, accessibilityLabel: String, skipSingle: Bool = true
  ) async throws -> ExtensionConnectionRecord? {
    guard !rows.isEmpty else { return nil }
    if skipSingle && rows.count == 1 { return rows.first }
    let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26))
    picker.setAccessibilityLabel(accessibilityLabel)
    for (index, row) in rows.enumerated() {
      picker.addItem(withTitle: "\(index + 1). \(row.trimmedDisplayName) · \(row.trimmedBaseURLString)")
    }
    let alert = makeHueAlert()
    alert.messageText = title
    alert.accessoryView = picker
    alert.addButton(withTitle: skipSingle ? "Continue" : "Edit")
    alert.addButton(withTitle: skipSingle ? "Cancel" : "Done").keyEquivalent = "\u{1b}"
    guard try await presentHueAlert(alert) == .alertFirstButtonReturn,
          rows.indices.contains(picker.indexOfSelectedItem) else { return nil }
    return rows[picker.indexOfSelectedItem]
  }
}

@MainActor
private final class HueBridgeEditor: NSObject, NSTextFieldDelegate {
  private let row: ExtensionConnectionRecord
  private let name: NSTextField
  private let address: NSTextField
  private let testButton = NSButton(title: "Test Connection", target: nil, action: nil)
  private let status = NSTextField(wrappingLabelWithString: "")
  private weak var saveButton: NSButton?
  private var tested: HueConnections.TestedAddress?
  private var testTask: Task<Void, Never>?

  init(row: ExtensionConnectionRecord) {
    self.row = row
    name = NSTextField(string: row.trimmedDisplayName)
    address = NSTextField(string: row.trimmedBaseURLString)
    super.init()
    address.delegate = self
    testButton.target = self
    testButton.action = #selector(testConnection)
  }

  func edit() async throws -> Bool {
    let alert = makeHueAlert()
    alert.messageText = "Edit Hue Bridge"
    alert.informativeText = "Bridge ID: \(row.fieldValue(for: HueConnections.bridgeIDField))"
    alert.accessoryView = form()
    saveButton = alert.addButton(withTitle: "Save")
    alert.addButton(withTitle: "Back").keyEquivalent = "\u{1b}"
    alert.addButton(withTitle: "Remove…")
    alert.layout()
    alert.window.initialFirstResponder = address
    defer { testTask?.cancel() }

    while true {
      let response = try await presentHueAlert(alert)
      testTask?.cancel()
      switch response {
      case .alertFirstButtonReturn:
        do {
          return try await HueConnections.update(row, name: name.stringValue, address: address.stringValue, tested: tested)
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          status.stringValue = error.localizedDescription
        }
      case .alertThirdButtonReturn:
        guard try await confirmRemoval() else { continue }
        try HueConnections.remove(row)
        return true
      default:
        return false
      }
    }
  }

  private func form() -> NSView {
    name.setAccessibilityLabel("Bridge name")
    address.setAccessibilityLabel("Bridge address")
    status.setAccessibilityLabel("Connection test status")
    let addressRow = NSStackView(views: [address, testButton])
    addressRow.orientation = .horizontal
    addressRow.alignment = .centerY
    let form = NSStackView(views: [
      NSTextField(labelWithString: "Name"), name,
      NSTextField(labelWithString: "Bridge Address"), addressRow, status,
    ])
    form.orientation = .vertical
    form.alignment = .leading
    NSLayoutConstraint.activate([
      name.widthAnchor.constraint(equalToConstant: 420),
      addressRow.widthAnchor.constraint(equalTo: name.widthAnchor),
      status.widthAnchor.constraint(equalTo: name.widthAnchor),
      status.heightAnchor.constraint(equalToConstant: 52),
    ])
    form.setFrameSize(form.fittingSize)
    return form
  }

  func controlTextDidChange(_ notification: Notification) {
    tested = nil
    status.stringValue = ""
  }

  @objc private func testConnection() {
    let input = address.stringValue
    address.isEnabled = false
    testButton.isEnabled = false
    saveButton?.isEnabled = false
    status.stringValue = "Testing the entered address…"
    tested = nil
    testTask = Task { [weak self] in
      guard let self else { return }
      defer {
        address.isEnabled = true
        testButton.isEnabled = true
        saveButton?.isEnabled = true
      }
      do {
        tested = try await HueConnections.testAddress(input, for: row)
        status.stringValue = "Connection verified at this address."
      } catch is CancellationError {
        status.stringValue = ""
      } catch {
        status.stringValue = error.localizedDescription
      }
    }
  }

  private func confirmRemoval() async throws -> Bool {
    let alert = makeHueAlert()
    alert.alertStyle = .warning
    alert.messageText = "Remove this Hue bridge?"
    alert.informativeText = "This removes the connection and application key from Tuna."
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Remove")
    return try await presentHueAlert(alert) == .alertSecondButtonReturn
  }
}
