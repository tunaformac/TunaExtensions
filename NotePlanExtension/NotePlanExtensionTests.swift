import AppKit
import Foundation
import TunaKit
import XCTest

@testable import TunaNotePlan

/// Answers captured from NotePlan 3.22.1 (Setapp build) in a test VM, trimmed to a few entries.
private enum Fixture {
  static func text(_ name: String) throws -> String {
    let bundle = Bundle(for: NotePlanExtensionTests.self)
    let url = try XCTUnwrap(
      bundle.resourceURL?.appendingPathComponent("NotePlanFixtures/\(name)"), "fixture \(name)")
    return try String(contentsOf: url, encoding: .utf8)
  }

  /// What `NotePlanProvider.script` returns: notes, the record separator, folders.
  static func notesAnswer() throws -> String {
    try text("listNotes.json") + NotePlanProvider.recordSeparator + text("listNotesFolders.json")
  }
}

/// Records the scripts the provider runs, and answers them.
private final class ScriptRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var scripts: [String] = []
  var answer: @Sendable (String) throws -> String

  init(answer: @escaping @Sendable (String) throws -> String) { self.answer = answer }

  var runCount: Int { lock.withLock { scripts.count } }
  var lastScript: String? { lock.withLock { scripts.last } }

  func run(_ script: String) throws -> String {
    lock.withLock { scripts.append(script) }
    return try answer(script)
  }
}

@MainActor
final class NotePlanExtensionTests: XCTestCase {
  private var cacheDirectory: URL!

  override func setUp() async throws {
    cacheDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("NotePlanExtensionTests-\(UUID().uuidString)")
    NotePlanProvider.cacheDirectoryOverride = cacheDirectory
    NotePlanProvider.runOverride = { _ in
      XCTFail("Unexpected Apple Event")
      return ""
    }
    NotePlanProvider.runningBundleIdentifierOverride = { nil }
  }

  override func tearDown() async throws {
    NotePlanProvider.cacheDirectoryOverride = nil
    NotePlanProvider.runOverride = nil
    NotePlanProvider.runningBundleIdentifierOverride = nil
    try? FileManager.default.removeItem(at: cacheDirectory)
  }

  private func install(_ recorder: ScriptRecorder, running: String? = "co.noteplan.NotePlan3") {
    NotePlanProvider.runOverride = { try recorder.run($0) }
    NotePlanProvider.runningBundleIdentifierOverride = { running }
  }

  // MARK: Declaration

  private func declaration() throws -> ExtensionDeclaration {
    let bundle = Bundle(for: NotePlanExtension.self)
    return try XCTUnwrap(try NotePlanExtension(bundle: bundle).declaration)
  }

  func testDeclarationIsValidAndIDsResolve() throws {
    let declaration = try declaration()
    try declaration.validate()
    XCTAssertEqual(declaration.compatibility?.minTuna, "0.96")
    XCTAssertEqual(declaration.compatibility?.minTunaKit, "1.22.0")

    let catalogIDs = declaration.catalogs.map(\.id)
    let actionCatalogIDs = declaration.actionCatalogs.map(\.id)
    XCTAssertEqual(catalogIDs, ["noteplan", "noteplan.destinations", "noteplan.plugins"])
    XCTAssertEqual(actionCatalogIDs, ["noteplan.actions"])
    XCTAssertEqual(Set(catalogIDs + actionCatalogIDs).count, catalogIDs.count + actionCatalogIDs.count)

    let actions = NotePlanActionsCatalog(
      definition: ActionCatalogDefinition(identifier: "noteplan.actions", name: "Actions")
    ).actions
    let actionIDs = actions.map(\.id)
    XCTAssertEqual(Set(actionIDs).count, actionIDs.count, "action IDs are unique")

    let typeIDs = Set(declaration.typeRegistrations.map(\.typeID))
    XCTAssertEqual(typeIDs, [.notePlanNote, .notePlanFolder, .notePlanPluginCommand])
    for ranking in declaration.defaultActionRankings {
      XCTAssertTrue(typeIDs.contains(ranking.typeID))
      for reference in ranking.actions {
        XCTAssertTrue(actionCatalogIDs.contains(reference.catalogIdentifier))
        XCTAssertTrue(actionIDs.contains(reference.actionID), reference.actionID)
      }
    }
    for enrichment in declaration.appBrowseEnrichments {
      XCTAssertEqual(enrichment.bundleIdentifiers, NotePlanProvider.bundleIdentifiers)
      for entry in enrichment.entries {
        XCTAssertTrue(catalogIDs.contains(entry.catalogIdentifier))
      }
    }
    for enrichment in declaration.appActionEnrichments {
      XCTAssertEqual(enrichment.bundleIdentifiers, NotePlanProvider.bundleIdentifiers)
      XCTAssertEqual(enrichment.catalogIdentifiers, actionCatalogIDs)
    }
    XCTAssertEqual(
      NotePlanProvider.bundleIdentifiers, ["co.noteplan.NotePlan3", "co.noteplan.NotePlan-setapp"])
  }

  func testPluginCommandsStartOutsideGlobalSearch() throws {
    let scopes = Dictionary(
      uniqueKeysWithValues: try declaration().catalogs.map { ($0.id, $0.initialGlobalScope) })
    XCTAssertEqual(scopes["noteplan"], .all)
    XCTAssertEqual(scopes["noteplan.destinations"], .all)
    XCTAssertEqual(scopes["noteplan.plugins"], CatalogInitialGlobalScope.none)
  }

  // MARK: Parsing

  func testParsesCapturedNoteAnswerAndDropsTrash() throws {
    let snapshot = try NotePlanProvider.parse(Fixture.notesAnswer())
    XCTAssertEqual(snapshot.notes.count, 6)
    XCTAssertFalse(snapshot.notes.contains { $0.filename.hasPrefix("@Trash") })
    XCTAssertFalse(snapshot.folders.contains { $0.filename.hasPrefix("@Trash") })
    XCTAssertEqual(snapshot.folders.count, 4)

    let meeting = try XCTUnwrap(snapshot.notes.first { $0.filename == "Work/Meeting Notes.txt" })
    XCTAssertEqual(meeting.title, "Meeting Notes")
    XCTAssertEqual(meeting.folder, "Work")
    XCTAssertNotNil(meeting.modifiedAt)

    let emoji = try XCTUnwrap(snapshot.notes.first { $0.title == "Emoji folder note 1" })
    XCTAssertEqual(NotePlanNoteItem(record: emoji).folderName, "-✴️ ℹ️ ECC › 🌀 1CC › 1CC CE")
  }

  func testParsesEdgeCases() throws {
    let notes = """
      [{"title":"","filename":"Projects/untitled-1.md","folder":"Projects"},
       {"title":"Shared plan","filename":"%%NotePlanCloud%%/0f1e2d3c/Projects/Plan.md",
        "folder":"%%NotePlanCloud%%/0f1e2d3c/Projects","modifiedAt":"2026-11-30T10:00:00Z"}]
      """
    let snapshot = try NotePlanProvider.parse(notes + NotePlanProvider.recordSeparator + "[]")
    let untitled = NotePlanNoteItem(record: snapshot.notes[0])
    XCTAssertEqual(untitled.title, "untitled-1", "empty title falls back to the file name")
    XCTAssertNil(untitled.modifiedAt)
    XCTAssertEqual(NotePlanNoteItem(record: snapshot.notes[1]).folderName, "Space › Projects")
  }

  func testRejectsMalformedAnswers() {
    for answer in ["", "[]", "not json\u{1E}[]", "[{\"title\":1}]\u{1E}[]"] {
      XCTAssertThrowsError(try NotePlanProvider.parse(answer)) { error in
        XCTAssertEqual(error as? NotePlanProviderError, .failed("NotePlan returned an unexpected answer."))
      }
    }
    XCTAssertThrowsError(try NotePlanPluginProvider.parse("{"))
  }

  func testParsesCapturedPluginAnswer() throws {
    let commands = try NotePlanPluginProvider.parse(Fixture.text("listInstalledPlugins.json"))
    XCTAssertEqual(
      commands.map { "\($0.pluginName) / \($0.name)" },
      [
        "HTML Test Pure / HTML Test Pure",
        "📅 Date Automations / date",
        "📅 Date Automations / iso",
        "📅 Date Automations / ldn",
      ],
      "hidden plugins and hidden commands are left out; sorted by plugin, then command")
    XCTAssertEqual(commands[1].pluginID, "dwertheimer.DateAutomations")
  }

  func testSkipsDisabledPlugins() throws {
    let answer = """
      [{"id":"a.on","name":"On","commands":[{"name":"run"}]},
       {"id":"a.off","name":"Off","isEnabled":false,"commands":[{"name":"run"}]},
       {"id":"a.blank","name":"Blank","commands":[{"name":"  "}]}]
      """
    XCTAssertEqual(try NotePlanPluginProvider.parse(answer).map(\.pluginID), ["a.on"])
  }

  // MARK: Scripts and errors

  func testScriptsNeverLaunchNotePlanAndTimeOut() {
    for script in [
      NotePlanProvider.script(bundleIdentifier: "co.noteplan.NotePlan3"),
      NotePlanPluginProvider.script(bundleIdentifier: "co.noteplan.NotePlan3"),
    ] {
      let running = script.range(of: "if application id \"co.noteplan.NotePlan3\" is running then")
      let tell = script.range(of: "tell application id")
      XCTAssertNotNil(running)
      XCTAssertLessThan(running!.lowerBound, tell!.lowerBound, "the running check comes first")
      XCTAssertTrue(script.contains("with timeout of 10 seconds"))
      XCTAssertTrue(script.contains("return \"\(NotePlanProvider.notRunningMarker)\""))
    }
  }

  func testMapsScriptFailures() throws {
    XCTAssertEqual(
      NotePlanProvider.error(forScriptFailure: try Fixture.text("unknownCommandError.txt")),
      .outdatedNotePlan)
    XCTAssertEqual(
      NotePlanProvider.error(
        forScriptFailure: "execution error: Not authorized to send Apple events to NotePlan. (-1743)"),
      .automationDenied)
    XCTAssertEqual(
      NotePlanProvider.error(forScriptFailure: "execution error: NotePlan got an error: AppleEvent timed out. (-1712)"),
      .timedOut)
    XCTAssertEqual(NotePlanProvider.error(forScriptFailure: "boom"), .failed("boom"))
    XCTAssertTrue(NotePlanProviderError.outdatedNotePlan.title.contains("3.20.2"))
  }

  // MARK: Cache

  func testNotRunningWithoutCacheRunsNoScript() {
    let recorder = ScriptRecorder { _ in "" }
    install(recorder, running: nil)
    XCTAssertEqual(NotePlanProvider.loadSnapshot(), .failure(.notRunning))
    XCTAssertEqual(NotePlanPluginProvider.loadCommands(), .failure(.notRunning))
    XCTAssertEqual(recorder.runCount, 0)
  }

  func testNotRunningServesCacheAndRunsNoScript() throws {
    let cached = try NotePlanProvider.parse(Fixture.notesAnswer())
    NotePlanProvider.writeCache(cached, to: NotePlanProvider.cacheURL(named: "notes.json"))
    let recorder = ScriptRecorder { _ in "" }
    install(recorder, running: nil)
    XCTAssertEqual(NotePlanProvider.loadSnapshot(), .success(cached))
    XCTAssertEqual(recorder.runCount, 0)
  }

  func testQuitBetweenCheckAndScriptIsNotRunning() {
    let recorder = ScriptRecorder { _ in NotePlanProvider.notRunningMarker }
    install(recorder)
    XCTAssertEqual(NotePlanProvider.loadSnapshot(), .failure(.notRunning))
    XCTAssertEqual(recorder.runCount, 1)
  }

  func testAnswerIsCachedAndEmptyAnswerKeepsCache() throws {
    let answer = try Fixture.notesAnswer()
    let recorder = ScriptRecorder { _ in answer }
    install(recorder)
    let first = try NotePlanProvider.loadSnapshot().get()
    XCTAssertEqual(first.notes.count, 6)
    XCTAssertTrue(recorder.lastScript?.contains("listNotes of type \"folders\"") == true)

    recorder.answer = { _ in "[]" + NotePlanProvider.recordSeparator + "[]" }
    XCTAssertEqual(NotePlanProvider.loadSnapshot(), .success(first), "a loading NotePlan keeps the last list")
  }

  func testFailureFallsBackToCacheButAutomationDenialDoesNot() throws {
    let answer = try Fixture.notesAnswer()
    let recorder = ScriptRecorder { _ in answer }
    install(recorder)
    let cached = try NotePlanProvider.loadSnapshot().get()

    recorder.answer = { _ in throw NotePlanProviderError.timedOut }
    XCTAssertEqual(NotePlanProvider.loadSnapshot(), .success(cached))

    recorder.answer = { _ in throw NotePlanProviderError.automationDenied }
    XCTAssertEqual(NotePlanProvider.loadSnapshot(), .failure(.automationDenied))
  }

  func testCacheLivesInTheExtensionsFolder() {
    NotePlanProvider.cacheDirectoryOverride = nil
    defer { NotePlanProvider.cacheDirectoryOverride = cacheDirectory }
    let url = NotePlanProvider.cacheURL(named: "notes.json")
    XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "com.brnbw.tuna.plugins.noteplan")
    XCTAssertTrue(
      url.path.hasPrefix(RuntimeEnvironment.cachesDirectory().path),
      "Tuna's caches directory, which is temporary under XCTest")
  }

  // MARK: Catalogs

  private func scan(_ catalog: NotePlanSourceCatalog) async -> [CatalogItem] {
    await catalog.scan()
    return catalog.objects
  }

  func testCatalogsShowWhyTheyAreEmpty() async throws {
    install(ScriptRecorder { _ in "" }, running: nil)
    let notes = await scan(
      NotePlanCatalog(definition: CatalogDefinition(identifier: "noteplan", name: "Notes", enabledByDefault: true, settings: [])))
    XCTAssertEqual(notes.count, 1)
    XCTAssertTrue(notes[0] is CatalogMessageItem)
    XCTAssertEqual(notes[0].title, "Open NotePlan to load your notes")

    let plugins = await scan(
      NotePlanPluginsCatalog(
        definition: CatalogDefinition(identifier: "noteplan.plugins", name: "Plugins", enabledByDefault: true, settings: [])))
    XCTAssertEqual(plugins.first?.title, "Open NotePlan to load your plugin commands")

    install(ScriptRecorder { _ in "[]" + NotePlanProvider.recordSeparator + "[]" })
    let empty = await scan(
      NotePlanCatalog(definition: CatalogDefinition(identifier: "noteplan", name: "Notes", enabledByDefault: true, settings: [])))
    XCTAssertEqual(empty.first?.title, "No notes from NotePlan")
  }

  func testCatalogListsNotesAndFolders() async throws {
    let answer = try Fixture.notesAnswer()
    install(ScriptRecorder { _ in answer })
    let items = await scan(
      NotePlanCatalog(definition: CatalogDefinition(identifier: "noteplan", name: "Notes", enabledByDefault: true, settings: [])))
    XCTAssertEqual(items.filter { $0 is NotePlanNoteItem }.count, 6)
    XCTAssertEqual(items.filter { $0 is NotePlanFolderItem }.count, 4)
  }

  // MARK: Refresh

  func testRescansWhenNotePlanLaunchesOrIsLeft() async {
    let center = NotificationCenter()
    var fired = 0
    let observer = NotePlanAppObserver(
      center: center, launchDelay: .zero, deactivationDelay: .zero,
      bundleIdentifierOf: { $0.userInfo?["bundleIdentifier"] as? String },
      handler: { fired += 1 })

    for (name, bundleIdentifier) in [
      (NSWorkspace.didLaunchApplicationNotification, "co.noteplan.NotePlan3"),
      (NSWorkspace.didLaunchApplicationNotification, "co.noteplan.NotePlan-setapp"),
      (NSWorkspace.didDeactivateApplicationNotification, "co.noteplan.NotePlan3"),
    ] {
      let before = fired
      center.post(name: name, object: nil, userInfo: ["bundleIdentifier": bundleIdentifier])
      try? await Task.sleep(for: .milliseconds(100))
      XCTAssertEqual(fired, before + 1, "\(name.rawValue) for \(bundleIdentifier)")
    }

    center.post(
      name: NSWorkspace.didLaunchApplicationNotification, object: nil,
      userInfo: ["bundleIdentifier": "com.apple.Notes"])
    try? await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(fired, 3, "other apps don't rescan")
    withExtendedLifetime(observer) {}
  }

  func testCatalogsAskTunaToRescan() async {
    let center = NotificationCenter()
    var rescans = 0
    let catalog = NotePlanCatalog(
      definition: CatalogDefinition(identifier: "noteplan", name: "Notes", enabledByDefault: true, settings: []))
    catalog.rescanHandler = { rescans += 1 }
    let observer = NotePlanAppObserver(
      center: center, launchDelay: .zero, deactivationDelay: .zero,
      bundleIdentifierOf: { $0.userInfo?["bundleIdentifier"] as? String },
      handler: { [weak catalog] in catalog?.rescanHandler?() })
    center.post(
      name: NSWorkspace.didDeactivateApplicationNotification, object: nil,
      userInfo: ["bundleIdentifier": "co.noteplan.NotePlan3"])
    try? await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(rescans, 1)
    XCTAssertTrue((catalog as Any) is RescanSchedulingCatalog)
    XCTAssertTrue((NotePlanPluginsCatalog(
      definition: CatalogDefinition(identifier: "p", name: "P", enabledByDefault: true, settings: [])) as Any)
      is RescanSchedulingCatalog)
    withExtendedLifetime(observer) {}
  }

  // MARK: URLs

  private static let hostile =
    "x&fileName=evil.md&mode=prepend#frag + = ? é 😀 / %%NotePlanCloud%%/a\r\nsecond line"

  private func query(_ url: URL?) throws -> [String: String] {
    let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(url), resolvingAgainstBaseURL: false))
    XCTAssertEqual(components.scheme, "noteplan")
    XCTAssertEqual(components.host, "x-callback-url")
    let items = try XCTUnwrap(components.queryItems)
    XCTAssertEqual(Set(items.map(\.name)).count, items.count, "no parameter appears twice")
    return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
  }

  func testURLsCarryHostileTextUnchanged() throws {
    let hostile = Self.hostile
    let file = NotePlanReference.file(hostile)

    let open = try query(NotePlanURLBuilder.openURL(for: file, style: .splitView))
    XCTAssertEqual(open, ["fileName": hostile, "splitView": "yes"])
    XCTAssertEqual(try query(NotePlanURLBuilder.openURL(for: file, style: .newWindow))["subWindow"], "yes")

    let add = try query(NotePlanURLBuilder.addTextURL(text: hostile, to: file))
    XCTAssertEqual(add, ["fileName": hostile, "text": hostile, "mode": "append", "openNote": "no"])

    XCTAssertEqual(try query(NotePlanURLBuilder.searchURL(query: hostile)), ["text": hostile])

    let plugin = try query(NotePlanURLBuilder.runPluginURL(pluginID: hostile, command: hostile))
    XCTAssertEqual(plugin, ["pluginID": hostile, "command": hostile])
    XCTAssertTrue(NotePlanURLBuilder.runPluginURL(pluginID: hostile, command: "")?.absoluteString.contains("runPlugin") != true)

    let today = try query(NotePlanURLBuilder.addTextURL(text: "a", to: .calendar(.today)))
    XCTAssertEqual(today["noteDate"], "today")
  }

  func testNewNoteSplitsTitleAndBody() throws {
    let note = try query(NotePlanURLBuilder.addNoteURL(text: "  Title &x=1 \nBody\nmore  "))
    XCTAssertEqual(note, ["noteTitle": "Title &x=1", "text": "Body\nmore", "openNote": "yes"])
    XCTAssertEqual(try query(NotePlanURLBuilder.addNoteURL(text: "Only")), ["noteTitle": "Only", "openNote": "yes"])
    XCTAssertNil(NotePlanURLBuilder.addNoteURL(text: " \n "))
  }

  func testTaskLines() {
    XCTAssertEqual(NotePlanURLBuilder.taskLine(" a \n\n b"), "- [ ] a\n- [ ] b")
    XCTAssertNil(NotePlanURLBuilder.taskLine("\n"))
  }

  func testCalendarNoteDatesAtYearBoundary() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
    let newYearsEve = try XCTUnwrap(
      calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 59)))
    let newYear = try XCTUnwrap(calendar.date(byAdding: .minute, value: 2, to: newYearsEve))

    let expected: [(NotePlanCalendarPeriod, String, String)] = [
      (.today, "today", "today"), (.tomorrow, "tomorrow", "tomorrow"),
      (.yesterday, "yesterday", "yesterday"), (.thisMonth, "2026-12", "2027-01"),
      (.thisQuarter, "2026-Q4", "2027-Q1"), (.thisYear, "2026", "2027"),
    ]
    for (period, before, after) in expected {
      XCTAssertEqual(period.noteDate(now: newYearsEve, calendar: calendar), before)
      XCTAssertEqual(period.noteDate(now: newYear, calendar: calendar), after)
    }
  }

  // MARK: Identity

  func testItemIDsAreUniqueAndStable() throws {
    func items() throws -> [CatalogItem] {
      let snapshot = try NotePlanProvider.parse(Fixture.notesAnswer())
      let commands = try NotePlanPluginProvider.parse(Fixture.text("listInstalledPlugins.json"))
      return NotePlanCatalog.items(from: snapshot)
        + commands.map(NotePlanPluginCommandItem.init(record:))
        + NotePlanCalendarPeriod.allCases.map(NotePlanCalendarItem.init(period:))
    }
    let first = try items().map(\.id)
    XCTAssertEqual(Set(first).count, first.count)
    XCTAssertEqual(try items().map(\.id), first)
    XCTAssertTrue(first.contains("noteplan.note.Work/Meeting Notes.txt"))
    XCTAssertTrue(first.contains("noteplan.plugin.dwertheimer.DateAutomations.date"))
  }

  // MARK: Action grammar

  private func action(_ id: String) throws -> PredicateAwareAction {
    let catalog = NotePlanActionsCatalog(
      definition: ActionCatalogDefinition(identifier: "noteplan.actions", name: "Actions"))
    return try XCTUnwrap(catalog.actions.first { $0.id == id } as? PredicateAwareAction, id)
  }

  /// A minimal app bundle in a temporary folder, so the app-subject predicates run anywhere.
  private func app(bundleIdentifier: String) throws -> CatalogEntity {
    let url = cacheDirectory.appendingPathComponent("\(bundleIdentifier).app")
    let contents = url.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let plist: [String: Any] = [
      "CFBundleIdentifier": bundleIdentifier, "CFBundlePackageType": "APPL", "CFBundleName": "App",
    ]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
      .write(to: contents.appendingPathComponent("Info.plist"))
    let entity = CatalogEntity(id: url.path, title: "App", path: url.path)
    entity.typeID = .application
    return entity
  }

  func testActionsAcceptTheRightSubjectsAndTargets() throws {
    let snapshot = try NotePlanProvider.parse(Fixture.notesAnswer())
    let note = NotePlanNoteItem(record: snapshot.notes[0])
    let folder = NotePlanFolderItem(record: snapshot.folders[0])
    let today = NotePlanCalendarItem(period: .today)
    let command = NotePlanPluginCommandItem(
      record: try NotePlanPluginProvider.parse(Fixture.text("listInstalledPlugins.json"))[0])
    let text = TextSnippetItem(text: "Buy milk")
    let blank = TextSnippetItem(text: "  ")

    let open = try action("open-in-noteplan")
    for subject in [note, folder, today] as [CatalogItem] {
      XCTAssertEqual(open.subjectPredicate?(subject), true)
    }
    XCTAssertEqual(open.subjectPredicate?(text), false)
    XCTAssertEqual(open.subjectPredicate?(command), false)

    let run = try action("run-plugin-command")
    XCTAssertEqual(run.subjectPredicate?(command), true)
    XCTAssertEqual(run.subjectPredicate?(note), false)

    let append = try action("append-text")
    XCTAssertEqual(append.targetRequirement, .required)
    XCTAssertEqual(append.subjectPredicate?(note), true)
    XCTAssertEqual(append.targetPredicate?(text), true)
    XCTAssertEqual(append.targetPredicate?(blank), false)

    let appendToNote = try action("append-to-note")
    XCTAssertEqual(appendToNote.subjectPredicate?(text), true)
    XCTAssertEqual(appendToNote.subjectPredicate?(blank), false)
    XCTAssertEqual(appendToNote.targetPredicate?(note), true)
    XCTAssertEqual(appendToNote.targetPredicate?(text), false)

    for id in ["add-to-today", "add-task-to-today", "create-note", "search-noteplan"] {
      XCTAssertEqual(try action(id).subjectPredicate?(text), true, id)
      XCTAssertEqual(try action(id).subjectPredicate?(blank), false, id)
      XCTAssertEqual(try action(id).subjectPredicate?(note), false, id)
    }

    let notePlan = try app(bundleIdentifier: "co.noteplan.NotePlan3")
    let setapp = try app(bundleIdentifier: "co.noteplan.NotePlan-setapp")
    let other = try app(bundleIdentifier: "com.apple.Notes")
    for id in ["search", "create-note.from-app", "add-to-today.from-app", "add-task-to-today.from-app"] {
      let action = try action(id)
      XCTAssertEqual(action.subjectPredicate?(notePlan), true, id)
      XCTAssertEqual(action.subjectPredicate?(setapp), true, id)
      XCTAssertEqual(action.subjectPredicate?(other), false, id)
      XCTAssertEqual(action.targetPredicate?(text), true, id)
      XCTAssertEqual(action.targetPredicate?(blank), false, id)
    }
  }
}
