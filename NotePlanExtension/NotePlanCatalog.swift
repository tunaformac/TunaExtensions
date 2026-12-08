import AppKit
import Foundation
import TunaKit

/// Project notes and folders, as NotePlan lists them.
public final class NotePlanCatalog: NotePlanSourceCatalog {
  override nonisolated func load() -> Result<[CatalogItem], NotePlanProviderError> {
    NotePlanProvider.loadSnapshot().map(Self.items(from:))
  }

  override var notRunningTitle: String { "Open NotePlan to load your notes" }
  override var emptyTitle: String { "No notes from NotePlan" }
  override var emptyMessage: String {
    "NotePlan lists its notes once it has finished loading and has an active subscription or trial."
  }

  nonisolated static func items(from snapshot: NotePlanSnapshot) -> [CatalogItem] {
    let notes: [CatalogItem] = snapshot.notes.map(NotePlanNoteItem.init(record:))
    let folders: [CatalogItem] = snapshot.folders.map(NotePlanFolderItem.init(record:))
    return notes + folders
  }
}

/// Calendar notes that always exist: today, tomorrow, this month, and so on.
public final class NotePlanDestinationsCatalog: NSObject, Catalog {
  public let identifier: String
  public let name: String

  private let items: [CatalogItem] = NotePlanCalendarPeriod.allCases.map(
    NotePlanCalendarItem.init(period:))

  public var objects: [CatalogItem] { items }

  public required init(definition: CatalogDefinition) {
    self.identifier = definition.identifier
    self.name = definition.name
    super.init()
  }

  public func scan() async {}
}
