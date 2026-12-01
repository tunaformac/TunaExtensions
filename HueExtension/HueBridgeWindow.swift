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
      controller.bringToFront()
    }
  }

  private override init() {
    model = HueBridgeManagerModel()
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 680, height: 380),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false
    )
    super.init()
    window.title = "Hue Bridges"
    // Let the sidebar material run up under the title bar, as in system settings windows.
    window.titlebarAppearsTransparent = true
    window.isReleasedWhenClosed = false
    window.contentMinSize = NSSize(width: 600, height: 320)
    // Join whichever Space the user is on when the command runs again.
    window.collectionBehavior = [.moveToActiveSpace]
    window.contentViewController = NSHostingController(rootView: HueBridgeManagerView(model: model))
    window.setContentSize(NSSize(width: 680, height: 380))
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
      if !busy { status = nil }
    }
  }
  private(set) var status: Status?
  private(set) var busy = false
  var confirmingRemoval = false

  @ObservationIgnored var onChange: @MainActor () -> Void = {}
  @ObservationIgnored var onAdd: @MainActor () async throws -> Void = {}
  @ObservationIgnored private var tested: HueConnections.TestedAddress?
  @ObservationIgnored private var work: Task<Void, Never>?

  var selected: ExtensionConnectionRecord? { rows.first { $0.id == selection } }

  var hasEdits: Bool {
    guard let row = selected else { return false }
    return name.trimmingCharacters(in: .whitespacesAndNewlines) != row.trimmedDisplayName
      || address.trimmingCharacters(in: .whitespacesAndNewlines) != row.trimmedBaseURLString
  }

  func reload(selecting id: ExtensionConnectionRecord.ID? = nil) {
    let previousIndex = rows.firstIndex { $0.id == selection } ?? 0
    rows = HueConnections.managementRows()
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

  func testConnection() {
    guard let row = selected else { return }
    let input = address
    tested = nil
    run(Status(kind: .progress, text: "Testing the entered address…")) { [self] in
      tested = try await HueConnections.testAddress(input, for: row)
      return Status(kind: .success, text: "Connection verified at this address.")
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

  func cancel() { work?.cancel() }

  private func load() {
    name = selected?.trimmedDisplayName ?? ""
    address = selected?.trimmedBaseURLString ?? ""
    tested = nil
    status = nil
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
          VStack(alignment: .leading, spacing: 2) {
            Text(row.trimmedDisplayName).lineLimit(1)
            Text(Self.host(of: row))
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          .padding(.vertical, 3)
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
          ContentUnavailableView(
            "No Hue Bridges", systemImage: "lightbulb.slash",
            description: Text("Click Add Bridge… to connect one.")
          )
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
          LabeledContent("Name") {
            TextField("Name", text: $model.name)
              .labelsHidden()
              .textFieldStyle(.roundedBorder)
              .multilineTextAlignment(.leading)
          }
          LabeledContent("Address") {
            HStack {
              TextField("Address", text: $model.address)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.leading)
              Button("Test Connection", action: model.testConnection)
            }
          }
          LabeledContent("Bridge ID") {
            Text(row.fieldValue(for: HueConnections.bridgeIDField))
              .textSelection(.enabled)
              .foregroundStyle(.secondary)
          }
        } footer: {
          if let status = model.status { StatusLine(status: status) }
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

  /// Shared height so the sidebar and detail bottom bars line up.
  private static let barHeight: CGFloat = 52

  private static func host(of row: ExtensionConnectionRecord) -> String {
    let url = row.trimmedBaseURLString
    return URLComponents(string: url)?.host ?? url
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
