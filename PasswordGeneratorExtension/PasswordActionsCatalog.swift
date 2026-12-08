import AppKit
import Foundation
import TunaKit

public final class PasswordActionsCatalog: ActionCatalog {
  static let identifier = "passwordgen.actions"
  static let copyActionID = "copy-password"

  /// Marks a clipboard entry as a secret, so clipboard managers that follow nspasteboard.org skip it.
  static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

  public let identifier: String
  public let name: String

  public private(set) lazy var actions: [CatalogAction] = [Self.makeCopyAction()]

  public required init(definition: ActionCatalogDefinition) {
    identifier = definition.identifier
    name = definition.name
  }

  static func makeCopyAction() -> CatalogAction {
    let action = PredicateAwareAction(
      id: copyActionID, title: "Copy Password", headlessEligibility: .guaranteed
    ) { subject, _ in
      guard let item = subject as? PasswordItem else {
        return .failure("Select a generated password")
      }
      return copy(item.textValue) ? .success : .failure("Couldn't copy the password")
    }
    action.systemSymbolName = "doc.on.doc"
    action.supportedSubjectTypes = [.password]
    action.subjectPredicate = { $0 is PasswordItem }
    action.executionPolicy = .dismiss
    // Tuna's command history snapshots the subject's title, which is the password itself.
    action.recordsCommandHistory = false
    return action
  }

  @discardableResult
  static func copy(_ password: String, to pasteboard: NSPasteboard = .general) -> Bool {
    pasteboard.declareTypes([.string, concealedType], owner: nil)
    let wroteText = pasteboard.setString(password, forType: .string)
    let wroteMarker = pasteboard.setData(Data(), forType: concealedType)
    return wroteText && wroteMarker
  }
}
