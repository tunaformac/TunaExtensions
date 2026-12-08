import AppKit
import Foundation
import TunaKit

struct VikunjaConnection: Sendable {
  let record: ExtensionConnectionRecord
  let accessToken: String
  /// What tells this connection apart when several are configured (see
  /// `VikunjaCatalogSupport.connectionLabels`); nil when it is the only one.
  var disambiguator: String? = nil

  var id: String { record.id }
  var displayName: String { record.trimmedDisplayName }

  /// The server's host name, or the URL as entered when it doesn't parse.
  var host: String {
    (try? VikunjaServerConfiguration(baseURLString: record.baseURLString))?.webBaseURL.host
      ?? record.trimmedBaseURLString
  }

  /// A name to show for this connection that is never blank.
  var label: String { disambiguator ?? (displayName.isEmpty ? host : displayName) }
}

/// Posted (object: nil) after this extension writes to Vikunja so catalogs drop cached results.
let VikunjaDataDidChange = Notification.Name("TunaVikunja.dataDidChange")

enum VikunjaCatalogSupport {
  static let providerIdentifier = "vikunja"

  static let connectionDefinition = ExtensionConnectionDefinition(
    providerIdentifier: providerIdentifier,
    providerName: "Vikunja",
    kind: .secret,
    supportsBaseURL: true,
    defaultBaseURL: "",
    baseURLLabel: "Vikunja URL",
    secretLabel: "API Token",
    description:
      "Enter the HTTPS URL of your Vikunja server (for example https://tasks.example.com) and an API token created in Vikunja under Settings → API Tokens with read and write access to Projects and Tasks.",
    connectButtonLabel: "Add Connection"
  )

  static func connections() -> [VikunjaConnection] {
    let store = ExtensionConnectionStore(
      extensionIdentifier: VikunjaSettings.extensionIdentifier,
      providerIdentifier: providerIdentifier
    )
    return labelled(
      store.orderedRecords().compactMap { record in
        guard
          let accessToken = store.accessToken(for: record)?.trimmingCharacters(
            in: .whitespacesAndNewlines),
          !accessToken.isEmpty
        else { return nil }
        return VikunjaConnection(record: record, accessToken: accessToken)
      })
  }

  /// Gives each connection its disambiguator when there are several.
  static func labelled(_ connections: [VikunjaConnection]) -> [VikunjaConnection] {
    let labels = connectionLabels(connections)
    return connections.map { connection in
      var connection = connection
      connection.disambiguator = labels[connection.id]
      return connection
    }
  }

  /// The connection that receives tasks added without an explicit project.
  static func defaultConnection() throws -> VikunjaConnection {
    let store = ExtensionConnectionStore(
      extensionIdentifier: VikunjaSettings.extensionIdentifier,
      providerIdentifier: providerIdentifier
    )
    return try resolveDefaultConnection(
      records: store.orderedRecords(),
      defaultRecordID: store.defaultRecordID(),
      accessToken: { store.accessToken(for: $0) }
    )
  }

  /// Picks the write target from the stored records: the explicit default when one is set,
  /// otherwise the first record. If that record's token can't be read, or the default names a
  /// record that is gone while several remain, this throws instead of moving on to another
  /// account, so a task is never sent somewhere the user didn't choose.
  static func resolveDefaultConnection(
    records: [ExtensionConnectionRecord],
    defaultRecordID: String?,
    accessToken: (ExtensionConnectionRecord) -> String?
  ) throws -> VikunjaConnection {
    guard let first = records.first else { throw VikunjaAPIError.missingConnection }
    let record: ExtensionConnectionRecord
    if let defaultRecordID {
      if let explicit = records.first(where: { $0.id == defaultRecordID }) {
        record = explicit
      } else if records.count == 1 {
        // The default is gone but only one account is left, so there is nothing to confuse.
        record = first
      } else {
        throw VikunjaAPIError.defaultConnectionMissing
      }
    } else {
      record = first
    }
    let token = accessToken(record)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !token.isEmpty else {
      let name = record.trimmedDisplayName
      throw VikunjaAPIError.connectionTokenUnavailable(
        name.isEmpty ? record.trimmedBaseURLString : name)
    }
    return VikunjaConnection(record: record, accessToken: token)
  }

  /// Labels that tell several connections apart, keyed by connection id. Each is the display
  /// name (or the server host when there is none); connections that would still read the same
  /// get the host added, then the account's user name, then their position. The labels are
  /// always distinct. Empty for a single connection.
  static func connectionLabels(_ connections: [VikunjaConnection]) -> [String: String] {
    guard connections.count > 1 else { return [:] }
    var labels = connections.map { $0.displayName.isEmpty ? $0.host : $0.displayName }

    /// Rewrites the labels that are shared by more than one connection.
    func refine(_ rewrite: (_ label: String, _ connection: VikunjaConnection, _ position: Int) -> String) {
      let groups = Dictionary(grouping: labels.indices) { labels[$0].lowercased() }
      for indices in groups.values where indices.count > 1 {
        for (position, index) in indices.sorted().enumerated() {
          labels[index] = rewrite(labels[index], connections[index], position + 1)
        }
      }
    }
    refine { label, connection, _ in
      connection.displayName.isEmpty || connection.host.isEmpty
        ? label : "\(label) (\(connection.host))"
    }
    refine { label, connection, _ in
      let user = connection.record.userName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return user.isEmpty ? label : "\(label), \(user)"
    }
    refine { label, _, position in "\(label) #\(position)" }

    return Dictionary(uniqueKeysWithValues: zip(connections.map(\.id), labels))
  }

  static func connection(id: String) -> VikunjaConnection? {
    connections().first { $0.id == id }
  }

  // MARK: Status items

  static func authRequiredItem() -> CatalogMessageItem {
    CatalogMessageItem(
      title: "Connect Vikunja",
      message: "Add a Vikunja connection in extension settings to load tasks and projects.",
      symbolName: "person.crop.circle.badge.exclamationmark",
      tintColor: .systemOrange
    )
  }

  static func loadingItem(_ subject: String = "Vikunja") -> CatalogLoadingItem {
    CatalogLoadingItem(title: "Loading \(subject)", message: "Fetching from Vikunja.")
  }

  static func emptyItem(title: String, message: String) -> CatalogMessageItem {
    CatalogMessageItem(
      title: title, message: message, symbolName: "tray", tintColor: .secondaryLabelColor)
  }

  /// With several connections, pass the failing one so its name prefixes the title.
  static func errorItem(_ error: Error, connection: VikunjaConnection? = nil) -> CatalogMessageItem {
    let title = (error as? VikunjaAPIError)?.title ?? "Vikunja request failed"
    return CatalogMessageItem(
      title: connection.map { "\($0.label): \(title)" } ?? title,
      message: error.localizedDescription,
      symbolName: "exclamationmark.triangle",
      tintColor: .systemOrange
    )
  }

  /// Shown after a task listing that stopped before the server's last page.
  static func truncatedItem(shown: Int, searching: Bool) -> CatalogMessageItem {
    guard shown > 0 else {
      // The server announced tasks but sent none: don't let that read as "nothing to do".
      return CatalogMessageItem(
        title: "Task list incomplete",
        message: "Vikunja stopped sending tasks before the end of the list. Try again.",
        symbolName: "ellipsis.circle",
        tintColor: .systemOrange
      )
    }
    return CatalogMessageItem(
      title: "Showing the first \(shown) tasks",
      message: searching
        ? "Refine the search to find tasks past the first \(shown)."
        : "Type to search, or open Vikunja, to reach tasks past the first \(shown).",
      symbolName: "ellipsis.circle",
      tintColor: .secondaryLabelColor
    )
  }

  static func postScanFinished(identifier: String) {
    NotificationCenter.default.post(name: CatalogDidFinishScan, object: identifier)
  }

  static func postDataDidChange() {
    NotificationCenter.default.post(name: VikunjaDataDidChange, object: nil)
  }

  // MARK: Multi-connection helpers

  struct ConnectionResult<Payload: Sendable>: Sendable {
    let offset: Int
    let connection: VikunjaConnection
    let payload: Result<Payload, Error>
  }

  /// Runs `operation` for every connection concurrently. Failures are captured per connection so
  /// one unreachable or unauthorized server doesn't hide the others. Results keep connection order.
  static func loadPerConnection<Payload: Sendable>(
    _ connections: [VikunjaConnection],
    operation: @escaping @Sendable (VikunjaConnection) async throws -> Payload
  ) async -> [ConnectionResult<Payload>] {
    await withTaskGroup(of: ConnectionResult<Payload>.self) { group in
      for (offset, connection) in connections.enumerated() {
        group.addTask {
          do {
            return ConnectionResult(
              offset: offset, connection: connection, payload: .success(try await operation(connection)))
          } catch {
            return ConnectionResult(offset: offset, connection: connection, payload: .failure(error))
          }
        }
      }
      var results: [ConnectionResult<Payload>] = []
      for await result in group { results.append(result) }
      return results.sorted { $0.offset < $1.offset }
    }
  }

  // MARK: Project resolution

  /// Matches the default-project setting by numeric id, then case-insensitive title, then Inbox,
  /// then the first project.
  static func resolveDefaultProject(
    _ projects: [VikunjaProject], preference: String
  ) -> VikunjaProject? {
    let trimmed = preference.trimmingCharacters(in: .whitespacesAndNewlines)
    if let id = Int(trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed),
      let match = projects.first(where: { $0.id == id })
    {
      return match
    }
    if let match = projects.first(where: { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame }) {
      return match
    }
    if let match = projects.first(where: { $0.title.caseInsensitiveCompare("Inbox") == .orderedSame }) {
      return match
    }
    return projects.first
  }

  /// "Home › Home assistant" for nested projects.
  static func projectPath(_ project: VikunjaProject, in projects: [VikunjaProject]) -> String {
    var parts = [project.title]
    var parentID = project.parentProjectID
    var guardCount = 0
    while parentID > 0, guardCount < 10, let parent = projects.first(where: { $0.id == parentID }) {
      parts.insert(parent.title, at: 0)
      parentID = parent.parentProjectID
      guardCount += 1
    }
    return parts.joined(separator: " › ")
  }

  // MARK: Formatting

  static func taskDetail(
    _ task: VikunjaTask,
    projectTitle: String?,
    connection: VikunjaConnection?,
    totalConnections: Int,
    now: Date = Date()
  ) -> String {
    var parts: [String] = []
    if totalConnections > 1, let connection {
      parts.append(connection.label)
    }
    if let projectTitle, !projectTitle.isEmpty {
      parts.append(projectTitle)
    }
    if let dueDate = task.dueDate {
      parts.append(dueDescription(dueDate, now: now))
    }
    if let priority = task.priorityName {
      parts.append(priority)
    }
    if !task.labels.isEmpty {
      parts.append(task.labels.map(\.title).joined(separator: " "))
    }
    if task.done {
      parts.append("Done")
    }
    return parts.joined(separator: " · ")
  }

  static func dueDescription(_ dueDate: Date, now: Date = Date()) -> String {
    let calendar = Calendar.autoupdatingCurrent
    if calendar.isDate(dueDate, inSameDayAs: now) {
      return "Due today"
    }
    if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
      calendar.isDate(dueDate, inSameDayAs: tomorrow)
    {
      return "Due tomorrow"
    }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
      calendar.isDate(dueDate, inSameDayAs: yesterday)
    {
      return "Due yesterday"
    }
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .none
    formatter.doesRelativeDateFormatting = false
    let prefix = dueDate < now ? "Overdue" : "Due"
    return "\(prefix) \(formatter.string(from: dueDate))"
  }

  enum DueBucket: Int, CaseIterable, Sendable {
    case overdue
    case today
    case upcoming
    case later
    case undated

    var title: String {
      switch self {
      case .overdue: return "Overdue"
      case .today: return "Today"
      case .upcoming: return "Next 7 Days"
      case .later: return "Later"
      case .undated: return "No Due Date"
      }
    }

    var symbolName: String {
      switch self {
      case .overdue: return "exclamationmark.circle"
      case .today: return "sun.max"
      case .upcoming: return "calendar"
      case .later: return "clock"
      case .undated: return "tray"
      }
    }

    var iconColor: CatalogIconColor {
      switch self {
      case .overdue: return .red
      case .today: return .orange
      case .upcoming: return .blue
      case .later: return .gray
      case .undated: return .gray
      }
    }
  }

  static func dueBucket(for task: VikunjaTask, now: Date = Date()) -> DueBucket {
    guard let dueDate = task.dueDate else { return .undated }
    let calendar = Calendar.autoupdatingCurrent
    if calendar.isDate(dueDate, inSameDayAs: now) { return .today }
    if dueDate < now { return .overdue }
    if let weekOut = calendar.date(byAdding: .day, value: 7, to: now), dueDate <= weekOut {
      return .upcoming
    }
    return .later
  }

  /// Due order: dated tasks first (soonest first), then higher priority, then title.
  /// `.orderedSame` means the two tasks tie on all three.
  static func compareByDue(_ lhs: VikunjaTask, _ rhs: VikunjaTask) -> ComparisonResult {
    switch (lhs.dueDate, rhs.dueDate) {
    case (let l?, let r?) where l != r:
      return l < r ? .orderedAscending : .orderedDescending
    case (.some, .none):
      return .orderedAscending
    case (.none, .some):
      return .orderedDescending
    default:
      break
    }
    if lhs.priority != rhs.priority {
      return lhs.priority > rhs.priority ? .orderedAscending : .orderedDescending
    }
    return lhs.title.localizedCaseInsensitiveCompare(rhs.title)
  }

  /// Whether `lhs` comes before `rhs` in due order, with `tieBreak` deciding full ties.
  static func precedesByDue(
    _ lhs: VikunjaTask, _ rhs: VikunjaTask, tieBreak: @autoclosure () -> Bool
  ) -> Bool {
    switch compareByDue(lhs, rhs) {
    case .orderedAscending: return true
    case .orderedDescending: return false
    case .orderedSame: return tieBreak()
    }
  }

  /// Tasks from one connection in due order, ties broken by task id.
  static func sortedByDue(_ tasks: [VikunjaTask]) -> [VikunjaTask] {
    tasks.sorted { precedesByDue($0, $1, tieBreak: $0.id < $1.id) }
  }

  /// Maps a Vikunja hex color to the nearest Tuna catalog icon tint.
  static func iconColor(forHex hex: String) -> CatalogIconColor {
    var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.hasPrefix("#") { value.removeFirst() }
    guard value.count == 6, let rgb = UInt32(value, radix: 16) else { return .blue }
    let r = Double((rgb >> 16) & 0xFF) / 255
    let g = Double((rgb >> 8) & 0xFF) / 255
    let b = Double(rgb & 0xFF) / 255
    let maxC = max(r, g, b)
    let minC = min(r, g, b)
    let delta = maxC - minC
    guard delta > 0.08, maxC > 0.15 else { return .gray }

    var hue: Double
    if maxC == r {
      hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
    } else if maxC == g {
      hue = (b - r) / delta + 2
    } else {
      hue = (r - g) / delta + 4
    }
    hue *= 60
    if hue < 0 { hue += 360 }

    switch hue {
    case ..<15: return .red
    case ..<40: return .orange
    case ..<70: return .yellow
    case ..<160: return .green
    case ..<185: return .mint
    case ..<200: return .teal
    case ..<250: return .blue
    case ..<275: return .indigo
    case ..<300: return .purple
    case ..<345: return .pink
    default: return .red
    }
  }
}

// MARK: - Sorting

/// Catalog sort options shared by the Vikunja catalogs: sections keep their declared order,
/// tasks sort by due date (undated last), everything else by title.
enum VikunjaSort {
  static let dueOptionID = "vikunja.due"

  /// Tuna's time sort shows newest `capturedAtDate` first, so tasks carry a mirrored due date:
  /// the sooner a task is due, the newer its timestamp. Undated tasks sort last.
  private static let mirrorPoint = Date(timeIntervalSinceReferenceDate: 1_500_000_000)  // ~2048

  static let sectionScoreBase: Double = 1_000_000_000_000

  /// Higher scores sort first. Dated tasks score by how soon they are due (sooner is higher);
  /// undated tasks fall below every dated one and order by priority.
  static func score(forDueDate dueDate: Date?, priority: Int) -> Double {
    guard let dueDate else { return Double(max(0, min(priority, 5))) }
    let mirrored = 2 * mirrorPoint.timeIntervalSinceReferenceDate - dueDate.timeIntervalSinceReferenceDate
    return 1_000 + max(0, mirrored)
  }

  static func timestamp(forDueDate dueDate: Date?) -> Date {
    guard let dueDate else { return .distantPast }
    return Date(timeIntervalSinceReferenceDate: 2 * mirrorPoint.timeIntervalSinceReferenceDate - dueDate.timeIntervalSinceReferenceDate)
  }

  static let options: [CatalogSortOption] = [
    CatalogSortOption(id: dueOptionID, title: "Due Date", detail: "Soonest first", comparator: dueSortPrecedes),
    .nameAscending,
    .nameDescending,
  ]

  /// The Due Date sort: whether `lhs` is listed before `rhs`. A strict ordering.
  static func dueSortPrecedes(_ lhs: CatalogItem, _ rhs: CatalogItem) -> Bool {
    switch (lhs, rhs) {
    case (let l as VikunjaSectionItem, let r as VikunjaSectionItem):
      if l.sortOrder != r.sortOrder { return l.sortOrder < r.sortOrder }
    case (is VikunjaSectionItem, _):
      return true
    case (_, is VikunjaSectionItem):
      return false
    case (let l as VikunjaTaskItem, let r as VikunjaTaskItem):
      // Task ids repeat across servers; the item id is qualified by connection.
      return VikunjaCatalogSupport.precedesByDue(l.task, r.task, tieBreak: l.id < r.id)
    case (is VikunjaTaskItem, _):
      return true
    case (_, is VikunjaTaskItem):
      return false
    default:
      break
    }
    return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
  }
}
