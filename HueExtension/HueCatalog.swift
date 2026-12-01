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
    let manager = HueBridgeManager()
    do {
      try await manager.run()
    } catch {
      if manager.changed { await refreshAfterBridgeChange() }
      throw error
    }
    if manager.changed { await refreshAfterBridgeChange() }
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

/// One window that lists saved bridges and edits the selected one in place.
///
/// Workaround: TunaKit cannot open Hue Control's Connections page directly, add a
/// Test Connection button to its native editor, or validate a connection on save.
@MainActor
private final class HueBridgeManager: NSObject, NSTableViewDataSource, NSTableViewDelegate,
  NSTextFieldDelegate, NSWindowDelegate
{
  private let alert = makeHueAlert()
  private let table = NSTableView()
  private let name = NSTextField()
  private let address = NSTextField()
  private let bridgeID = NSTextField(labelWithString: "")
  private let testButton = NSButton(title: "Test Connection", target: nil, action: nil)
  private let status = NSTextField(wrappingLabelWithString: "")
  private lazy var saveButton = alert.addButton(withTitle: "Save")
  private lazy var doneButton = alert.addButton(withTitle: "Done")
  private lazy var removeButton = alert.addButton(withTitle: "Remove…")
  private var rows: [ExtensionConnectionRecord] = []
  private var tested: HueConnections.TestedAddress?
  private var work: Task<Void, Never>?
  private var closing: CheckedContinuation<Void, Never>?
  private var closed = false
  private(set) var changed = false

  func run() async throws {
    try Task.checkCancellation()
    build()
    reload(selecting: nil)
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard !closed, !Task.isCancelled else { return continuation.resume() }
        closing = continuation
        NSApp.activate()
        alert.window.makeKeyAndOrderFront(nil)
      }
    } onCancel: {
      Task { @MainActor in self.close() }
    }
    try Task.checkCancellation()
  }

  private func build() {
    alert.messageText = "Manage Hue Bridges"
    alert.informativeText = "Select a bridge to rename it, change its address, or remove it."
    saveButton.target = self
    saveButton.action = #selector(savePressed)
    doneButton.target = self
    doneButton.action = #selector(donePressed)
    doneButton.keyEquivalent = "\u{1b}"
    removeButton.target = self
    removeButton.action = #selector(removePressed)
    testButton.target = self
    testButton.action = #selector(testConnection)

    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.borderType = .lineBorder
    scroll.documentView = table
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("bridge"))
    column.width = 405
    table.addTableColumn(column)
    table.headerView = nil
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    table.style = .plain
    table.usesAlternatingRowBackgroundColors = true
    table.setAccessibilityLabel("Saved Hue bridges")
    table.dataSource = self
    table.delegate = self

    name.setAccessibilityLabel("Bridge name")
    address.setAccessibilityLabel("Bridge address")
    address.delegate = self
    bridgeID.textColor = .secondaryLabelColor
    bridgeID.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    status.setAccessibilityLabel("Bridge status")
    let addressRow = NSStackView(views: [address, testButton])
    addressRow.orientation = .horizontal
    addressRow.alignment = .centerY
    let form = NSStackView(views: [
      scroll,
      NSTextField(labelWithString: "Name"), name,
      NSTextField(labelWithString: "Bridge Address"), addressRow, bridgeID, status,
    ])
    form.orientation = .vertical
    form.alignment = .leading
    form.setCustomSpacing(14, after: scroll)
    NSLayoutConstraint.activate([
      scroll.widthAnchor.constraint(equalToConstant: 420),
      scroll.heightAnchor.constraint(equalToConstant: 124),
      name.widthAnchor.constraint(equalTo: scroll.widthAnchor),
      addressRow.widthAnchor.constraint(equalTo: scroll.widthAnchor),
      status.widthAnchor.constraint(equalTo: scroll.widthAnchor),
      status.heightAnchor.constraint(equalToConstant: 36),
    ])
    form.setFrameSize(form.fittingSize)
    alert.accessoryView = form
    alert.layout()
    alert.window.delegate = self
    alert.window.initialFirstResponder = table
  }

  private var selected: ExtensionConnectionRecord? {
    rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil
  }

  private func reload(selecting id: ExtensionConnectionRecord.ID?, fallback: Int = 0) {
    rows = HueConnections.managementRows()
    table.reloadData()
    let index = id.flatMap { id in rows.firstIndex { $0.id == id } } ?? min(fallback, rows.count - 1)
    if rows.indices.contains(index) {
      table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
      table.scrollRowToVisible(index)
    } else {
      table.deselectAll(nil)
    }
    loadSelection()
  }

  private func loadSelection() {
    tested = nil
    status.stringValue = rows.isEmpty ? "No Hue bridges are connected." : ""
    name.stringValue = selected?.trimmedDisplayName ?? ""
    address.stringValue = selected?.trimmedBaseURLString ?? ""
    bridgeID.stringValue = selected.map { "Bridge ID: \($0.fieldValue(for: HueConnections.bridgeIDField))" } ?? ""
    setBusy(false)
  }

  private func setBusy(_ busy: Bool) {
    let editable = !busy && selected != nil
    for control in [name, address, testButton, saveButton, removeButton] as [NSControl] {
      control.isEnabled = editable
    }
  }

  /// Runs one bridge operation while the window stays open and the list is locked.
  private func perform(_ message: String, _ operation: @escaping @MainActor () async throws -> String?) {
    guard work == nil else { return }
    setBusy(true)
    status.stringValue = message
    work = Task { [weak self] in
      guard let self else { return }
      let result: String?
      do {
        result = try await operation()
      } catch is CancellationError {
        result = ""
      } catch {
        result = error.localizedDescription
      }
      work = nil
      setBusy(false)
      if let result { status.stringValue = result }
    }
  }

  @objc private func savePressed() {
    guard let row = selected else { return }
    let newName = name.stringValue, input = address.stringValue, tested = tested
    perform("Saving…") { [weak self] in
      guard try await HueConnections.update(row, name: newName, address: input, tested: tested) else {
        return "No changes to save."
      }
      self?.changed = true
      self?.reload(selecting: row.id)
      return "Saved."
    }
  }

  @objc private func testConnection() {
    guard let row = selected else { return }
    let input = address.stringValue
    tested = nil
    perform("Testing the entered address…") { [weak self] in
      self?.tested = try await HueConnections.testAddress(input, for: row)
      return "Connection verified at this address."
    }
  }

  @objc private func removePressed() {
    guard let row = selected else { return }
    let index = table.selectedRow
    perform("") { [weak self] in
      guard let self else { return nil }
      let confirm = makeHueAlert()
      confirm.alertStyle = .warning
      confirm.messageText = "Remove “\(row.trimmedDisplayName)”?"
      confirm.informativeText = "This removes the connection and application key from Tuna."
      confirm.addButton(withTitle: "Cancel")
      confirm.addButton(withTitle: "Remove").hasDestructiveAction = true
      guard await confirm.beginSheetModal(for: alert.window) == .alertSecondButtonReturn else { return "" }
      try Task.checkCancellation()
      try HueConnections.remove(row)
      changed = true
      reload(selecting: nil, fallback: index)
      return rows.isEmpty ? nil : "Removed “\(row.trimmedDisplayName)”."
    }
  }

  @objc private func donePressed() { close() }

  func windowWillClose(_ notification: Notification) { close() }

  private func close() {
    guard !closed else { return }
    closed = true
    work?.cancel()
    if let sheet = alert.window.attachedSheet { alert.window.endSheet(sheet, returnCode: .cancel) }
    alert.window.delegate = nil
    alert.window.orderOut(nil)
    closing?.resume()
    closing = nil
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    let label = NSTextField(labelWithString: "\(rows[row].trimmedDisplayName) · \(rows[row].trimmedBaseURLString)")
    label.lineBreakMode = .byTruncatingMiddle
    return label
  }

  func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { work == nil }

  func tableViewSelectionDidChange(_ notification: Notification) { loadSelection() }

  func controlTextDidChange(_ notification: Notification) {
    guard (notification.object as? NSTextField) === address else { return }
    tested = nil
    status.stringValue = ""
  }
}
