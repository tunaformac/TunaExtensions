import AppKit
import CryptoKit
import Foundation

/// One particular copy of a file or app, so a later step can tell whether something else has taken its
/// place since the user was asked about it.
struct FileIdentity: Sendable, Equatable {
  private struct Entry: Sendable, Equatable {
    var device: Int32
    var inode: UInt64
    /// Zero for folders, whose size and date change with unrelated items such as `.DS_Store`.
    var size: Int64 = 0
    var seconds = 0
    var nanoseconds = 0

    init?(_ path: String) {
      var info = stat()
      guard lstat(path, &info) == 0 else { return nil }
      device = info.st_dev
      inode = info.st_ino
      guard info.st_mode & S_IFMT != S_IFDIR else { return }
      size = info.st_size
      seconds = info.st_mtimespec.tv_sec
      nanoseconds = info.st_mtimespec.tv_nsec
    }
  }

  private var item: Entry
  /// Covers every file, folder and link inside an app. `.DS_Store` is left out, because Finder writes it.
  private var contents: [UInt64]?

  /// Nil when nothing exists at `path`.
  init?(_ path: String) {
    guard let item = Entry(path) else { return nil }
    self.item = item
    guard path.lowercased().hasSuffix(".app") else { return }
    contents = Self.contents(of: path)
  }
}

extension FileIdentity {
  /// Adds up one hash per item, so the order the folder is read in doesn't matter. `fts` is much faster
  /// here than `FileManager`, and large apps have tens of thousands of files.
  private static func contents(of folder: String) -> [UInt64]? {
    guard let root = strdup(folder) else { return nil }
    defer { free(root) }
    var roots: [UnsafeMutablePointer<CChar>?] = [root, nil]
    guard let tree = fts_open(&roots, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return nil }
    defer { fts_close(tree) }
    var sum = [UInt64](repeating: 0, count: 4)
    while let entry = fts_read(tree) {
      let info = Int32(entry.pointee.fts_info)
      if info == FTS_DP { continue }
      let path = String(cString: entry.pointee.fts_path)
      if path.hasSuffix("/.DS_Store") { continue }
      var hash = SHA256()
      hash.update(data: Data(path.dropFirst(folder.count).utf8))
      var values: [Int64] = [Int64(info)]
      if let stat = entry.pointee.fts_statp?.pointee, info != FTS_NS {
        values += [Int64(stat.st_dev), Int64(bitPattern: stat.st_ino)]
        // A folder's own size and date change with `.DS_Store`.
        if info != FTS_D {
          values += [stat.st_size, Int64(stat.st_mtimespec.tv_sec), Int64(stat.st_mtimespec.tv_nsec)]
        }
      }
      values.withUnsafeBytes { hash.update(bufferPointer: $0) }
      hash.finalize().withUnsafeBytes { digest in
        for index in sum.indices { sum[index] &+= digest.loadUnaligned(fromByteOffset: index * 8, as: UInt64.self) }
      }
    }
    return sum
  }
}

/// Everything the window removes itself goes to the Trash, and only if it passes `canTrash`.
enum MoleFiles {
  /// Folders macOS or the user's setup depends on. Their contents may be trashed; they may not.
  private static let homeFolders: Set<String> = [
    "Applications", "Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures",
    "Public", ".Trash", ".ssh", ".config",
  ]
  private static let libraryFolders: Set<String> = [
    "Accounts", "Application Scripts", "Application Support", "Caches", "CloudStorage", "Containers",
    "Cookies", "Daemon Containers", "Developer", "Fonts", "Group Containers", "HTTPStorages",
    "Keychains", "LaunchAgents", "Logs", "Mail", "Messages", "Mobile Documents", "Preferences",
    "Safari", "Saved Application State", "WebKit",
  ]

  /// Names are compared without case, as macOS does.
  private static let protectedHome = Set(homeFolders.map { $0.lowercased() })
  private static let protectedLibrary = Set(libraryFolders.map { $0.lowercased() })

  static func canTrash(_ path: String, home: String = NSHomeDirectory()) -> Bool {
    let path = path.lowercased()
    let home = home.lowercased()
    guard path.hasPrefix("/") else { return false }
    // "..", doubled slashes and the like never come from Mole or Finder; don't interpret them.
    let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
    guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return false }

    let homeParts = home.split(separator: "/").map(String.init)
    if parts.starts(with: homeParts) {
      let inside = parts.dropFirst(homeParts.count).map { $0 }
      switch inside.count {
      case 0: return false
      case 1: return !protectedHome.contains(inside[0])
      case 2: return !(inside[0] == "library" && protectedLibrary.contains(inside[1]))
      default: return true
      }
    }
    switch parts[0] {
    case "applications": return parts.count > 1 && parts != ["applications", "utilities"]
    case "library", "volumes": return parts.count > 2
    case "users": return parts.count > 2 && parts[1] == "shared"
    case "var": return parts.count > 5 && parts[1] == "folders"
    case "private": return parts.count > 6 && parts[1] == "var" && parts[2] == "folders"
    default: return false
    }
  }

  /// Moves only the copy the user was asked about.
  static func trash(
    _ path: String, reviewed: FileIdentity?,
    canTrash: (String) -> Bool = { MoleFiles.canTrash($0) }
  ) throws {
    // A link among the parent folders could lead to a protected one.
    let url = URL(fileURLWithPath: path)
    let real = url.deletingLastPathComponent().resolvingSymlinksInPath()
      .appendingPathComponent(url.lastPathComponent).path
    guard canTrash(path), canTrash(real) else {
      throw MoleError.failed("macOS or your account needs it.")
    }
    guard let reviewed, FileIdentity(path) == reviewed else {
      throw MoleError.failed("It changed after you were asked. Check again.")
    }
    try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
  }

  // MARK: Installers

  static let installerExtensions: Set<String> = ["dmg", "pkg", "iso", "xip"]

  struct InstallerScan: Equatable, Sendable {
    var rows: [MoleRow] = []
    /// Folders macOS didn't let Tuna read.
    var unreadable: [String] = []
  }

  /// Looks directly inside the folders, not in their subfolders.
  static func installers(
    in folders: [URL] = ["Downloads", "Desktop", "Documents"].map {
      URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent($0, isDirectory: true)
    }
  ) -> InstallerScan {
    var scan = InstallerScan()
    for folder in folders {
      guard
        let files = try? FileManager.default.contentsOfDirectory(
          at: folder, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
          options: .skipsHiddenFiles)
      else {
        if FileManager.default.fileExists(atPath: folder.path) {
          scan.unreadable.append(folder.lastPathComponent)
        }
        continue
      }
      for file in files where installerExtensions.contains(file.pathExtension.lowercased()) {
        let bytes = size(of: file)
        scan.rows.append(
          MoleRow(
            id: file.path, title: file.lastPathComponent, subtitle: folder.lastPathComponent,
            value: MoleText.size(bytes), bytes: bytes, symbol: "opticaldisc", path: file.path))
      }
    }
    scan.rows.sort { $0.bytes > $1.bytes }
    return scan
  }

  private static func size(of file: URL) -> Int64 {
    let keys: Set<URLResourceKey> = [.fileSizeKey, .isDirectoryKey]
    guard let values = try? file.resourceValues(forKeys: keys) else { return 0 }
    guard values.isDirectory == true else { return Int64(values.fileSize ?? 0) }
    // Older installer packages are folders.
    let files = FileManager.default.enumerator(at: file, includingPropertiesForKeys: [.fileSizeKey])
    return (files?.allObjects as? [URL] ?? []).reduce(0) {
      $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }
  }

  // MARK: Running apps

  @MainActor
  private static func running(_ path: String) -> [NSRunningApplication] {
    let app = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    return NSWorkspace.shared.runningApplications.filter {
      $0.bundleURL?.resolvingSymlinksInPath().path == app
    }
  }

  @MainActor
  static func isRunning(_ path: String) -> Bool { !running(path).isEmpty }

  /// Asks the app to quit and waits. An app that wants to save something first can refuse.
  @MainActor
  static func quit(_ path: String) async -> Bool {
    running(path).forEach { $0.terminate() }
    for _ in 0..<50 {
      if running(path).isEmpty { return true }
      try? await Task.sleep(for: .milliseconds(200))
    }
    return running(path).isEmpty
  }
}
