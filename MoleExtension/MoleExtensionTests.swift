import AppKit
import Foundation
import TunaKit
import XCTest

@testable import MoleExtension

/// Records what the window asked the Mac to do, and answers with captured output.
private final class FakeMac: @unchecked Sendable {
  private let lock = NSLock()
  private var _commands: [[String]] = []
  private var _trashed: [String] = []
  private var _terminal: [[String]] = []
  private var _answers: [String: MoleOutput] = [
    "clean --dry-run": .init(exitCode: 0, output: Fixtures.clean, errors: ""),
    "clean": .init(exitCode: 0, output: Fixtures.cleaned, errors: ""),
    "optimize --dry-run": .init(exitCode: 0, output: Fixtures.optimize, errors: ""),
    "uninstall --list": .init(exitCode: 0, output: Fixtures.apps, errors: ""),
    "uninstall --dry-run Milkshake": .init(exitCode: 0, output: Fixtures.uninstall, errors: ""),
    "purge --dry-run": .init(exitCode: 0, output: Fixtures.purge, errors: ""),
    "--version": .init(exitCode: 0, output: "\nMole version 1.77.0\nmacOS: 27.2.1\n", errors: ""),
    "analyze --json \(NSHomeDirectory())": .init(exitCode: 0, output: Fixtures.home, errors: ""),
    "analyze --json \(NSHomeDirectory())/Projects": .init(exitCode: 0, output: Fixtures.projects, errors: ""),
  ]
  var untrashable: Set<String> = []
  var isInstalled = true
  var homebrew: String? = "/fake/brew"
  var installs = true
  var runs = false
  var quits = true

  var commands: [[String]] { lock.withLock { _commands } }
  var trashed: [String] { lock.withLock { _trashed } }
  var terminal: [[String]] { lock.withLock { _terminal } }
  func answer(_ command: String, _ output: MoleOutput) { lock.withLock { _answers[command] = output } }

  var services: MoleServices {
    MoleServices(
      settings: { .init() },
      locate: { [self] _ in
        guard isInstalled else { throw MoleError.notInstalled }
        return "/fake/mo"
      },
      homebrew: { [self] in homebrew },
      run: { [self] executable, arguments, _, _ in
        if executable == "/fake/brew" {
          lock.withLock { _commands.append(["brew"] + arguments) }
          guard installs else { return MoleOutput(exitCode: 1, output: "", errors: "No network") }
          isInstalled = true
          return MoleOutput(exitCode: 0, output: "", errors: "")
        }
        let answer = lock.withLock {
          _commands.append(arguments)
          return _answers[arguments.joined(separator: " ")]
        }
        guard let answer else { throw MoleError.failed("Unexpected: \(arguments)") }
        return answer
      },
      identify: { FileIdentity($0) },
      trash: { [self] path, _ in
        if untrashable.contains(path) { throw MoleError.failed("No permission.") }
        lock.withLock { _trashed.append(path) }
      },
      installers: { .init(rows: [MoleRow(id: "/x/A.dmg", title: "A.dmg", bytes: 5, path: NSHomeDirectory() + "/Downloads/A.dmg")]) },
      isRunning: { [self] _ in runs },
      quit: { [self] _ in quits },
      openTerminal: { [self] _, arguments in lock.withLock { _terminal.append(arguments) } },
      reveal: { _ in })
  }
}

@MainActor
final class MoleExtensionTests: XCTestCase {
  private func model(_ mac: FakeMac, showing tool: MoleTool) async -> MoleWindowModel {
    let model = MoleWindowModel(services: mac.services)
    _ = model.handle(.tool(tool.rawValue + 1))
    await model.waitForLoad()
    return model
  }

  /// Presses the dialog's button.
  private func confirm(_ model: MoleWindowModel) throws {
    model.confirm(try XCTUnwrap(model.confirmation))
  }

  // MARK: Declaration

  func testDeclarationIsValid() throws {
    let declaration = try XCTUnwrap(
      try MoleExtension(bundle: Bundle(for: MoleExtension.self)).declaration)
    try declaration.validate()
    XCTAssertEqual(declaration.catalogs.map(\.id), ["mole.window"])
    XCTAssertEqual(declaration.settings.map(\.key), ["MolePath", "AnalyzeFolder", "RefreshSeconds"])
  }

  func testTheOnlyItemOpensTheWindowAndReturnsAtOnce() async throws {
    var opened = 0
    let declaration = try XCTUnwrap(
      try MoleExtension(bundle: Bundle(for: MoleExtension.self)).declaration)
    XCTAssertEqual(declaration.catalogs.count, 1)
    let items = MoleCatalog.makeObjects { opened += 1 }
    XCTAssertEqual(items.map(\.id), ["mole.open"])
    let result = await (items[0] as? CommandItem)?.run()
    guard case .success = result else { return XCTFail("\(String(describing: result))") }
    XCTAssertEqual(opened, 1)
  }

  func testSettings() {
    let values = MoleSettings.values(molePath: " ~/mo ", analyzeFolder: "relative", refreshSeconds: "0")
    XCTAssertEqual(values.molePath, NSHomeDirectory() + "/mo")
    XCTAssertNil(values.analyzeFolder)
    XCTAssertEqual(values.refreshSeconds, 2)
    XCTAssertEqual(MoleSettings.values(molePath: "", analyzeFolder: "~", refreshSeconds: "x").refreshSeconds, 5)
    XCTAssertEqual(MoleSettings.values(molePath: "", analyzeFolder: "~", refreshSeconds: "x").analyzeFolder, NSHomeDirectory())
  }

  // MARK: Finding and running Mole

  func testAWrongCustomPathIsReportedNotReplaced() throws {
    XCTAssertThrowsError(try MoleLocator.locate(custom: "/nope/mo", candidates: ["/good/mo"]) { $0 == "/good/mo" }) {
      XCTAssertEqual($0 as? MoleError, .badPath("/nope/mo"))
    }
    XCTAssertEqual(try MoleLocator.locate(custom: "", candidates: ["/a", "/b"]) { $0 == "/b" }, "/b")
    XCTAssertThrowsError(try MoleLocator.locate(custom: "", candidates: ["/a"]) { _ in false })
  }

  func testShellReturnsOutputErrorsAndExitCode() async throws {
    let output = try await MoleShell.run("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"], timeout: 10)
    XCTAssertEqual(output, MoleOutput(exitCode: 3, output: "out\n", errors: "err\n"))
  }

  func testShellStopsTheWholeCommandOnCancelAndOnTimeout() async throws {
    let started = Date()
    // The child ignores its parent's exit, so only stopping the group ends it.
    let task = Task { try await MoleShell.run("/bin/sh", ["-c", "sleep 47.31 & wait"], timeout: 40) }
    try await Task.sleep(for: .milliseconds(400))
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("Expected cancellation")
    } catch { XCTAssertTrue(error is CancellationError) }
    do {
      _ = try await MoleShell.run("/bin/sh", ["-c", "sleep 47.31"], timeout: 0.3)
      XCTFail("Expected a timeout")
    } catch { XCTAssertEqual(error as? MoleError, .timedOut) }
    XCTAssertLessThan(Date().timeIntervalSince(started), 15)
    let left = try await MoleShell.run("/usr/bin/pgrep", ["-f", "sleep 47.31"], timeout: 5)
    XCTAssertEqual(left.output, "")
  }

  func testTerminalScriptQuotesHostileNames() {
    let script = MoleTerminal.script(executable: "/opt/mo", arguments: ["uninstall", "It's; rm -rf ~ $(x)"])
    XCTAssertTrue(script.hasSuffix("'/opt/mo' 'uninstall' 'It'\\''s; rm -rf ~ $(x)'\n"))
  }

  // MARK: Parsing

  func testSizes() {
    XCTAssertEqual(MoleText.bytes("4.40GB"), 4_400_000_000)
    XCTAssertEqual(MoleText.bytes("840KB dry"), 840_000)
    XCTAssertEqual(MoleText.bytes("12 items"), 0)
    XCTAssertEqual(MoleText.plain("\u{1B}[2J\u{1B}[H\u{1B}[0;32m✓\u{1B}[0m ok"), "✓ ok")
  }

  func testCleanPreview() {
    let preview = CleanPreview.parse(Fixtures.clean)
    XCTAssertEqual(preview.total, "4.40GB")
    XCTAssertEqual(preview.itemCount, 309)
    XCTAssertTrue(preview.leavesOutSystem)
    XCTAssertEqual(preview.skipped, "Brave, bun, Visual Studio Code")
    XCTAssertEqual(
      preview.rows.map(\.title),
      [
        "User app cache", "npm cache", "Python bytecode cache · ImageSpace", "Simulator caches",
        "Obsolete VS Code extension", "Homebrew cleanup", "Compiled model cache (python)",
      ])
    let first = preview.rows[0]
    XCTAssertEqual(first.section, "User essentials")
    XCTAssertEqual(first.subtitle, "29 items")
    XCTAssertEqual(first.bytes, 288_300_000)
    XCTAssertEqual(preview.rows[1].subtitle, "Size not measured")
    XCTAssertEqual(preview.rows[4].subtitle, "2 locations")
    XCTAssertEqual(preview.rows[4].bytes, 91_000_000)
    XCTAssertEqual(preview.rows.filter(\.isInfo).map(\.title), ["Simulator caches", "Compiled model cache (python)"])
    XCTAssertEqual(preview.rows[6].value, "1.41GB")
    XCTAssertEqual(Set(preview.rows.map(\.id)).count, preview.rows.count)
  }

  func testCleanResultReportsWhatMoleRemoved() {
    let result = CleanPreview.result(Fixtures.cleaned)
    XCTAssertEqual(result.title, "Removed 4.12GB · 300 items")
    XCTAssertEqual(CleanPreview.result("System was already clean; no additional space freed.").title, "Nothing Left to Clean")
  }

  func testOptimizePreviewAndResult() {
    let preview = OptimizePreview.parse(Fixtures.optimize)
    XCTAssertEqual(preview.count, 1)
    XCTAssertEqual(preview.outcome, "13 unchanged, 4 skipped, 1 unavailable")
    XCTAssertEqual(preview.rows.map(\.title), ["Finder Cache Refresh", "Finder Cache Refresh", "Database Optimization"])
    XCTAssertEqual(preview.rows.map(\.isInfo), [false, false, true])
    XCTAssertEqual(preview.notes.count, 2)
    let done = MoleOutput(exitCode: 1, output: "Applied 3 optimizations\n2 unchanged | 1 failed\n", errors: "")
    XCTAssertEqual(OptimizePreview.result(done)?.title, "Applied 3 optimizations, with Problems")
    XCTAssertEqual(OptimizePreview.result(done)?.detail, "2 unchanged, 1 failed")
    XCTAssertNil(OptimizePreview.result(MoleOutput(exitCode: 1, output: "boom", errors: "")))
  }

  func testInstalledApps() throws {
    let apps = try InstalledApps.parse(Fixtures.apps)
    XCTAssertEqual(apps.map(\.title), ["Milkshake", "VLC", "WhatsApp"])
    XCTAssertEqual(apps.map(\.isHomebrew), [false, true, false])
    XCTAssertEqual(apps[2].uninstallName, "\u{200E}WhatsApp")
    XCTAssertThrowsError(try InstalledApps.parse("not json"))
  }

  func testUninstallPlan() throws {
    let plan = try UninstallPlan.parse(Fixtures.uninstall, appPath: "/Applications/Milkshake.app")
    XCTAssertEqual(
      plan.items.map(\.path),
      [
        "/Applications/Milkshake.app",
        NSHomeDirectory() + "/Library/Containers/com.milkshake.player.Milkshake",
        NSHomeDirectory() + "/Library/Application Scripts/com.milkshake.player.Milkshake",
      ])
    XCTAssertEqual(plan.items.map(\.bytes), [19_800_000, 336_000, 0])
    XCTAssertEqual(plan.leftAlone, ["/Library/LaunchDaemons/com.milkshake.plist"])
  }

  func testUninstallPlanRefusesAnotherOrASecondApp() {
    XCTAssertThrowsError(try UninstallPlan.parse(Fixtures.uninstall, appPath: "/Applications/Other.app"))
    let two = Fixtures.uninstall.replacingOccurrences(of: "Matched 1 app", with: "Matched 2 app")
    XCTAssertThrowsError(try UninstallPlan.parse(two, appPath: "/Applications/Milkshake.app"))
    XCTAssertThrowsError(try UninstallPlan.parse("No matching applications found.", appPath: "/x")) {
      XCTAssertEqual($0.localizedDescription, "No matching applications found.")
    }
  }

  func testAnalysis() throws {
    let analysis = try DiskAnalysis.parse(Fixtures.home)
    XCTAssertEqual(analysis.rows.map(\.title), ["Projects", "notes.txt"])
    XCTAssertTrue(analysis.isPartial)
    XCTAssertThrowsError(try DiskAnalysis.parse("{}"))
  }

  func testPurgePreview() throws {
    let rows = try PurgePreview.parse(Fixtures.purge)
    XCTAssertEqual(rows.map(\.title), ["site · node_modules", "app, old · dist"])
    XCTAssertEqual(rows.map(\.isCloud), [false, true])
    XCTAssertEqual(rows[0].path, NSHomeDirectory() + "/Projects/site/node_modules")
    XCTAssertEqual(try PurgePreview.parse("No items selected\n"), [])
    XCTAssertThrowsError(
      try PurgePreview.parse("new format\nWould free approximately: 900.7MB | Items: 1 | Free: 28GB"),
      "A list that can't be read isn't an empty one")
  }

  func testStatus() throws {
    let status = try MoleStatus.parse(Fixtures.status)
    XCTAssertEqual(status.healthScore, 82)
    XCTAssertEqual(status.cpu?.perCore, [49.3, 0])
    XCTAssertEqual(status.memory?.usedPercent, 78.9)
    XCTAssertEqual(status.activeNetworks.map(\.name), ["en0"])
    XCTAssertEqual(status.batteries, nil)
    XCTAssertEqual(MoleStatus.rate(0.5), "500 KB/s")
  }

  func testVersionAnswer() {
    XCTAssertEqual(MoleAnswers.version("Mole version 1.77.0\n"), "1.77.0")
  }

  // MARK: What may be trashed

  func testProtectedFoldersCannotBeTrashed() {
    let home = "/Users/me"
    for path in [
      "/", "/Users", home, home + "/Documents", home + "/Library", home + "/Library/Caches",
      home + "/Library/Keychains", "/Applications", "/Applications/Utilities", "/System/Library/x",
      "/Library/Preferences", "/Volumes/Disk", "/usr/local/bin/mo", "/private/var/db/x", "relative",
      "", home + "/a/../../other", home + "//Documents", home + "/Documents/",
      "/Users/other/Documents/a",
    ] {
      XCTAssertFalse(MoleFiles.canTrash(path, home: home), path)
    }
    for path in [
      home + "/old.zip", home + "/Documents/a", home + "/Library/Caches/com.app", "/Applications/A.app",
      "/Library/Application Support/A", "/Volumes/Disk/a", "/var/folders/qc/abc/C/com.app",
    ] {
      XCTAssertTrue(MoleFiles.canTrash(path, home: home), path)
    }
  }

  func testProtectionIgnoresCaseAndSeesThroughLinkedFolders() throws {
    XCTAssertFalse(MoleFiles.canTrash("/users/me/documents", home: "/Users/me"))
    XCTAssertFalse(MoleFiles.canTrash("/Users/me/library/caches", home: "/Users/me"))

    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("Mole-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let kept = root.appendingPathComponent("real/kept")
    try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
    let link = root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: kept.deletingLastPathComponent())
    let path = link.path + "/kept"
    XCTAssertThrowsError(
      try MoleFiles.trash(path, reviewed: FileIdentity(path)) { $0 != kept.path })
    XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
  }

  func testOnlyTheReviewedCopyIsTrashed() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("Mole-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let app = root.appendingPathComponent("Hello.app")
    func install(_ version: String) throws {
      try? FileManager.default.removeItem(at: app)
      try FileManager.default.createDirectory(
        at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
      try writeVersion(version)
    }
    func writeVersion(_ version: String) throws {
      let info = ["CFBundleIdentifier": "test.hello", "CFBundleShortVersionString": version]
      try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: app.appendingPathComponent("Contents/Info.plist"))
    }
    try install("0.9")
    let reviewed = FileIdentity(app.path)
    XCTAssertNotNil(reviewed)
    XCTAssertEqual(FileIdentity(app.path), reviewed)

    try Data().write(to: app.appendingPathComponent("Contents/.DS_Store"))
    XCTAssertEqual(FileIdentity(app.path), reviewed, "Finder's own files don't count")
    try Data("x".utf8).write(to: app.appendingPathComponent("Contents/Added"))
    XCTAssertNotEqual(FileIdentity(app.path), reviewed, "Any file inside the app counts")
    try FileManager.default.removeItem(at: app.appendingPathComponent("Contents/Added"))
    XCTAssertEqual(FileIdentity(app.path), reviewed)

    try writeVersion("2.0")
    XCTAssertThrowsError(try MoleFiles.trash(app.path, reviewed: reviewed) { _ in true }, "Updated in place")
    try install("0.9")
    XCTAssertThrowsError(try MoleFiles.trash(app.path, reviewed: reviewed) { _ in true }, "Swapped")
    XCTAssertThrowsError(try MoleFiles.trash(app.path, reviewed: nil) { _ in true }, "Appeared later")
    XCTAssertTrue(FileManager.default.fileExists(atPath: app.path))
    XCTAssertNil(FileIdentity(root.path + "/missing"))
  }

  func testInstallerScanLooksOnlyDirectlyInsideTheFolders() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("Mole-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("Deep"), withIntermediateDirectories: true)
    for (name, size) in [("a.DMG", 10), ("b.pkg", 20), ("c.txt", 30), ("Deep/d.iso", 40)] {
      try Data(count: size).write(to: root.appendingPathComponent(name))
    }
    let scan = MoleFiles.installers(in: [root, root.appendingPathComponent("Missing")])
    XCTAssertEqual(scan.rows.map(\.title), ["b.pkg", "a.DMG"])
    XCTAssertEqual(scan.unreadable, [])
  }

  // MARK: The window

  func testAChangeCanBeStopped() async throws {
    let mac = FakeMac()
    var services = mac.services
    let run = services.run
    services.run = { executable, arguments, timeout, progress in
      if arguments == ["clean"] { try await Task.sleep(for: .seconds(60)) }
      return try await run(executable, arguments, timeout, progress)
    }
    let model = MoleWindowModel(services: services)
    _ = model.handle(.tool(2))
    await model.waitForLoad()
    _ = model.handle(.enter)
    try confirm(model)
    XCTAssertEqual(model.busy, .clean)
    model.stop()
    XCTAssertEqual(model.busy, .clean, "Closing the window doesn't stop a confirmed change")
    model.stopOperation()
    await model.waitForOperation()
    XCTAssertNil(model.busy)
    XCTAssertEqual(model.page.phase, .failed("Stopped. What was already done stays done."))
  }

  func testAnUnreadableCleanPreviewIsNotAnEmptyOne() async {
    let mac = FakeMac()
    mac.answer("clean --dry-run", MoleOutput(exitCode: 0, output: "A new format", errors: ""))
    let model = await model(mac, showing: .clean)
    guard case .failed = model.page.phase else { return XCTFail("\(model.page.phase)") }
  }

  func testNothingIsCleanedBeforeTheQuestionIsAnswered() async throws {
    let mac = FakeMac()
    let model = await model(mac, showing: .clean)
    XCTAssertEqual(model.page.headline, "4.40GB to clean · 309 items")
    XCTAssertTrue(model.handle(.enter))
    XCTAssertEqual(model.confirmation?.operation, .clean)
    XCTAssertTrue(model.handle(.escape))
    XCTAssertNil(model.confirmation)
    XCTAssertFalse(mac.commands.contains(["clean"]))

    _ = model.handle(.enter)
    _ = model.handle(.enter)
    XCTAssertFalse(mac.commands.contains(["clean"]), "A second Return doesn't answer the question")
    XCTAssertEqual(model.confirmation?.isDestructive, true)
    try confirm(model)
    await model.waitForOperation()
    XCTAssertEqual(mac.commands.filter { $0 == ["clean"] }.count, 1)
    XCTAssertEqual(
      model.page.phase, .finished(title: "Removed 4.12GB · 300 items", detail: "Free space: 29.6GB"))
  }

  func testOtherKeysDoNothingWhileAQuestionIsOpen() async {
    let model = await model(FakeMac(), showing: .clean)
    _ = model.handle(.enter)
    XCTAssertTrue(model.handle(.tool(1)))
    XCTAssertEqual(model.tool, .clean)
    XCTAssertNotNil(model.confirmation)
  }

  func testArrowsMoveThroughTheMenuAndIntoTheToolAndBack() async throws {
    let mac = FakeMac()
    let model = MoleWindowModel(services: mac.services)
    XCTAssertTrue(model.isInSidebar)
    _ = model.handle(.up)
    XCTAssertEqual(model.tool, .status)
    for _ in 0..<3 { _ = model.handle(.down) }
    XCTAssertEqual(model.tool, .uninstall)
    XCTAssertEqual(mac.commands, [], "Tools passed on the way don't start")
    _ = model.handle(.right)
    await model.waitForLoad()
    XCTAssertFalse(model.isInSidebar)
    XCTAssertEqual(mac.commands, [["uninstall", "--list"]])
    _ = model.handle(.down)
    XCTAssertEqual(model.selected?.title, "VLC")
    XCTAssertEqual(model.tool, .uninstall)
    _ = model.handle(.left)
    XCTAssertTrue(model.isInSidebar)
    _ = model.handle(.up)
    XCTAssertEqual(model.tool, .optimize)
    try await Task.sleep(for: .milliseconds(600))
    await model.waitForLoad()
    XCTAssertEqual(model.page.phase, .ready, "Stopping on a tool loads it")
    _ = model.handle(.enter)
    XCTAssertNil(model.confirmation, "Return in the menu only goes into the tool")
    XCTAssertFalse(model.isInSidebar)
    model.query = "x"
    XCTAssertFalse(model.handle(.left), "The arrow moves the cursor in typed text")
  }

  func testUninstallTrashesExactlyThePlanAppFirst() async throws {
    let mac = FakeMac()
    mac.runs = true
    let model = await model(mac, showing: .uninstall)
    XCTAssertEqual(model.selected?.title, "Milkshake")
    _ = model.handle(.enter)
    await model.waitForOperation()
    XCTAssertEqual(model.confirmation?.lines.count, 3)
    XCTAssertTrue(model.confirmation?.message.contains("is open and quits first") ?? false)
    XCTAssertEqual(mac.trashed, [])
    try confirm(model)
    await model.waitForOperation()
    XCTAssertEqual(mac.trashed.first, "/Applications/Milkshake.app")
    XCTAssertEqual(mac.trashed.count, 3)
    XCTAssertEqual(model.page.rows.map(\.title), ["VLC", "WhatsApp"])
  }

  func testAnAppThatCannotBeMovedKeepsItsData() async throws {
    let mac = FakeMac()
    mac.untrashable = ["/Applications/Milkshake.app"]
    let model = await model(mac, showing: .uninstall)
    _ = model.handle(.enter)
    await model.waitForOperation()
    try confirm(model)
    await model.waitForOperation()
    XCTAssertEqual(mac.trashed, [])
    XCTAssertEqual(model.page.rows.count, 3)
    XCTAssertTrue(model.page.message?.contains("Nothing was removed") ?? false)
  }

  func testAnAppThatDoesNotQuitIsKept() async throws {
    let mac = FakeMac()
    mac.runs = true
    mac.quits = false
    let model = await model(mac, showing: .uninstall)
    _ = model.handle(.enter)
    await model.waitForOperation()
    try confirm(model)
    await model.waitForOperation()
    XCTAssertEqual(mac.trashed, [])
  }

  func testClosingWhileMoleLooksDropsTheUninstallQuestion() async {
    let model = await model(FakeMac(), showing: .uninstall)
    _ = model.handle(.enter)
    model.stop()
    await model.waitForOperation()
    XCTAssertNil(model.confirmation)
  }

  func testHomebrewAppsGoToTerminal() async throws {
    let mac = FakeMac()
    let model = await model(mac, showing: .uninstall)
    _ = model.handle(.down)
    _ = model.handle(.enter)
    XCTAssertEqual(mac.terminal, [])
    try confirm(model)
    XCTAssertEqual(mac.terminal, [["uninstall", "vlc"]])
    XCTAssertEqual(mac.trashed, [])
  }

  func testAnalyzeOpensGoesBackAndKeepsSizesRightAfterTrashing() async throws {
    let mac = FakeMac()
    let model = await model(mac, showing: .analyze)
    XCTAssertEqual(model.selected?.title, "Home")
    _ = model.handle(.trash)
    XCTAssertNil(model.confirmation, "Starting places can't be trashed")
    _ = model.handle(.enter)
    await model.waitForLoad()
    _ = model.handle(.right)
    await model.waitForLoad()
    XCTAssertEqual(model.folders.count, 2)
    XCTAssertEqual(model.selected?.title, "old")
    _ = model.handle(.trash)
    try confirm(model)
    await model.waitForOperation()
    XCTAssertEqual(mac.trashed, [NSHomeDirectory() + "/Projects/old"])
    XCTAssertEqual(model.page.rows.map(\.title), ["new"])
    let runs = mac.commands.count
    _ = model.handle(.left)
    XCTAssertEqual(mac.commands.count, runs, "Going back doesn't measure again")
    XCTAssertEqual(model.selected?.title, "Projects")
    XCTAssertEqual(model.selected?.bytes, 1000)
    XCTAssertTrue(model.handle(.escape))
    XCTAssertEqual(model.folders, [])
    XCTAssertFalse(model.handle(.escape), "Then Escape closes the window")
  }

  func testTrashAllLeavesCloudFoldersOut() async {
    let model = await model(FakeMac(), showing: .purge)
    _ = model.handle(.trashAll)
    guard case .trash(let rows) = model.confirmation?.operation else { return XCTFail("No question") }
    XCTAssertEqual(rows.map(\.isCloud), [false])
    XCTAssertTrue(model.handle(.escape))
    _ = model.handle(.down)
    _ = model.handle(.trash)
    XCTAssertTrue(model.confirmation?.message.contains("cloud storage") ?? false)
  }

  func testOpeningUpdateChangesNothing() async {
    let mac = FakeMac()
    let model = await model(mac, showing: .update)
    XCTAssertEqual(model.version, "1.77.0")
    XCTAssertEqual(mac.commands, [["--version"]])
  }

  func testMissingMoleAndFailuresAreShown() async {
    let mac = FakeMac()
    mac.isInstalled = false
    let model = await model(mac, showing: .clean)
    XCTAssertFalse(model.isInstalled)
    mac.isInstalled = true
    mac.answer("clean --dry-run", MoleOutput(exitCode: 1, output: "", errors: "disk trouble\n"))
    model.refresh()
    await model.waitForLoad()
    XCTAssertTrue(model.isInstalled)
    XCTAssertEqual(model.page.phase, .failed("disk trouble"))
  }

  func testMissingMoleIsInstalledWithHomebrewOnReturnThenTheToolLoads() async {
    let mac = FakeMac()
    mac.isInstalled = false
    let model = MoleWindowModel(services: mac.services)
    model.show(.clean)
    model.start()
    await model.waitForLoad()
    XCTAssertEqual(mac.commands, [], "Nothing is installed without asking")

    mac.installs = false
    _ = model.handle(.enter)
    await model.waitForOperation()
    XCTAssertFalse(model.isInstalled)
    XCTAssertEqual(model.page.message, "No network")

    mac.installs = true
    _ = model.handle(.enter)
    await model.waitForOperation()
    await model.waitForLoad()
    XCTAssertTrue(model.isInstalled)
    XCTAssertEqual(
      mac.commands, [["brew", "install", "mole"], ["brew", "install", "mole"], ["clean", "--dry-run"]])
    XCTAssertEqual(model.page.phase, .ready)
    model.stop()
  }

  func testWithoutHomebrewMolesInstallerOpensInTerminal() async {
    let mac = FakeMac()
    mac.isInstalled = false
    mac.homebrew = nil
    let model = await model(mac, showing: .clean)
    _ = model.handle(.enter)
    XCTAssertEqual(mac.commands, [])
    XCTAssertEqual(mac.terminal, [Array(MoleInstaller.script.dropFirst())])
    XCTAssertNil(model.busy)
  }

  func testSearchSelectsTheFirstMatchAndEscapeClearsItFirst() async {
    let model = await model(FakeMac(), showing: .uninstall)
    model.query = "whats"
    XCTAssertEqual(model.selected?.title, "WhatsApp")
    XCTAssertTrue(model.handle(.escape))
    XCTAssertEqual(model.query, "")
    XCTAssertFalse(model.handle(.escape))
  }

  func testKeys() {
    XCTAssertEqual(MoleKey(keyCode: 36, flags: [], character: "\r"), .enter)
    XCTAssertEqual(MoleKey(keyCode: 36, flags: .command, character: "\r"), .reveal)
    XCTAssertEqual(MoleKey(keyCode: 51, flags: .command, character: nil), .trash)
    XCTAssertEqual(MoleKey(keyCode: 51, flags: [.command, .shift], character: nil), .trashAll)
    XCTAssertEqual(MoleKey(keyCode: 21, flags: .command, character: "4"), .tool(4))
    XCTAssertNil(MoleKey(keyCode: 51, flags: [], character: nil))
    XCTAssertNil(MoleKey(keyCode: 29, flags: .command, character: "0"))
  }
}

/// Captured from Mole 1.77.0 and 1.78.0 and shortened. The [cloud] purge line follows its source.
private enum Fixtures {
  static let clean = """

    Clean Your Mac

    Dry Run Mode, Preview only, no deletions

    ◎ System caches need sudo, run sudo -v && mo clean --dry-run for full preview

    ⚙ Apple Silicon | Free space: 25.62GB
    ⚙ Whitelist: 29 core patterns active

    ➤ User essentials
      ○ User app cache · 29 items, 288.3MB dry

    ➤ Cloud & Office
      ✓ Nothing to clean

    ➤ Developer tools
      ○ npm cache · would clean
      ○ Python bytecode cache · ImageSpace · 2 dirs, 295KB dry
      ◎ Simulator caches · skipped (process state unknown)
      ○ Obsolete VS Code extension · 85.0MB dry
      ○ Obsolete VS Code extension · 6.0MB dry
      ○ Homebrew cleanup · would free 20MB
        mole 1.74.0 · 11.9MB

    ➤ Large files
      ⊙ Compiled model cache (python) · 1.41GB · ~/Library/Caches/python/com.apple.e5rt.e5bundlecache


    ======================================================================
    Dry run complete - no changes made
    Potential space: 4.40GB · 309 items
    Detailed file list: /Users/me/.config/mole/clean-list.txt
    Skipped in this preview · Brave, bun, Visual Studio Code
    ======================================================================
    """

  static let cleaned = """
    ======================================================================
    Cleanup complete
    Removed: 4.12GB · 300 items
    Free space: 29.6GB
    ======================================================================
    """

  static let optimize = """

    Optimize
    ○ DRY RUN MODE, No files will be modified

    ⚙ System  12/16 GB RAM | 179/228 GB Disk | Uptime 1d
    ◎ Memory is tight · Brave Browser ×17 1.66GB

    Performance diagnosis
      ◎ Likely bottleneck: Spotlight indexing · ~151.8% CPU
      ⊙ Metadata indexing or import work is consuming CPU.

    ➤ Finder Cache Refresh
      ○ QuickLook thumbnails refreshed
      ○ Icon services cache rebuilt

    ➤ Database Optimization
      ◎ Close these apps before database optimization: Messages

    ======================================================================
    Dry Run Complete, No Changes Made
    Would apply 1 optimizations
    13 unchanged | 4 skipped | 1 unavailable
    Run without --dry-run to apply these changes
    ======================================================================
    """

  static let apps = """
    [
      {"name": "VLC", "bundle_id": "org.videolan.vlc", "source": "Homebrew", "uninstall_name": "vlc", "path": "/Applications/VLC.app", "size": "--"},
      {"name": "\u{200E}WhatsApp", "bundle_id": "net.whatsapp.WhatsApp", "source": "App", "uninstall_name": "\u{200E}WhatsApp", "path": "/Applications/WhatsApp.app", "size": "--"},
      {"name": "Milkshake", "bundle_id": "com.milkshake.player.Milkshake", "source": "App", "uninstall_name": "Milkshake", "path": "/Applications/Milkshake.app", "size": "19.8MB"}
    ]
    """

  static let uninstall = """
    ○ DRY RUN MODE, No app files or settings will be modified

    \u{1B}[2J\u{1B}[H◎ Matched 1 app(s):
    1. Milkshake         19.8MB  |  Last: 3m ago


    Files to be removed:
    ◎ Milkshake · 20.2MB
      ✓ /Applications/Milkshake.app · 19.8MB
      ◎ System: /Library/LaunchDaemons/com.milkshake.plist · 4KB

    Personal data to remove:
      ✓ ~/Library/Containers/com.milkshake.player.Milkshake · 336KB
      ✓ ~/Library/Application Scripts/com.milkshake.player.Milkshake

    Personal data kept:
      ⊙ ~/Documents/Milkshake


    Dry run complete; the list above is the plan and no apps were removed.
    """

  static let purge = """
    ○ DRY RUN MODE, No project artifacts will be removed

    Purge Project Artifacts

    ✓ [DRY RUN] ~/Projects/site/node_modules, 120.0MB
    ✓ [DRY RUN] [cloud] ~/Library/CloudStorage/Box/app, old/dist, 5.0MB
    """

  static var home: String {
    """
    {"scan_status": "partial", "path": "\(NSHomeDirectory())", "overview": false, "entries": [
      {"scan_status": "complete", "name": "notes.txt", "path": "\(NSHomeDirectory())/notes.txt", "size": 10, "is_dir": false},
      {"scan_status": "partial", "name": "Projects", "path": "\(NSHomeDirectory())/Projects", "size": 5000, "is_dir": true}
    ], "total_size": 5010}
    """
  }

  static var projects: String {
    """
    {"scan_status": "complete", "entries": [
      {"name": "new", "path": "\(NSHomeDirectory())/Projects/new", "size": 1000, "is_dir": true},
      {"name": "old", "path": "\(NSHomeDirectory())/Projects/old", "size": 4000, "is_dir": true}
    ], "total_size": 5000}
    """
  }

  static let status = """
    {"health_score": 82, "health_score_msg": "Good: Memory Pressure", "uptime": "21h 22m", "procs": 649,
     "hardware": {"model": "MacBook Air", "cpu_model": "Apple M4", "total_ram": "16.0 GB", "os_version": "macOS 27.2.1"},
     "cpu": {"usage": 27.9, "per_core": [49.3, 0], "load1": 2.4, "p_core_count": 4},
     "memory": {"used": 13553778688, "total": 17179869184, "used_percent": 78.9, "swap_used": 0, "pressure": "warn"},
     "disks": [{"mount": "/", "used": 216575059699, "total": 245107195904, "used_percent": 88.4, "fstype": "apfs"}],
     "network": [{"name": "en3", "ip": ""}, {"name": "en0", "rx_rate_mbs": 0.5, "tx_rate_mbs": 0, "ip": "192.168.1.2"}],
     "batteries": null, "sensors": null,
     "top_processes": [{"pid": 1, "name": "WindowServer", "cpu": 38.3, "memory": 0.5}]}
    """
}
