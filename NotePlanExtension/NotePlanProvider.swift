import AppKit
import Foundation
import TunaKit

struct NotePlanNoteRecord: Codable, Equatable, Sendable {
  let title: String
  let filename: String
  let folder: String
  let modifiedAt: Date?
}

struct NotePlanFolderRecord: Codable, Equatable, Sendable {
  let title: String
  let filename: String
}

struct NotePlanSnapshot: Codable, Equatable, Sendable {
  var notes: [NotePlanNoteRecord]
  var folders: [NotePlanFolderRecord]

  static let empty = NotePlanSnapshot(notes: [], folders: [])

  var isEmpty: Bool { notes.isEmpty && folders.isEmpty }
}

enum NotePlanProviderError: LocalizedError, Equatable {
  /// NotePlan isn't running and nothing was cached yet.
  case notRunning
  case automationDenied
  /// The NotePlan build is older than the one that added the scripting commands.
  case outdatedNotePlan
  case timedOut
  case failed(String)

  var title: String {
    switch self {
    case .notRunning: return "Open NotePlan to load your notes"
    case .automationDenied: return "Allow Tuna to control NotePlan"
    case .outdatedNotePlan: return "Update NotePlan to \(NotePlanProvider.minimumNotePlanVersion)"
    case .timedOut: return "NotePlan didn’t answer"
    case .failed: return "Couldn’t read NotePlan"
    }
  }

  var errorDescription: String? {
    switch self {
    case .notRunning:
      return "Tuna reads the list from NotePlan while it is running, and keeps it for later."
    case .automationDenied:
      return "Turn on NotePlan for Tuna under Privacy & Security › Automation."
    case .outdatedNotePlan:
      return
        "This NotePlan can’t list its notes for Tuna yet. NotePlan \(NotePlanProvider.minimumNotePlanVersion) or later can."
    case .timedOut:
      return "NotePlan may be busy or showing a dialog. Tuna tries again the next time you leave NotePlan."
    case .failed(let message):
      return message
    }
  }
}

/// The only boundary to NotePlan's data. Reads go through NotePlan's own Apple Events commands, so
/// the extension never opens NotePlan's storage (local, iCloud, or a shared space) itself. NotePlan
/// has to be running to answer and is never launched for a scan; the last answer is cached so
/// notes stay searchable while it is not running.
enum NotePlanProvider {
  /// App Store / direct, and Setapp.
  static let bundleIdentifiers = ["co.noteplan.NotePlan3", "co.noteplan.NotePlan-setapp"]
  /// The first NotePlan release with `listNotes` and `listInstalledPlugins`.
  static let minimumNotePlanVersion = "3.20.2"
  static let recordSeparator = "\u{1E}"
  static let notRunningMarker = "NOTEPLAN_NOT_RUNNING"
  /// Seconds an Apple Event to NotePlan, and the osascript process around it, may take.
  static let timeout: TimeInterval = 10

  // Injectable for tests.
  nonisolated(unsafe) static var runOverride: (@Sendable (String) throws -> String)?
  nonisolated(unsafe) static var runningBundleIdentifierOverride: (@Sendable () -> String?)?
  nonisolated(unsafe) static var cacheDirectoryOverride: URL?

  static func runningBundleIdentifier() -> String? {
    if let runningBundleIdentifierOverride {
      return runningBundleIdentifierOverride()
    }
    return bundleIdentifiers.first {
      !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
    }
  }

  static func isNotePlanBundleIdentifier(_ identifier: String?) -> Bool {
    guard let identifier else { return false }
    return bundleIdentifiers.contains(identifier)
  }

  // MARK: Reads

  /// Asks the running NotePlan for its notes and folders, or serves the cached answer.
  static func loadSnapshot() -> Result<NotePlanSnapshot, NotePlanProviderError> {
    load(
      cacheURL: cacheURL(named: "notes.json"),
      script: script(bundleIdentifier:),
      parse: parse,
      isEmpty: \.isEmpty)
  }

  /// Runs `script` against the running NotePlan and caches the parsed answer. NotePlan is never
  /// launched: when it isn't running the cache is served, or `.notRunning` without one. A cached
  /// answer also stands in for an empty or failed one, but never for a refused Automation request.
  static func load<Value: Codable>(
    cacheURL: URL?,
    script: (String) -> String,
    parse: (String) throws -> Value,
    isEmpty: (Value) -> Bool
  ) -> Result<Value, NotePlanProviderError> {
    let cached: Value? = cacheURL.flatMap { readCache(Value.self, from: $0) }
    let usableCache = cached.flatMap { isEmpty($0) ? nil : $0 }

    guard let bundleIdentifier = runningBundleIdentifier() else {
      return cached.map { .success($0) } ?? .failure(.notRunning)
    }

    do {
      let output = try run(script(bundleIdentifier))
      if output == notRunningMarker {
        return cached.map { .success($0) } ?? .failure(.notRunning)
      }
      let value = try parse(output)
      // NotePlan answers with empty lists while it is still loading or has no license; a previous
      // good answer is more useful than that.
      if isEmpty(value), let usableCache {
        return .success(usableCache)
      }
      if let cacheURL { writeCache(value, to: cacheURL) }
      return .success(value)
    } catch let error as NotePlanProviderError {
      if error != .automationDenied, let usableCache {
        return .success(usableCache)
      }
      return .failure(error)
    } catch {
      return .failure(.failed(error.localizedDescription))
    }
  }

  static func script(bundleIdentifier: String) -> String {
    wrapped(
      bundleIdentifier: bundleIdentifier,
      commands: """
        set noteList to listNotes
        set folderList to listNotes of type "folders"
        """,
      result: "noteList & (character id 30) & folderList")
  }

  /// Runs `commands` only while NotePlan is running (a `tell` would launch it), with a timeout.
  static func wrapped(bundleIdentifier: String, commands: String, result: String) -> String {
    """
    if application id "\(bundleIdentifier)" is running then
      with timeout of \(Int(timeout)) seconds
        tell application id "\(bundleIdentifier)"
          \(commands.replacingOccurrences(of: "\n", with: "\n      "))
        end tell
      end timeout
      return \(result)
    else
      return "\(notRunningMarker)"
    end if
    """
  }

  static func parse(_ output: String) throws -> NotePlanSnapshot {
    let parts = output.components(separatedBy: recordSeparator)
    guard parts.count == 2 else {
      throw NotePlanProviderError.failed("NotePlan returned an unexpected answer.")
    }

    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    do {
      let notes = try decoder.decode([NotePlanNoteRecord].self, from: Data(parts[0].utf8))
      let folders = try decoder.decode([NotePlanFolderRecord].self, from: Data(parts[1].utf8))
      return NotePlanSnapshot(
        notes: notes.filter { isVisible($0.filename) },
        folders: folders.filter { isVisible($0.filename) })
    } catch {
      throw NotePlanProviderError.failed("NotePlan returned an unexpected answer.")
    }
  }

  private static func isVisible(_ filename: String) -> Bool {
    !filename.isEmpty && !filename.hasPrefix("@Trash")
  }

  // MARK: Cache

  /// Tuna's shared caches directory (a temporary one under XCTest), in a folder named after the
  /// extension. The files hold note titles, paths and plugin command names, never note content.
  static var cacheDirectory: URL {
    if let cacheDirectoryOverride { return cacheDirectoryOverride }
    let identifier =
      Bundle(for: NotePlanCatalog.self).bundleIdentifier ?? "com.brnbw.tuna.plugins.noteplan"
    return RuntimeEnvironment.cachesDirectory().appendingPathComponent(identifier)
  }

  static func cacheURL(named name: String) -> URL {
    cacheDirectory.appendingPathComponent(name)
  }

  static func readCache<Value: Decodable>(_ type: Value.Type, from url: URL) -> Value? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try? decoder.decode(type, from: data)
  }

  static func writeCache<Value: Encodable>(_ value: Value, to url: URL) {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    guard let data = try? encoder.encode(value) else { return }
    try? FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: url, options: .atomic)
  }

  // MARK: Execution

  @discardableResult
  static func run(_ source: String) throws -> String {
    if let runOverride {
      return try runOverride(source)
    }

    let result: CLIProcessResult
    do {
      result = try CLIProcessRunner.runSync(
        CLIProcessRequest(
          executablePath: "/usr/bin/osascript", arguments: ["-e", source],
          timeout: timeout + 2)
      )
    } catch {
      let message = error.localizedDescription
      throw message.localizedCaseInsensitiveContains("time")
        ? NotePlanProviderError.timedOut : NotePlanProviderError.failed(message)
    }

    guard result.succeeded else {
      throw error(forScriptFailure: result.preferredErrorMessage)
    }
    return result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Maps osascript's error text to what the user can do about it.
  static func error(forScriptFailure message: String) -> NotePlanProviderError {
    if message.contains("-1743") || message.contains("Not authorized") {
      return .automationDenied
    }
    if message.contains("-1712") {
      return .timedOut
    }
    // An older NotePlan doesn't know `listNotes` or `listInstalledPlugins`: AppleScript then
    // treats the word as an undefined variable (-2753) or can't compile the line.
    if ["-2753", "-2741", "-2740", "syntax error"].contains(where: message.contains) {
      return .outdatedNotePlan
    }
    return .failed(message)
  }
}

/// Every `noteplan://x-callback-url` link the extension opens.
enum NotePlanURLBuilder {
  enum OpenStyle {
    case mainWindow
    case newWindow
    case splitView
  }

  static func openURL(for reference: NotePlanReference, style: OpenStyle = .mainWindow) -> URL? {
    var items = [referenceItem(reference)]
    switch style {
    case .mainWindow: break
    case .newWindow: items.append(URLQueryItem(name: "subWindow", value: "yes"))
    case .splitView: items.append(URLQueryItem(name: "splitView", value: "yes"))
    }
    return url(action: "openNote", items: items)
  }

  static func addTextURL(text: String, to reference: NotePlanReference) -> URL? {
    guard let text = normalize(text) else { return nil }
    return url(
      action: "addText",
      items: [
        referenceItem(reference),
        item("text", text),
        URLQueryItem(name: "mode", value: "append"),
        URLQueryItem(name: "openNote", value: "no"),
      ])
  }

  static func addNoteURL(text: String) -> URL? {
    guard let text = normalize(text) else { return nil }
    var lines = text.components(separatedBy: .newlines)
    let title = lines.removeFirst().trimmingCharacters(in: .whitespaces)
    let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)

    var items = [item("noteTitle", title), URLQueryItem(name: "openNote", value: "yes")]
    if !body.isEmpty {
      items.append(item("text", body))
    }
    return url(action: "addNote", items: items)
  }

  static func runPluginURL(pluginID: String, command: String) -> URL? {
    guard let pluginID = normalize(pluginID), let command = normalize(command) else { return nil }
    return url(action: "runPlugin", items: [item("pluginID", pluginID), item("command", command)])
  }

  static func searchURL(query: String) -> URL? {
    guard let query = normalize(query) else { return nil }
    return url(action: "search", items: [item("text", query)])
  }

  /// A task line NotePlan recognizes with every task-marker setting.
  static func taskLine(_ text: String) -> String? {
    guard let text = normalize(text) else { return nil }
    return text.components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .map { "- [ ] \($0)" }
      .joined(separator: "\n")
  }

  private static func referenceItem(_ reference: NotePlanReference) -> URLQueryItem {
    switch reference {
    case .file(let filename): return item("fileName", filename)
    case .calendar(let period): return item("noteDate", period.noteDate())
    }
  }

  private static func url(action: String, items: [URLQueryItem]) -> URL? {
    var components = URLComponents()
    components.scheme = "noteplan"
    components.host = "x-callback-url"
    components.path = "/\(action)"
    components.percentEncodedQueryItems = items
    return components.url
  }

  /// Percent-encodes with RFC 3986 unreserved characters only, so "+", "&", and "/" in titles and
  /// filenames survive (`URLQueryItem`'s default encoding leaves "+" ambiguous with a space).
  private static func item(_ name: String, _ value: String) -> URLQueryItem {
    URLQueryItem(
      name: name,
      value: value.addingPercentEncoding(withAllowedCharacters: .notePlanUnreserved) ?? value)
  }

  static func normalize(_ value: String?) -> String? {
    guard let value else { return nil }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}

extension CharacterSet {
  fileprivate static let notePlanUnreserved = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}
