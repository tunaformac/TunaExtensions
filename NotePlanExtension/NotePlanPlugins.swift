import AppKit
import Foundation
import TunaKit

/// One runnable command of an installed NotePlan plugin.
struct NotePlanPluginCommandRecord: Codable, Equatable, Sendable {
  let pluginID: String
  let pluginName: String
  let name: String
  let description: String
}

/// Reads the installed plugins through NotePlan's `listInstalledPlugins` Apple Events command.
/// Like the note list, it never touches NotePlan's storage and never launches NotePlan; the last
/// answer is cached so commands stay searchable while NotePlan is closed.
enum NotePlanPluginProvider {
  static func loadCommands() -> Result<[NotePlanPluginCommandRecord], NotePlanProviderError> {
    NotePlanProvider.load(
      cacheURL: NotePlanProvider.cacheURL(named: "plugins.json"),
      script: script(bundleIdentifier:),
      parse: parse,
      isEmpty: \.isEmpty)
  }

  static func script(bundleIdentifier: String) -> String {
    NotePlanProvider.wrapped(
      bundleIdentifier: bundleIdentifier,
      commands: "set pluginList to listInstalledPlugins",
      result: "pluginList")
  }

  /// Keeps enabled, visible plugins and their visible commands, sorted by plugin and command name.
  static func parse(_ output: String) throws -> [NotePlanPluginCommandRecord] {
    struct Plugin: Decodable {
      struct Command: Decodable {
        let name: String
        let description: String?
        let hidden: Bool?
      }
      let id: String
      let name: String
      let isEnabled: Bool?
      let hidden: Bool?
      let commands: [Command]?
    }

    let plugins: [Plugin]
    do {
      plugins = try JSONDecoder().decode([Plugin].self, from: Data(output.utf8))
    } catch {
      throw NotePlanProviderError.failed("NotePlan returned an unexpected plugin list.")
    }

    return plugins
      .filter { $0.isEnabled != false && $0.hidden != true }
      .flatMap { plugin in
        (plugin.commands ?? [])
          .filter { $0.hidden != true && !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
          .map {
            NotePlanPluginCommandRecord(
              pluginID: plugin.id,
              pluginName: plugin.name,
              name: $0.name,
              description: $0.description ?? "")
          }
      }
      .sorted {
        ($0.pluginName.localizedLowercase, $0.name.localizedLowercase)
          < ($1.pluginName.localizedLowercase, $1.name.localizedLowercase)
      }
  }
}

final class NotePlanPluginCommandItem: CatalogItem, @unchecked Sendable {
  let record: NotePlanPluginCommandRecord

  init(record: NotePlanPluginCommandRecord) {
    self.record = record
    super.init(
      id: "noteplan.plugin.\(record.pluginID).\(record.name)", title: record.name, type: .entity)
    typeID = .notePlanPluginCommand
  }

  override var searchText: String { "\(title) \(record.pluginName)" }

  override var detail: String? {
    let description = record.description.trimmingCharacters(in: .whitespacesAndNewlines)
    return description.isEmpty ? record.pluginName : "\(record.pluginName) • \(description)"
  }

  override func preview(maxDimension: CGFloat) -> CatalogItemPreview {
    CatalogItemPreview.systemSymbol("puzzlepiece.extension", tintColor: .secondaryLabelColor)
  }

  override func placeholderPreview(maxDimension: CGFloat) -> CatalogItemPreview {
    CatalogItemPreview.systemSymbol("puzzlepiece.extension", tintColor: .secondaryLabelColor)
  }
}

/// Commands of the installed NotePlan plugins. Running one runs third-party plugin code in
/// NotePlan, so the source starts outside global search (policy P3).
public final class NotePlanPluginsCatalog: NotePlanSourceCatalog {
  override nonisolated func load() -> Result<[CatalogItem], NotePlanProviderError> {
    NotePlanPluginProvider.loadCommands().map { $0.map(NotePlanPluginCommandItem.init(record:)) }
  }

  override var notRunningTitle: String { "Open NotePlan to load your plugin commands" }
  override var emptyTitle: String { "No NotePlan plugin commands" }
  override var emptyMessage: String { "Install or turn on plugins in NotePlan to run their commands here." }
}

extension TypeID {
  static let notePlanPluginCommand = TypeID("com.tuna.type.noteplan-plugin-command")
}
