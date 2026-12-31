import AppKit
import TunaKit

/// "Mole": the only entry. It opens the window, which does all the work.
@MainActor
public final class MoleCatalog: NSObject, Catalog, RetainedCatalogStateReleasing {
  public let identifier: String
  public let name: String
  public let objects: [CatalogItem]

  public init(definition: CatalogDefinition) {
    identifier = definition.identifier
    name = definition.name
    objects = Self.makeObjects { MoleWindow.show() }
    super.init()
  }

  static func makeObjects(present: @escaping @MainActor @Sendable () -> Void) -> [CatalogItem] {
    [
      CommandItem(
        id: "mole.open", title: "Mole", symbol: "bubbles.and.sparkles",
        detail: "Clean, check and tidy your Mac", tintColor: .systemBrown,
        headlessEligibility: .requiresInterface, executionPolicy: .dismiss
      ) {
        present()
        return .success
      }
    ]
  }

  public func scan() async { reportScanFinished() }

  /// Tuna keeps a disabled catalog alive and calls only this. Nothing may go on running after it.
  public func releaseRetainedState() { MoleWindow.shutDown() }
}
