import Foundation

/// One line in any of the window's lists.
struct MoleRow: Identifiable, Equatable, Sendable {
  var id: String
  var title: String
  var subtitle = ""
  /// Shown on the right, normally a size.
  var value = ""
  var bytes: Int64 = 0
  var symbol = "doc"
  /// Shows this file's icon instead of the symbol.
  var iconPath: String?
  var section = ""
  var path: String?
  var isFolder = false
  /// Listed for information; the tool's action leaves it alone.
  var isInfo = false
  var isCloud = false
  var isHomebrew = false
  /// The name `mo uninstall` accepts for this app.
  var uninstallName: String?
}

enum MoleText {
  /// Mole's output without colours and cursor movements.
  static func plain(_ text: String) -> String {
    text.replacingOccurrences(
      of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
      .replacingOccurrences(of: "\r", with: "\n")
  }

  static func lines(_ text: String) -> [String] {
    plain(text).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
  }

  /// The first group of the pattern, or the whole match when it has no group.
  static func match(_ pattern: String, in text: String) -> String? {
    guard let regex = try? NSRegularExpression(pattern: pattern),
      let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
      let range = Range(found.range(at: found.numberOfRanges > 1 ? 1 : 0), in: text)
    else { return nil }
    return String(text[range])
  }

  static let sizePattern = "([0-9]+(?:\\.[0-9]+)?\\s?[KMGT]?B)\\b"

  /// Mole counts in powers of 1000, as Finder does.
  static func bytes(_ text: String) -> Int64 {
    guard let size = match(sizePattern, in: text),
      let number = Double(size.prefix { $0.isNumber || $0 == "." })
    else { return 0 }
    let unit = size.drop { $0.isNumber || $0 == "." || $0 == " " }
    let scale: Double =
      switch unit {
      case "KB": 1e3
      case "MB": 1e6
      case "GB": 1e9
      case "TB": 1e12
      default: 1
      }
    return Int64((number * scale).rounded())
  }

  static func size(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
  }

  static func expanded(_ path: String) -> String { (path as NSString).expandingTildeInPath }
  static func abbreviated(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

  /// The last few lines, to explain a failure.
  static func tail(_ text: String, count: Int = 4) -> String {
    lines(text).filter { !$0.allSatisfy { $0 == "=" } }.suffix(count).joined(separator: "\n")
  }
}

// MARK: - Clean

struct CleanPreview: Equatable, Sendable {
  var rows: [MoleRow] = []
  /// Mole's own total, printed last. "4.40GB", or "4.40GB+" when some sizes are unknown.
  var total: String?
  var itemCount: Int?
  var skipped: String?
  var leavesOutSystem = false
  /// Mole printed its closing summary, so an empty list really means there is nothing to clean.
  var isComplete = false

  /// Reads `mo clean --dry-run`, also while it is still being printed.
  static func parse(_ text: String) -> CleanPreview {
    var preview = CleanPreview()
    var section: String?
    for line in MoleText.lines(text) {
      if line.hasPrefix("➤") {
        section = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
      } else if line.hasPrefix("====") {
        section = nil
      } else if line.hasPrefix("Dry run complete") {
        preview.isComplete = true
      } else if line.contains("System caches need sudo") {
        preview.leavesOutSystem = true
      } else if let total = MoleText.match("^Potential space:\\s*([0-9.]+\\s?[KMGT]?B\\+?)", in: line) {
        preview.total = total
        preview.itemCount = MoleText.match("([0-9]+) items?", in: line).flatMap(Int.init)
      } else if line.hasPrefix("Skipped in this preview") {
        preview.skipped = line.components(separatedBy: " · ").dropFirst().joined(separator: " · ")
      } else if let section, var row = row(line, section: section) {
        if let index = preview.rows.firstIndex(where: {
          $0.section == row.section && $0.title == row.title && !$0.isInfo && !row.isInfo
        }) {
          // Mole lists some caches once per folder, under the same name.
          row = preview.rows[index].merging(row)
          preview.rows[index] = row
        } else {
          row.id = "clean.\(preview.rows.count)"
          preview.rows.append(row)
        }
      }
    }
    return preview
  }

  var bytes: Int64 { rows.filter { !$0.isInfo }.reduce(0) { $0 + $1.bytes } }

  private static func row(_ line: String, section: String) -> MoleRow? {
    guard let mark = line.first else { return nil }
    var parts = line.dropFirst().trimmingCharacters(in: .whitespaces).components(separatedBy: " · ")
    var row = MoleRow(id: "", title: parts[0], symbol: "folder", section: section)
    switch mark {
    case "○", "→":
      // "User app cache · 29 items, 288.3MB dry"; older versions put a comma before the size.
      if parts.count == 1, let comma = parts[0].range(of: ", ", options: .backwards) {
        parts = [String(parts[0][..<comma.lowerBound]), String(parts[0][comma.upperBound...])]
      }
      guard parts.count > 1 else { return row }
      let detail = parts.removeLast()
      row.title = parts.joined(separator: " · ")
      row.bytes = MoleText.bytes(detail)
      row.value = row.bytes > 0 ? MoleText.size(row.bytes) : ""
      row.subtitle =
        row.bytes > 0
        ? detail.components(separatedBy: ", ").first { MoleText.match("^[0-9]+ [a-z]+$", in: $0) != nil } ?? ""
        : "Size not measured"
    case "⊙", "◎":
      row.isInfo = true
      row.symbol = "info.circle"
      let details = parts.dropFirst()
      row.value = details.first { MoleText.match("^\(MoleText.sizePattern)", in: $0) != nil } ?? ""
      row.subtitle = (["Not cleaned"] + details.filter { $0 != row.value }).joined(separator: " · ")
    default:
      return nil
    }
    return row
  }

  /// "Removed: 4.1GB · 300 items" and the free space, from a real `mo clean`.
  static func result(_ text: String) -> (title: String, detail: String) {
    let lines = MoleText.lines(text)
    let removed = lines.compactMap { MoleText.match("^Removed: (.+)$", in: $0) }.last
    let free = lines.last { $0.hasPrefix("Free space:") }
    guard let removed else { return ("Nothing Left to Clean", free ?? "") }
    return ("Removed \(removed)", free ?? "")
  }
}

extension MoleRow {
  fileprivate func merging(_ other: MoleRow) -> MoleRow {
    var merged = self
    merged.bytes += other.bytes
    merged.value = merged.bytes > 0 ? MoleText.size(merged.bytes) : ""
    let count = (MoleText.match("^([0-9]+) locations$", in: subtitle).flatMap(Int.init) ?? 1) + 1
    merged.subtitle = "\(count) locations"
    return merged
  }
}

// MARK: - Optimize

struct OptimizePreview: Equatable, Sendable {
  var rows: [MoleRow] = []
  var count: Int?
  var outcome: String?
  /// What Mole noticed about the Mac before the list of tasks.
  var notes: [String] = []

  static func parse(_ text: String) -> OptimizePreview {
    var preview = OptimizePreview()
    var section: String?
    var ended = false
    for line in MoleText.lines(text) {
      if line.hasPrefix("➤") {
        section = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
      } else if line.hasPrefix("====") {
        section = nil
        ended = true
      } else if let count = MoleText.match("^Would apply ([0-9]+) optimization", in: line) {
        preview.count = Int(count)
      } else if ended, line.contains("unchanged") || line.contains("skipped") {
        preview.outcome = line.replacingOccurrences(of: " | ", with: ", ")
      } else if let mark = line.first, "○→✓◎⊙".contains(mark) {
        let detail = line.dropFirst().trimmingCharacters(in: .whitespaces)
        if let section {
          let needsAttention = "◎⊙".contains(mark)
          preview.rows.append(
            MoleRow(
              id: "optimize.\(preview.rows.count)", title: section, subtitle: detail,
              symbol: needsAttention ? "exclamationmark.circle" : "checkmark.circle",
              isInfo: needsAttention))
        } else if mark == "◎", !ended {
          preview.notes.append(detail)
        }
      }
    }
    return preview
  }

  static func result(_ output: MoleOutput) -> (title: String, detail: String)? {
    let lines = MoleText.lines(output.output)
    guard let applied = lines.compactMap({ MoleText.match("^Applied (.+)$", in: $0) }).last
    else { return nil }
    let outcome = lines.last { MoleText.match("^[0-9]+ (unchanged|skipped|unavailable|need|failed)", in: $0) != nil }
    return (
      output.succeeded ? "Applied \(applied)" : "Applied \(applied), with Problems",
      (outcome ?? "").replacingOccurrences(of: " | ", with: ", "))
  }
}

// MARK: - Uninstall

enum InstalledApps {
  private struct Entry: Decodable {
    var name: String
    var path: String
    var source: String?
    var uninstall_name: String?
    var size: String?
  }

  /// Reads `mo uninstall --list`.
  static func parse(_ text: String) throws -> [MoleRow] {
    guard let entries = try? JSONDecoder().decode([Entry].self, from: Data(text.utf8)) else {
      throw MoleError.unreadable("installed apps")
    }
    return entries.map { entry in
      // Some names carry invisible direction marks (WhatsApp's does).
      let name = String(entry.name.unicodeScalars.filter { $0.properties.generalCategory != .format })
      let size = MoleText.bytes(entry.size ?? "")
      let isHomebrew = entry.source == "Homebrew"
      return MoleRow(
        id: entry.path, title: name,
        subtitle: isHomebrew
          ? "Installed with Homebrew"
          : MoleText.abbreviated((entry.path as NSString).deletingLastPathComponent),
        value: size > 0 ? MoleText.size(size) : "", bytes: size, symbol: "app",
        iconPath: entry.path, path: entry.path, isHomebrew: isHomebrew,
        uninstallName: entry.uninstall_name ?? entry.name)
    }
    .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
  }
}

/// What `mo uninstall --dry-run` says belongs to one app.
struct UninstallPlan: Equatable, Sendable {
  struct Item: Equatable, Sendable {
    var path: String
    var bytes: Int64
  }

  /// The app first, then its files.
  var items: [Item] = []
  /// Files Mole would need an administrator for, or only points out.
  var leftAlone: [String] = []

  var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }

  /// Refuses anything but a plan for exactly this app.
  static func parse(_ text: String, appPath: String) throws -> UninstallPlan {
    let lines = MoleText.lines(text)
    guard let start = lines.firstIndex(where: { $0.hasPrefix("Files to be removed") }) else {
      let reason = MoleText.tail(text)
      throw MoleError.failed(reason.isEmpty ? "Mole found nothing to uninstall." : reason)
    }
    let matched = lines[..<start].compactMap { MoleText.match("Matched ([0-9]+) app", in: $0) }.last
    var plan = UninstallPlan()
    for line in lines[start...] {
      let text = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("✓") {
        plan.items.append(item(text))
      } else if line.hasPrefix("◎"), let path = MoleText.match("^(?:System|Review only): (.+)$", in: text) {
        plan.leftAlone.append(item(path).path)
      }
    }
    guard matched == "1", plan.items.first?.path == appPath else {
      throw MoleError.failed(
        "Mole matched more than this app, or a different one. Press ⌘T to choose in Terminal.")
    }
    return plan
  }

  private static func item(_ text: String) -> Item {
    guard let dot = text.range(of: " · ", options: .backwards),
      MoleText.match("^\(MoleText.sizePattern)$", in: String(text[dot.upperBound...])) != nil
    else { return Item(path: MoleText.expanded(text), bytes: 0) }
    return Item(
      path: MoleText.expanded(String(text[..<dot.lowerBound])),
      bytes: MoleText.bytes(String(text[dot.upperBound...])))
  }
}

// MARK: - Analyze

struct DiskAnalysis: Equatable, Sendable {
  var rows: [MoleRow]
  var total: Int64
  /// Mole couldn't read or finish everything, so sizes are too low.
  var isPartial: Bool

  private struct Answer: Decodable {
    struct Entry: Decodable {
      var name: String
      var path: String
      var size: Int64
      var is_dir: Bool
      var scan_status: String?
    }
    var scan_status: String?
    var entries: [Entry]?
    var total_size: Int64?
  }

  static func parse(_ text: String) throws -> DiskAnalysis {
    guard let answer = try? JSONDecoder().decode(Answer.self, from: Data(text.utf8)),
      let entries = answer.entries
    else { throw MoleError.unreadable("this folder") }
    let rows = entries.sorted { $0.size > $1.size }.map { entry in
      let isPartial = entry.scan_status.map { $0 != "complete" } ?? false
      return MoleRow(
        id: entry.path, title: entry.name, subtitle: isPartial ? "Not everything could be read" : "",
        value: MoleText.size(entry.size), bytes: entry.size,
        symbol: entry.is_dir ? "folder.fill" : "doc", path: entry.path, isFolder: entry.is_dir)
    }
    return DiskAnalysis(
      rows: rows, total: answer.total_size ?? rows.reduce(0) { $0 + $1.bytes },
      isPartial: answer.scan_status.map { $0 != "complete" } ?? false)
  }
}

// MARK: - Purge

enum PurgePreview {
  /// Reads the "✓ [DRY RUN] ~/Projects/site/node_modules, 120.0MB" lines of `mo purge --dry-run`.
  /// Throws when Mole counted more than could be read, rather than showing a short list.
  static func parse(_ text: String) throws -> [MoleRow] {
    let rows = rows(text)
    let count = MoleText.lines(text).compactMap { MoleText.match("\\| Items: ([0-9]+)", in: $0) }.last
    guard Int(count ?? "0") ?? 0 <= rows.count else { throw MoleError.unreadable("your projects") }
    return rows
  }

  private static func rows(_ text: String) -> [MoleRow] {
    MoleText.lines(text).compactMap { line -> MoleRow? in
      guard var rest = MoleText.match("^✓ \\[DRY RUN\\] (.+)$", in: line),
        let comma = rest.range(of: ", ", options: .backwards)
      else { return nil }
      let size = String(rest[comma.upperBound...])
      rest = String(rest[..<comma.lowerBound])
      let isCloud = rest.hasPrefix("[cloud] ")
      if isCloud { rest.removeFirst("[cloud] ".count) }
      let path = MoleText.expanded(rest)
      guard path.hasPrefix("/") else { return nil }
      let project = (path as NSString).deletingLastPathComponent
      let bytes = MoleText.bytes(size)
      return MoleRow(
        id: path, title: "\((project as NSString).lastPathComponent) · \((path as NSString).lastPathComponent)",
        subtitle: (isCloud ? "In cloud storage · " : "") + MoleText.abbreviated(project),
        value: bytes > 0 ? MoleText.size(bytes) : "Unknown size", bytes: bytes, symbol: "shippingbox",
        path: path, isFolder: true, isCloud: isCloud)
    }
    .sorted { $0.bytes > $1.bytes }
  }
}

// MARK: - Version

enum MoleAnswers {
  static func version(_ text: String) -> String? {
    MoleText.match("Mole version ([0-9][0-9A-Za-z.\\-]*)", in: MoleText.plain(text))
  }
}
