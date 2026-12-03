import AppKit
import SwiftUI
import TunaKit

/// A standalone window that lists saved bridges and edits the selected one.
///
/// Workaround: TunaKit cannot open Hue Control's Connections page directly, add a
/// Test Connection button to its native editor, or validate a connection on save.
/// Both this window and Tuna Settings use the same TunaKit connection store.
@MainActor
final class HueBridgeWindow: NSObject, NSWindowDelegate {
  private static var open: HueBridgeWindow?
  private static let defaultSize = NSSize(width: 600, height: 380)

  private let window: NSWindow
  private let model: HueBridgeManagerModel

  /// Opens the bridge manager, or brings the open one to the front.
  static func show(
    onChange: @escaping @MainActor () -> Void, onAdd: @escaping @MainActor () async throws -> Void
  ) {
    let controller = open ?? HueBridgeWindow()
    open = controller
    controller.model.onChange = onChange
    controller.model.onAdd = onAdd
    if !controller.model.busy && !controller.model.hasEdits { controller.model.reload() }
    controller.bringToFront()
    // Tuna dismisses its panel after the command returns, which can reactivate the
    // previous app. Order the window front again once that dismissal has run.
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(200))
      guard open === controller else { return }
      controller.bringToFront()
    }
  }

  private override init() {
    model = HueBridgeManagerModel()
    window = NSWindow(
      contentRect: NSRect(origin: .zero, size: Self.defaultSize),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false
    )
    super.init()
    window.title = "Hue Bridges"
    // Let the sidebar material run up under the title bar, as in system settings windows.
    window.titlebarAppearsTransparent = true
    window.isReleasedWhenClosed = false
    window.contentMinSize = NSSize(width: 540, height: 340)
    // Join whichever Space the user is on when the command runs again.
    window.collectionBehavior = [.moveToActiveSpace]
    window.contentViewController = NSHostingController(rootView: HueBridgeManagerView(model: model))
    window.setContentSize(Self.defaultSize)
    window.delegate = self
    window.center()
  }

  /// Tuna is a menu bar app, so activate it before ordering the window front.
  private func bringToFront() {
    NSApp.activate()
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
  }

  func windowWillClose(_ notification: Notification) {
    model.cancel()
    Self.open = nil
  }
}

@MainActor @Observable
final class HueBridgeManagerModel {
  struct Status: Equatable {
    enum Kind { case progress, success, failure, info }
    let kind: Kind
    let text: String
  }

  private(set) var rows: [ExtensionConnectionRecord] = []
  var selection: ExtensionConnectionRecord.ID? {
    didSet { if selection != oldValue { load() } }
  }
  var name = ""
  var address = "" {
    didSet {
      guard address != oldValue else { return }
      tested = nil
      cancelAddressTest()
      if !busy { status = nil }
    }
  }
  private(set) var status: Status?
  /// Results of checking each saved connection, separate from the action `status`.
  private(set) var healthByRow: [ExtensionConnectionRecord.ID: Status] = [:]
  /// Result of testing the edited, unsaved address; it never touches `healthByRow`.
  private(set) var addressCheck: Status?
  private(set) var busy = false
  var confirmingRemoval = false

  @ObservationIgnored var onChange: @MainActor () -> Void = {}
  @ObservationIgnored var onAdd: @MainActor () async throws -> Void = {}
  @ObservationIgnored private var tested: HueConnections.TestedAddress?
  @ObservationIgnored private var work: Task<Void, Never>?
  @ObservationIgnored private var healthChecks: [ExtensionConnectionRecord.ID: Task<Void, Never>] = [:]
  @ObservationIgnored private var addressTest: Task<Void, Never>?

  var selected: ExtensionConnectionRecord? { rows.first { $0.id == selection } }
  var health: Status? { selection.flatMap { healthByRow[$0] } }

  /// The selected bridge's connection result: an edited-address test, else the saved check.
  var connectionStatus: Status {
    addressCheck ?? health ?? Status(kind: .progress, text: "Checking…")
  }

  var isTestingConnection: Bool { connectionStatus.kind == .progress }

  var hasEdits: Bool {
    guard let row = selected else { return false }
    return name.trimmingCharacters(in: .whitespacesAndNewlines) != row.trimmedDisplayName
      || !HueConnections.hasSameAddress(address, as: row)
  }

  func reload(selecting id: ExtensionConnectionRecord.ID? = nil) {
    let previousIndex = rows.firstIndex { $0.id == selection } ?? 0
    rows = HueConnections.managementRows()
    checkHealth()
    let target = id ?? selection
    if let target, rows.contains(where: { $0.id == target }) {
      if selection == target { load() } else { selection = target }
    } else {
      selection = rows.isEmpty ? nil : rows[min(previousIndex, rows.count - 1)].id
    }
  }

  func revert() { load() }

  /// Runs the same pairing flow as Add Hue Bridge, then selects the new bridge.
  func add() {
    let known = Set(rows.map(\.id))
    run(Status(kind: .progress, text: "Adding a Hue bridge…")) { [self] in
      try await onAdd()
      let added = HueConnections.managementRows().first { !known.contains($0.id) }
      reload(selecting: added?.id)
      return added.map { Status(kind: .success, text: "Added “\($0.trimmedDisplayName)”.") }
    }
  }

  func save() {
    guard let row = selected else { return }
    let newName = name, input = address, tested = tested
    run(Status(kind: .progress, text: "Saving…")) { [self] in
      guard try await HueConnections.update(row, name: newName, address: input, tested: tested) else {
        return Status(kind: .info, text: "No changes to save.")
      }
      onChange()
      reload(selecting: row.id)
      return Status(kind: .success, text: "Saved.")
    }
  }

  /// Re-checks the saved connection, or tests the edited address without saving it.
  func testConnection() {
    guard let row = selected else { return }
    guard !HueConnections.hasSameAddress(address, as: row) else { return checkSaved(row) }
    let input = address
    cancelAddressTest()
    tested = nil
    addressCheck = Status(kind: .progress, text: "Testing…")
    addressTest = Task { [weak self] in
      let verified: HueConnections.TestedAddress?
      let result: Status
      do {
        verified = try await HueConnections.testAddress(input, for: row)
        let host = (try? HueConnections.address(from: input)) ?? input
        result = Status(kind: .success, text: "Reachable at \(host) · not saved yet")
      } catch {
        verified = nil
        result = Status(kind: .failure, text: Self.unreachableText(for: error))
      }
      guard !Task.isCancelled, let self, selection == row.id, address == input else { return }
      tested = verified
      addressCheck = result
      addressTest = nil
    }
  }

  func remove() {
    guard let row = selected else { return }
    run(Status(kind: .progress, text: "Removing…")) { [self] in
      try HueConnections.remove(row)
      onChange()
      reload()
      return Status(kind: .info, text: "Removed “\(row.trimmedDisplayName)”.")
    }
  }

  func cancel() {
    work?.cancel()
    cancelHealthChecks()
    cancelAddressTest()
  }

  private func load() {
    name = selected?.trimmedDisplayName ?? ""
    address = selected.map(HueConnections.host(of:)) ?? ""
    tested = nil
    cancelAddressTest()
    status = nil
  }

  /// Checks every saved connection concurrently without locking the window; edits do not affect it.
  private func checkHealth() {
    cancelHealthChecks()
    healthByRow = [:]
    rows.forEach(checkSaved)
  }

  /// Checks one saved connection, replacing any check of that row still running.
  private func checkSaved(_ row: ExtensionConnectionRecord) {
    healthChecks[row.id]?.cancel()
    healthByRow[row.id] = Status(kind: .progress, text: "Checking…")
    healthChecks[row.id] = Task { [weak self] in
      let result: Status
      do {
        let snapshot = try await HueConnections.checkSaved(row)
        result = Status(kind: .success, text: Self.reachableText(for: snapshot.groups))
      } catch {
        result = Status(kind: .failure, text: Self.unreachableText(for: error))
      }
      // A cancelled URLSession request throws URLError.cancelled, not CancellationError.
      guard !Task.isCancelled, let self, rows.contains(row) else { return }
      healthByRow[row.id] = result
      healthChecks[row.id] = nil
    }
  }

  private func cancelHealthChecks() {
    healthChecks.values.forEach { $0.cancel() }
    healthChecks = [:]
  }

  private func cancelAddressTest() {
    addressTest?.cancel()
    addressTest = nil
    addressCheck = nil
  }

  nonisolated static func reachableText(for groups: [HueGroup]) -> String {
    let rooms = groups.filter { $0.kind == .room }.count
    let zones = groups.count - rooms
    let summary = switch (rooms, zones) {
    case (0, 0): "no rooms or zones"
    case (_, 0): rooms == 1 ? "1 room" : "\(rooms) rooms"
    case (0, _): zones == 1 ? "1 zone" : "\(zones) zones"
    default: "\(groups.count) rooms and zones"
    }
    return "Reachable · \(summary)"
  }

  private nonisolated static func unreachableText(for error: Error) -> String {
    switch (error as? URLError)?.code {
    case .timedOut?, .cannotFindHost?, .cannotConnectToHost?, .dnsLookupFailed?,
         .networkConnectionLost?, .notConnectedToInternet?:
      return "Not responding at this address."
    default:
      return error.localizedDescription
    }
  }

  /// Runs one bridge operation while the list and fields are locked.
  private func run(_ progress: Status, _ operation: @escaping @MainActor () async throws -> Status?) {
    guard work == nil else { return }
    busy = true
    status = progress
    work = Task { [weak self] in
      let result: Status?
      do {
        result = try await operation()
      } catch is CancellationError {
        result = nil
      } catch {
        result = Status(kind: .failure, text: error.localizedDescription)
      }
      guard let self else { return }
      work = nil
      busy = false
      status = result
    }
  }
}

struct HueBridgeManagerView: View {
  @Bindable var model: HueBridgeManagerModel

  var body: some View {
    HStack(spacing: 0) {
      VStack(spacing: 0) {
        List(model.rows, selection: $model.selection) { row in
          HStack(spacing: 8) {
            HealthDot(kind: model.healthByRow[row.id]?.kind)
            VStack(alignment: .leading, spacing: 2) {
              Text(row.trimmedDisplayName).lineLimit(1)
              Text(HueConnections.host(of: row))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
          }
          .padding(.vertical, 3)
          .accessibilityElement(children: .combine)
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .accessibilityLabel("Saved Hue bridges")

        Divider()
        HStack {
          Button(action: model.add) {
            Label("Add Bridge…", systemImage: "plus")
          }
          .help("Find and pair a new Hue bridge")
          Spacer()
        }
        .padding(.horizontal, 10)
        .frame(height: Self.barHeight)
      }
      .disabled(model.busy)
      .frame(width: 220)
      .background(SidebarMaterial().ignoresSafeArea())

      Divider().ignoresSafeArea()

      Group {
        if let row = model.selected {
          detail(for: row)
        } else {
          VStack {
            ContentUnavailableView(
              "No Hue Bridges", systemImage: "lightbulb.slash",
              description: Text("Click Add Bridge… to connect one.")
            )
            if let status = model.status { StatusLine(status: status).padding() }
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .confirmationDialog(
      "Remove “\(model.selected?.trimmedDisplayName ?? "")”?",
      isPresented: $model.confirmingRemoval
    ) {
      Button("Remove", role: .destructive, action: model.remove)
    } message: {
      Text("This removes the connection and application key from Tuna.")
    }
  }

  private func detail(for row: ExtensionConnectionRecord) -> some View {
    VStack(spacing: 0) {
      Form {
        Section {
          field("Name", text: $model.name)
          field("Address", text: $model.address)
          LabeledContent("Bridge ID") {
            Text(row.fieldValue(for: HueConnections.bridgeIDField))
              .font(.body.monospaced())
              .textSelection(.enabled)
              .foregroundStyle(.secondary)
          }
        } footer: {
          if let status = model.status { StatusLine(status: status) }
        }

        Section("Status") {
          HStack {
            StatusLine(status: model.connectionStatus)
            Spacer()
            Button("Test Connection", action: model.testConnection)
              .disabled(model.isTestingConnection)
          }
        }
      }
      .formStyle(.grouped)
      .disabled(model.busy)

      Divider()
      HStack {
        Button("Remove…") { model.confirmingRemoval = true }
        Spacer()
        Button("Revert", action: model.revert).disabled(!model.hasEdits)
        Button("Save", action: model.save)
          .keyboardShortcut(.defaultAction)
          .disabled(!model.hasEdits)
      }
      .disabled(model.busy)
      .padding(.horizontal, 12)
      .frame(height: Self.barHeight)
    }
  }

  /// An editable row whose label has a fixed width, so the fields line up.
  private func field(_ label: String, text: Binding<String>) -> some View {
    LabeledContent {
      TextField(label, text: text)
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity)
    } label: {
      Text(label).frame(width: Self.labelWidth, alignment: .leading)
    }
  }

  private static let labelWidth: CGFloat = 72

  /// Shared height so the sidebar and detail bottom bars line up.
  private static let barHeight: CGFloat = 52
}

/// A saved connection's check result; the label keeps it accessible without colour.
private struct HealthDot: View {
  let kind: HueBridgeManagerModel.Status.Kind?

  var body: some View {
    let (color, label): (Color, String) = switch kind {
    case .success: (.green, "Reachable")
    case .failure: (.orange, "Not responding")
    default: (.secondary, "Not checked")
    }
    Image(systemName: "circle.fill")
      .font(.caption)
      .foregroundStyle(color)
      .accessibilityLabel(label)
  }
}

private struct StatusLine: View {
  let status: HueBridgeManagerModel.Status

  var body: some View {
    HStack(spacing: 6) {
      switch status.kind {
      case .progress: ProgressView().controlSize(.small)
      case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
      case .failure: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
      case .info: Image(systemName: "info.circle").foregroundStyle(.secondary)
      }
      Text(status.text).foregroundStyle(.secondary)
    }
    .font(.callout)
    .accessibilityElement(children: .combine)
  }
}

/// The frosted sidebar material, extended under the transparent title bar.
private struct SidebarMaterial: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.material = .sidebar
    view.blendingMode = .behindWindow
    view.state = .followsWindowActiveState
    return view
  }

  func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
