import AppKit
import os
import TunaKit

extension TypeID {
  static let hueGroup = TypeID("com.tuna.type.hue-group")
  static let hueGroupOn = TypeID(hueGroup.rawValue + "-on")
}

final class AddHueBridgeItem: CatalogEntity, Runnable, CommandResultHistoryProviding, @unchecked Sendable {
  private let command: CommandItem

  init(command: CommandItem) {
    self.command = command
    super.init(id: command.id, title: command.title, path: nil)
    type = command.type
    typeID = command.typeID
  }

  override var detail: String? { command.detail }
  override var searchKeys: [String] { command.searchKeys + ["Connect Hue Bridge"] }
  var headlessEligibility: CommandHeadlessEligibility { command.headlessEligibility }
  var executionPolicy: CommandExecutionPolicy { command.executionPolicy }
  var resultHistoryIdentifier: String? { command.resultHistoryIdentifier }

  func run() async -> ActionResult { await command.run() }

  override func preview(maxDimension: CGFloat) -> CatalogItemPreview {
    command.preview(maxDimension: maxDimension)
  }

  override func placeholderPreview(maxDimension: CGFloat) -> CatalogItemPreview {
    command.placeholderPreview(maxDimension: maxDimension)
  }
}

final class HueGroupItem: CatalogEntity, @unchecked Sendable {
  let bridgeID: String

  private let bridgeName: String
  private let bridgeLabel: String
  private let state: OSAllocatedUnfairLock<HueGroup>
  private let didUpdateGroup: @MainActor (HueGroupItem) -> Void

  var group: HueGroup { state.withLock { $0 } }

  init(
    group: HueGroup, bridge: HueConnection, bridgeLabel: String,
    didUpdateGroup: @escaping @MainActor (HueGroupItem) -> Void
  ) {
    bridgeID = bridge.id
    bridgeName = bridge.name
    self.bridgeLabel = bridgeLabel
    self.didUpdateGroup = didUpdateGroup
    state = OSAllocatedUnfairLock(initialState: group)
    super.init(id: "\(bridge.id)/\(group.kind.rawValue)/\(group.id)", title: group.name, path: nil)
    updateActionType(for: group.isOn)
  }

  override var detail: String? {
    let group = group
    let location = "\(group.kind.label) · \(bridgeLabel)"
    return group.isOffline == true ? "Offline · \(location)" : location
  }

  @MainActor
  func updatePower(_ on: Bool) {
    var latest = group
    latest.isOn = on
    updateGroup(latest)
    didUpdateGroup(self)
  }

  @MainActor
  func updateGroup(_ group: HueGroup) {
    state.withLock { $0 = group }
    updateActionType(for: group.isOn)
  }

  private func updateActionType(for power: Bool?) {
    typeID = power == true ? .hueGroupOn : .hueGroup
  }

  @MainActor
  func checkConnection() async throws -> ActionResult {
    let selected = group
    let groups = try await HueConnections.use(bridgeID) { bridge in
      try await bridge.groups().groups
    }
    try Task.checkCancellation()
    guard let latest = groups.first(where: { $0.id == selected.id && $0.kind == selected.kind }) else {
      return .failure("“\(title)” is no longer available on this bridge.")
    }
    guard let isOffline = latest.isOffline else {
      return .failure("Couldn’t confirm whether the lights in “\(title)” are reachable.")
    }
    updateGroup(latest)
    didUpdateGroup(self)
    if isOffline {
      return .failure("All lights in “\(title)” are unreachable. Check that they have power.")
    }
    return .subjects([self])
  }

  override var searchKeys: [String] {
    super.searchKeys + ["Hue", "Hue \(group.name)", "\(bridgeName) \(group.name)"]
  }

  override func placeholderPreview(maxDimension: CGFloat) -> CatalogItemPreview {
    .systemSymbol(group.kind == .room ? "lightbulb" : "lightbulb.2", tintColor: .systemOrange)
  }

  override func preview(maxDimension: CGFloat) -> CatalogItemPreview {
    placeholderPreview(maxDimension: maxDimension)
  }
}
