import AppKit
import Foundation
import TunaKit

/// Asks for a rescan when NotePlan launches, and when the user leaves NotePlan (which picks up
/// notes and plugins changed there). Tuna has no periodic rescan, and it usually starts at login
/// before NotePlan, so without this the lists would stay as they were at Tuna's launch.
@MainActor
final class NotePlanAppObserver {
  /// NotePlan answers with an empty list until it has loaded its notes after launch.
  nonisolated static let launchDelay: Duration = .seconds(5)
  /// Leaving NotePlan quickly several times rescans once.
  nonisolated static let deactivationDelay: Duration = .seconds(2)

  private let bundleIdentifiers: Set<String>
  private let center: NotificationCenter
  private let launchDelay: Duration
  private let deactivationDelay: Duration
  private let bundleIdentifierOf: @Sendable (Notification) -> String?
  private let handler: @MainActor () -> Void
  nonisolated(unsafe) private var tokens: [NSObjectProtocol] = []
  private var pending: Task<Void, Never>?

  init(
    bundleIdentifiers: [String] = NotePlanProvider.bundleIdentifiers,
    center: NotificationCenter = NSWorkspace.shared.notificationCenter,
    launchDelay: Duration = NotePlanAppObserver.launchDelay,
    deactivationDelay: Duration = NotePlanAppObserver.deactivationDelay,
    bundleIdentifierOf: @escaping @Sendable (Notification) -> String? = {
      ($0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
    },
    handler: @escaping @MainActor () -> Void
  ) {
    self.bundleIdentifiers = Set(bundleIdentifiers)
    self.center = center
    self.launchDelay = launchDelay
    self.deactivationDelay = deactivationDelay
    self.bundleIdentifierOf = bundleIdentifierOf
    self.handler = handler
    observe(NSWorkspace.didLaunchApplicationNotification, after: launchDelay)
    observe(NSWorkspace.didDeactivateApplicationNotification, after: deactivationDelay)
  }

  deinit {
    for token in tokens { center.removeObserver(token) }
    pending?.cancel()
  }

  private func observe(_ name: Notification.Name, after delay: Duration) {
    let token = center.addObserver(forName: name, object: nil, queue: .main) {
      [weak self, bundleIdentifierOf] notification in
      let bundleIdentifier = bundleIdentifierOf(notification)
      MainActor.assumeIsolated { self?.received(bundleIdentifier: bundleIdentifier, delay: delay) }
    }
    tokens.append(token)
  }

  private func received(bundleIdentifier: String?, delay: Duration) {
    guard let bundleIdentifier, bundleIdentifiers.contains(bundleIdentifier) else { return }
    pending?.cancel()
    pending = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      self?.handler()
    }
  }
}

/// A source filled from NotePlan through `NotePlanProvider.load`: it shows the items, or one
/// message item that says why there are none, and rescans when NotePlan launches or is left.
@MainActor
public class NotePlanSourceCatalog: NSObject, Catalog, RescanSchedulingCatalog,
  RetainedCatalogStateReleasing
{
  public let identifier: String
  public let name: String
  public var rescanHandler: (() -> Void)?

  private var items: [CatalogItem] = []
  private var message: CatalogItem?
  private var observer: NotePlanAppObserver?

  public var objects: [CatalogItem] { message.map { [$0] } ?? items }

  public required init(definition: CatalogDefinition) {
    identifier = definition.identifier
    name = definition.name
    super.init()
    observer = NotePlanAppObserver { [weak self] in self?.rescanHandler?() }
  }

  public func releaseRetainedState() {
    items = []
    message = nil
  }

  public func scan() async {
    let result = await Task.detached(priority: .utility) { [self] in self.load() }.value
    apply(result)
    reportScanFinished()
  }

  func apply(_ result: Result<[CatalogItem], NotePlanProviderError>) {
    switch result {
    case .success(let loaded) where loaded.isEmpty:
      items = []
      message = CatalogMessageItem(
        title: emptyTitle, message: emptyMessage, symbolName: "tray", tintColor: .secondaryLabelColor)
    case .success(let loaded):
      items = loaded
      message = nil
    case .failure(let error):
      items = []
      message = CatalogMessageItem(
        title: error == .notRunning ? notRunningTitle : error.title,
        message: error.errorDescription ?? "",
        symbolName: error == .notRunning ? "arrow.up.forward.app" : "exclamationmark.triangle",
        tintColor: error == .notRunning ? .secondaryLabelColor : .systemOrange)
    }
  }

  // Overridden by each source.
  nonisolated func load() -> Result<[CatalogItem], NotePlanProviderError> { .success([]) }
  var notRunningTitle: String { "Open NotePlan to load this list" }
  var emptyTitle: String { "Nothing from NotePlan" }
  var emptyMessage: String { "" }
}
