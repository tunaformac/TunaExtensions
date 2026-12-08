import Foundation
import TunaKit
import XCTest

@testable import TunaVikunja

@MainActor
final class VikunjaExtensionTests: XCTestCase {
  // MARK: Declaration

  func testDeclarationDeclaresStableIdentifiers() throws {
    let bundle = Bundle(for: VikunjaExtension.self)
    let ext = try VikunjaExtension(bundle: bundle)
    let declaration = try XCTUnwrap(ext.declaration)

    XCTAssertEqual(declaration.catalogs.map(\.id), ["vikunja", "vikunja.projects"])
    XCTAssertEqual(declaration.actionCatalogs.map(\.id), ["vikunja.actions"])
    XCTAssertEqual(declaration.catalogs[0].presentation, .liveSearch)
    XCTAssertEqual(declaration.catalogs[1].presentation, .source)
    XCTAssertEqual(declaration.catalogs.map(\.initialGlobalScope), [.none, .none])
    XCTAssertEqual(declaration.compatibility?.minTuna, "0.96")
    XCTAssertEqual(declaration.compatibility?.minTunaKit, "1.22.0")
    XCTAssertEqual(declaration.settings.map(\.key), ["DefaultProject"])
    XCTAssertEqual(
      Set(declaration.typeRegistrations.map(\.typeID)), [.vikunjaTask, .vikunjaProject])
    XCTAssertTrue(declaration.typeRegistrations.allSatisfy { $0.inheritsFrom == [.entity] })
    // Permanent once released: rankings and hotkeys are keyed by these strings.
    XCTAssertEqual(TypeID.vikunjaTask, TypeID("com.tuna.type.vikunja-task"))
    XCTAssertEqual(TypeID.vikunjaProject, TypeID("com.tuna.type.vikunja-project"))
    XCTAssertEqual(declaration.defaultActionRankings.map(\.typeID), [.vikunjaTask, .vikunjaProject])
    XCTAssertEqual(ext.connectionDefinitions.map(\.providerIdentifier), ["vikunja"])
    XCTAssertTrue(ext.connectionDefinitions[0].supportsBaseURL)
    XCTAssertEqual(ext.connectionDefinitions[0].kind, .secret)
  }

  // MARK: Server configuration

  func testServerConfigurationNormalizesBareHost() throws {
    let server = try VikunjaServerConfiguration(baseURLString: "tasks.example.com/")
    XCTAssertEqual(server.webBaseURL.absoluteString, "https://tasks.example.com")
    XCTAssertEqual(server.apiBaseURL.absoluteString, "https://tasks.example.com/api/v1")
    XCTAssertEqual(server.taskURL(id: 42).absoluteString, "https://tasks.example.com/tasks/42")
    XCTAssertEqual(server.projectURL(id: 3).absoluteString, "https://tasks.example.com/projects/3")
  }

  func testServerConfigurationStripsAPIPathAndSubpaths() throws {
    let server = try VikunjaServerConfiguration(baseURLString: "https://host.tld/vikunja/api/v1/")
    XCTAssertEqual(server.webBaseURL.absoluteString, "https://host.tld/vikunja")
    XCTAssertEqual(server.apiBaseURL.absoluteString, "https://host.tld/vikunja/api/v1")
  }

  func testServerConfigurationRejectsMissingOrInvalidURLs() {
    XCTAssertThrowsError(try VikunjaServerConfiguration(baseURLString: "   ")) { error in
      XCTAssertEqual(error as? VikunjaAPIError, .missingServerURL)
    }
    XCTAssertThrowsError(try VikunjaServerConfiguration(baseURLString: "ftp://host")) { error in
      XCTAssertEqual(error as? VikunjaAPIError, .invalidServerURL)
    }
  }

  func testServerConfigurationRefusesPlainHTTPExceptLoopback() throws {
    XCTAssertThrowsError(try VikunjaServerConfiguration(baseURLString: "http://tasks.example.com")) {
      error in
      XCTAssertEqual(error as? VikunjaAPIError, .insecureServerURL)
    }
    XCTAssertThrowsError(try VikunjaServerConfiguration(baseURLString: "HTTP://192.168.1.5:3456")) {
      error in
      XCTAssertEqual(error as? VikunjaAPIError, .insecureServerURL)
    }
    for local in [
      "http://localhost:3456", "http://127.0.0.1:3456", "http://127.8.9.10", "http://[::1]:3456",
      "http://[0:0:0:0:0:0:0:1]",
    ] {
      XCTAssertNoThrow(try VikunjaServerConfiguration(baseURLString: local), local)
    }
  }

  func testLoopbackExceptionRejectsHostnamesThatOnlyLookLocal() {
    let hostile = [
      "http://127.attacker.example", "http://127.0.0.1.attacker.example",
      "http://127.0.0.1.nip.io", "http://127.0.0.attacker", "http://127.1", "http://127.0.0.256",
      "http://127.0.0.1@attacker.example", "http://localhost.attacker.example",
      "http://localhost@attacker.example", "http://128.0.0.1", "http://[::2]",
      "http://[::ffff:10.0.0.1]", "http://0x7f.0.0.1", "http://2130706433",
      // Leading zeros are not address octets to the resolver, so these are DNS names.
      "http://127.0.0.08", "http://127.099.0.1", "http://127.0.0.01",
    ]
    for url in hostile {
      XCTAssertThrowsError(try VikunjaServerConfiguration(baseURLString: url), url) { error in
        XCTAssertEqual(error as? VikunjaAPIError, .insecureServerURL, url)
      }
    }
    XCTAssertFalse(VikunjaServerConfiguration.isLoopback(host: "127.attacker.example"))
    XCTAssertFalse(VikunjaServerConfiguration.isLoopback(host: ""))
    XCTAssertTrue(VikunjaServerConfiguration.isLoopback(host: "LOCALHOST"))
    XCTAssertTrue(VikunjaServerConfiguration.isLoopback(host: "[::1]"))
  }

  func testSameOriginComparesSchemeHostAndPort() throws {
    let origin = try XCTUnwrap(URL(string: "https://tasks.example.com/api/v1"))
    func same(_ other: String) -> Bool {
      VikunjaServerConfiguration.isSameOrigin(origin, URL(string: other)!)
    }
    XCTAssertTrue(same("https://tasks.example.com/api/v1/tasks/"))
    XCTAssertTrue(same("https://TASKS.example.com:443/login"))
    XCTAssertFalse(same("http://tasks.example.com/api/v1/tasks"))
    XCTAssertFalse(same("https://tasks.example.com:8443/api/v1/tasks"))
    XCTAssertFalse(same("https://tasks.example.com.attacker.example/"))
    XCTAssertFalse(same("https://attacker.example/"))
  }

  // MARK: Parsing

  func testParseTaskHandlesNullDatesLabelsAndPriority() throws {
    let json = """
      {"id": 97, "title": "Set up Darktable", "done": false, "due_date": "2026-07-31T09:00:00-07:00",
       "priority": 3, "project_id": 2, "identifier": "#1", "description": "",
       "labels": [{"id": 1, "title": "@home", "hex_color": "ffbe0b"}],
       "done_at": "0001-01-01T00:00:00Z", "updated": "2026-08-18T06:34:44-07:00"}
      """
    let payload = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    let task = try XCTUnwrap(VikunjaAPIClient.parseTask(payload))

    XCTAssertEqual(task.id, 97)
    XCTAssertEqual(task.priorityName, "High")
    XCTAssertEqual(task.labels.map(\.title), ["@home"])
    XCTAssertNotNil(task.dueDate)
    XCTAssertNotNil(task.updatedAt)
    XCTAssertNil(VikunjaAPIClient.parseDate("0001-01-01T00:00:00Z"))
    XCTAssertNil(VikunjaAPIClient.parseDate(nil))
  }

  func testParseProjectSkipsNothingButFetchFiltersArchivedAndPseudoProjects() throws {
    let payload: [String: Any] = [
      "id": -1, "title": "Favorites", "is_archived": false, "parent_project_id": 0,
    ]
    let project = try XCTUnwrap(VikunjaAPIClient.parseProject(payload))
    XCTAssertEqual(project.id, -1)
    XCTAssertEqual(project.hexColor, "")
  }

  func testErrorMapping() {
    XCTAssertEqual(VikunjaAPIClient.mapError(status: 401, data: Data()), .invalidToken)
    XCTAssertEqual(VikunjaAPIClient.mapError(status: 403, data: Data()), .missingScope)
    XCTAssertEqual(VikunjaAPIClient.mapError(status: 404, data: Data()), .notFound)
    XCTAssertEqual(
      VikunjaAPIClient.mapError(status: 500, data: Data(#"{"message":"boom"}"#.utf8)),
      .unexpectedStatus(500, "boom"))
  }

  // MARK: Grouping and formatting

  func testDueBucketsAndSorting() {
    let now = Date()
    let calendar = Calendar.autoupdatingCurrent
    let overdue = makeTask(id: 1, title: "b", due: calendar.date(byAdding: .day, value: -3, to: now))
    let today = makeTask(id: 2, title: "a", due: now)
    let soon = makeTask(id: 3, title: "c", due: calendar.date(byAdding: .day, value: 3, to: now))
    let later = makeTask(id: 4, title: "d", due: calendar.date(byAdding: .day, value: 30, to: now))
    let undatedLow = makeTask(id: 5, title: "z", due: nil, priority: 1)
    let undatedHigh = makeTask(id: 6, title: "y", due: nil, priority: 4)

    XCTAssertEqual(VikunjaCatalogSupport.dueBucket(for: overdue, now: now), .overdue)
    XCTAssertEqual(VikunjaCatalogSupport.dueBucket(for: today, now: now), .today)
    XCTAssertEqual(VikunjaCatalogSupport.dueBucket(for: soon, now: now), .upcoming)
    XCTAssertEqual(VikunjaCatalogSupport.dueBucket(for: later, now: now), .later)
    XCTAssertEqual(VikunjaCatalogSupport.dueBucket(for: undatedLow, now: now), .undated)

    let sorted = VikunjaCatalogSupport.sortedByDue(
      [undatedLow, later, undatedHigh, soon, today, overdue])
    XCTAssertEqual(sorted.map(\.id), [1, 2, 3, 4, 6, 5])
  }

  func testTaskDetailMentionsProjectDueAndLabels() {
    let task = makeTask(id: 1, title: "t", due: Date(), priority: 5, labels: ["@home", "@agent"])
    let detail = VikunjaCatalogSupport.taskDetail(
      task, projectTitle: "Inbox", connection: nil, totalConnections: 1)
    XCTAssertEqual(detail, "Inbox · Due today · Do now · @home @agent")
  }

  func testResolveDefaultProjectPrefersIDThenTitleThenInbox() {
    let projects = [
      VikunjaProject(
        id: 1, title: "Inbox", description: "", parentProjectID: 0, hexColor: "",
        isArchived: false, isFavorite: false),
      VikunjaProject(
        id: 7, title: "Work", description: "", parentProjectID: 0, hexColor: "",
        isArchived: false, isFavorite: false),
    ]
    XCTAssertEqual(
      VikunjaCatalogSupport.resolveDefaultProject(projects, preference: "#7")?.id, 7)
    XCTAssertEqual(
      VikunjaCatalogSupport.resolveDefaultProject(projects, preference: "work")?.id, 7)
    XCTAssertEqual(
      VikunjaCatalogSupport.resolveDefaultProject(projects, preference: "nope")?.id, 1)
    XCTAssertNil(VikunjaCatalogSupport.resolveDefaultProject([], preference: "Inbox"))
  }

  func testProjectPathFollowsParents() {
    let home = VikunjaProject(
      id: 2, title: "Home", description: "", parentProjectID: 0, hexColor: "",
      isArchived: false, isFavorite: false)
    let ha = VikunjaProject(
      id: 3, title: "Home assistant", description: "", parentProjectID: 2, hexColor: "01c7fc",
      isArchived: false, isFavorite: false)
    XCTAssertEqual(VikunjaCatalogSupport.projectPath(ha, in: [home, ha]), "Home › Home assistant")
    XCTAssertEqual(VikunjaCatalogSupport.projectPath(home, in: [home, ha]), "Home")
  }

  func testIconColorMapping() {
    XCTAssertEqual(VikunjaCatalogSupport.iconColor(forHex: "01c7fc"), .teal)
    XCTAssertEqual(VikunjaCatalogSupport.iconColor(forHex: "#2ecc71"), .green)
    XCTAssertEqual(VikunjaCatalogSupport.iconColor(forHex: "ff0000"), .red)
    XCTAssertEqual(VikunjaCatalogSupport.iconColor(forHex: ""), .blue)
    XCTAssertEqual(VikunjaCatalogSupport.iconColor(forHex: "808080"), .gray)
  }

  // MARK: Catalog shapes

  func testProjectItemsNestChildrenUnderParents() throws {
    let record = ExtensionConnectionRecord(
      providerIdentifier: "vikunja", displayName: "Test", baseURLString: "https://v.example")
    let connection = VikunjaConnection(record: record, accessToken: "token")
    let projects = [
      VikunjaProject(
        id: 2, title: "Home", description: "", parentProjectID: 0, hexColor: "",
        isArchived: false, isFavorite: false),
      VikunjaProject(
        id: 3, title: "Home assistant", description: "", parentProjectID: 2, hexColor: "",
        isArchived: false, isFavorite: false),
      VikunjaProject(
        id: 1, title: "Inbox", description: "", parentProjectID: 0, hexColor: "",
        isArchived: false, isFavorite: false),
    ]
    let (all, roots) = VikunjaProjectsCatalog.makeProjectItems(
      projects,
      connection: connection,
      server: try VikunjaServerConfiguration(baseURLString: "https://v.example"),
      catalogIdentifier: "vikunja.projects"
    )

    XCTAssertEqual(all.count, 3)
    XCTAssertEqual(roots.map(\.title), ["Home", "Inbox"])
    XCTAssertEqual(all.map(\.id), [
      "vikunja.project.\(record.id).2",
      "vikunja.project.\(record.id).3",
      "vikunja.project.\(record.id).1",
    ])
    XCTAssertTrue(all.allSatisfy { $0.typeID == .vikunjaProject })
    XCTAssertEqual(all[0].path, "https://v.example/projects/2")

    let (aliased, _) = VikunjaProjectsCatalog.makeProjectItems(
      projects,
      connection: connection,
      server: try VikunjaServerConfiguration(baseURLString: "https://v.example"),
      catalogIdentifier: "vikunja",
      idPrefix: "vikunja.tasks.project"
    )
    XCTAssertEqual(aliased[0].id, "vikunja.tasks.project.\(record.id).2")
  }

  func testTasksCatalogExposesRootAndNewTaskEntry() {
    let catalog = VikunjaTasksCatalog(
      definition: CatalogDefinition(
        identifier: "vikunja", name: "Vikunja", enabledByDefault: true,
        presentation: .liveSearch, settings: []))
    XCTAssertFalse(catalog.scansOnStartup)
    XCTAssertEqual(catalog.objects.map(\.id), ["vikunja", "vikunja.new"])
    XCTAssertEqual(catalog.objects[1].typeID, .searchCatalogEntry)
  }

  // MARK: Multiple connections

  private func makeRecord(_ name: String, url: String) -> ExtensionConnectionRecord {
    ExtensionConnectionRecord(
      providerIdentifier: VikunjaCatalogSupport.providerIdentifier, displayName: name,
      baseURLString: url)
  }

  func testDefaultConnectionNeverFallsBackWhenItsTokenIsUnavailable() throws {
    let work = makeRecord("Work", url: "https://work.example")
    let home = makeRecord("Home", url: "https://home.example")
    let tokens = [home.id: "home-token"]

    // Explicit default whose token can't be read: reconnect error, not the other account.
    XCTAssertThrowsError(
      try VikunjaCatalogSupport.resolveDefaultConnection(
        records: [home, work], defaultRecordID: work.id, accessToken: { tokens[$0.id] })
    ) { error in
      XCTAssertEqual(error as? VikunjaAPIError, .connectionTokenUnavailable("Work"))
    }
    // A blank token counts as unavailable too.
    XCTAssertThrowsError(
      try VikunjaCatalogSupport.resolveDefaultConnection(
        records: [home, work], defaultRecordID: work.id, accessToken: { _ in "  \n" }))

    // No explicit default: the first record, and only the first record.
    XCTAssertThrowsError(
      try VikunjaCatalogSupport.resolveDefaultConnection(
        records: [work, home], defaultRecordID: nil, accessToken: { tokens[$0.id] })
    ) { error in
      XCTAssertEqual(error as? VikunjaAPIError, .connectionTokenUnavailable("Work"))
    }
    let first = try VikunjaCatalogSupport.resolveDefaultConnection(
      records: [home, work], defaultRecordID: nil, accessToken: { tokens[$0.id] })
    XCTAssertEqual(first.id, home.id)
    XCTAssertEqual(first.accessToken, "home-token")

    // Explicit default with a readable token wins over order.
    let both = [home.id: "home-token", work.id: " work-token "]
    let chosen = try VikunjaCatalogSupport.resolveDefaultConnection(
      records: [home, work], defaultRecordID: work.id, accessToken: { both[$0.id] })
    XCTAssertEqual(chosen.id, work.id)
    XCTAssertEqual(chosen.accessToken, "work-token")

    // A default that names a deleted record never picks among the accounts that remain.
    XCTAssertThrowsError(
      try VikunjaCatalogSupport.resolveDefaultConnection(
        records: [home, work], defaultRecordID: "deleted", accessToken: { both[$0.id] })
    ) { error in
      XCTAssertEqual(error as? VikunjaAPIError, .defaultConnectionMissing)
    }
    // With one account left there is nothing to pick between.
    let only = try VikunjaCatalogSupport.resolveDefaultConnection(
      records: [home], defaultRecordID: "deleted", accessToken: { both[$0.id] })
    XCTAssertEqual(only.id, home.id)

    XCTAssertThrowsError(
      try VikunjaCatalogSupport.resolveDefaultConnection(
        records: [], defaultRecordID: nil, accessToken: { _ in "token" })
    ) { error in
      XCTAssertEqual(error as? VikunjaAPIError, .missingConnection)
    }
  }

  func testConnectionLabelsAddHostOnlyWhenNamesCollide() {
    func connection(_ name: String, _ url: String) -> VikunjaConnection {
      VikunjaConnection(record: makeRecord(name, url: url), accessToken: "token")
    }
    let work = connection("Work", "https://work.example")
    let home = connection("Home", "https://home.example/vikunja")
    XCTAssertEqual(VikunjaCatalogSupport.connectionLabels([work]), [:])
    XCTAssertEqual(
      VikunjaCatalogSupport.connectionLabels([work, home]), [work.id: "Work", home.id: "Home"])

    let twinA = connection("Vikunja", "https://a.example")
    let twinB = connection("vikunja", "https://b.example")
    let unnamed = connection("  ", "https://c.example")
    XCTAssertEqual(
      VikunjaCatalogSupport.connectionLabels([twinA, twinB, unnamed]),
      [twinA.id: "Vikunja (a.example)", twinB.id: "vikunja (b.example)", unnamed.id: "c.example"])

    // Two accounts on one server under one name: the user name, then position, sets them apart.
    func account(_ user: String?) -> VikunjaConnection {
      VikunjaConnection(
        record: ExtensionConnectionRecord(
          providerIdentifier: VikunjaCatalogSupport.providerIdentifier, displayName: "Work",
          baseURLString: "https://w.example", userName: user),
        accessToken: "token")
    }
    let ann = account("ann")
    let bob = account("bob")
    XCTAssertEqual(
      VikunjaCatalogSupport.connectionLabels([ann, bob]),
      [ann.id: "Work (w.example), ann", bob.id: "Work (w.example), bob"])
    let first = account(nil)
    let second = account(nil)
    let blankA = connection("", "https://w.example")
    let blankB = connection("", "https://w.example")
    let labels = VikunjaCatalogSupport.connectionLabels([first, second, blankA, blankB])
    XCTAssertEqual(labels[first.id], "Work (w.example) #1")
    XCTAssertEqual(labels[second.id], "Work (w.example) #2")
    XCTAssertEqual(labels[blankA.id], "w.example #1")
    XCTAssertEqual(labels[blankB.id], "w.example #2")
    XCTAssertEqual(Set(labels.values).count, 4)
  }

  func testLabelledConnectionsCarryTheirDisambiguatorIntoRowsAndErrors() {
    let solo = VikunjaConnection(record: makeRecord(" ", url: "https://solo.example"), accessToken: "t")
    XCTAssertNil(VikunjaCatalogSupport.labelled([solo])[0].disambiguator)
    XCTAssertEqual(solo.label, "solo.example", "a blank name never gives a blank title")

    let pair = VikunjaCatalogSupport.labelled([
      VikunjaConnection(record: makeRecord("Tasks", url: "https://a.example"), accessToken: "t"),
      VikunjaConnection(record: makeRecord("Tasks", url: "https://b.example"), accessToken: "t"),
    ])
    XCTAssertEqual(pair.map(\.label), ["Tasks (a.example)", "Tasks (b.example)"])

    let task = VikunjaTask(
      id: 1, title: "t", description: "", done: false, dueDate: nil, priority: 0, projectID: 1,
      identifier: "", labels: [], updatedAt: nil)
    XCTAssertEqual(
      VikunjaCatalogSupport.taskDetail(
        task, projectTitle: "Inbox", connection: pair[1], totalConnections: 2),
      "Tasks (b.example) · Inbox")
    XCTAssertEqual(
      VikunjaCatalogSupport.errorItem(VikunjaAPIError.invalidToken, connection: pair[0]).title,
      "Tasks (a.example): Invalid Vikunja token")
  }

  func testTruncationNoticeNeverReadsAsAnEmptyList() {
    XCTAssertEqual(
      VikunjaCatalogSupport.truncatedItem(shown: 300, searching: false).title,
      "Showing the first 300 tasks")
    XCTAssertEqual(
      VikunjaCatalogSupport.truncatedItem(shown: 0, searching: false).title,
      "Task list incomplete")
  }

  func testSameTitledProjectsOnTwoAccountsAreDistinguishable() throws {
    let inbox = VikunjaProject(
      id: 1, title: "Inbox", description: "", parentProjectID: 0, hexColor: "",
      isArchived: false, isFavorite: false)
    let connections = VikunjaCatalogSupport.labelled(
      [("Work", "https://work.example"), ("Home", "https://home.example")].map {
        VikunjaConnection(record: makeRecord($0.0, url: $0.1), accessToken: "token")
      })
    let items = try connections.map { connection in
      try XCTUnwrap(
        VikunjaProjectsCatalog.makeProjectItems(
          [inbox], connection: connection,
          server: try VikunjaServerConfiguration(baseURLString: connection.record.baseURLString),
          catalogIdentifier: "vikunja.projects"
        ).all.first)
    }

    XCTAssertEqual(items.map(\.detail), ["Work · Vikunja project", "Home · Vikunja project"])
    XCTAssertEqual(items[0].searchKeys, ["Inbox", "Inbox", "Work", "work.example"])
    XCTAssertEqual(items[1].searchKeys, ["Inbox", "Inbox", "Home", "home.example"])
    XCTAssertNotEqual(items[0].id, items[1].id)

    // A single connection needs no label.
    let alone = try XCTUnwrap(
      VikunjaProjectsCatalog.makeProjectItems(
        [inbox], connection: VikunjaCatalogSupport.labelled([connections[0]])[0],
        server: try VikunjaServerConfiguration(baseURLString: "https://work.example"),
        catalogIdentifier: "vikunja.projects"
      ).all.first)
    XCTAssertEqual(alone.detail, "Vikunja project")
    XCTAssertEqual(alone.searchKeys, ["Inbox", "Inbox"])
  }

  // MARK: Actions

  func testActionGrammar() throws {
    let catalog = VikunjaActionsCatalog(
      definition: ActionCatalogDefinition(identifier: "vikunja.actions", name: "Vikunja"))
    XCTAssertEqual(
      catalog.actions.map(\.id),
      ["open-task", "open-project", "mark-done", "add-task", "add-task-to-project", "to"])

    let addToProject = try XCTUnwrap(catalog.actions.first { $0.id == "add-task-to-project" })
    XCTAssertNotNil(addToProject.batchCallback)
    XCTAssertEqual(addToProject.supportedSubjectTypes, [.textSnippet])
    XCTAssertEqual(addToProject.allowedTargetTypes, [.vikunjaProject])
    XCTAssertEqual(
      addToProject.targetSearchScope, .catalogs(["vikunja.projects"], preparation: .refresh))
    if case .required = addToProject.targetRequirement {} else {
      XCTFail("Add to Vikunja Project must require a target")
    }

    let markDone = try XCTUnwrap(catalog.actions.first { $0.id == "mark-done" } as? PredicateAwareAction)
    XCTAssertEqual(markDone.supportedSubjectTypes, [.vikunjaTask])
    let openTask = makeTaskItem(makeTask(id: 1, title: "open", due: nil))
    let doneTask = makeTaskItem(makeTask(id: 2, title: "done", due: nil, done: true))
    XCTAssertTrue(markDone.subjectPredicate?(openTask) ?? false)
    XCTAssertFalse(markDone.subjectPredicate?(doneTask) ?? true)

    let toAction = try XCTUnwrap(catalog.actions.first { $0.id == "to" } as? PredicateAwareAction)
    XCTAssertTrue(toAction.subjectPredicate?(VikunjaNewTaskItem()) ?? false)
    XCTAssertFalse(toAction.subjectPredicate?(openTask) ?? true)
    XCTAssertTrue(toAction.targetPredicate?(TextSnippetItem(text: "Buy milk")) ?? false)
    XCTAssertFalse(toAction.targetPredicate?(TextSnippetItem(text: "   ")) ?? true)

    let newTask = VikunjaNewTaskItem()
    XCTAssertTrue(newTask.allowsAction(toAction, catalogIdentifier: "vikunja.actions"))
    XCTAssertFalse(newTask.allowsAction(markDone, catalogIdentifier: "vikunja.actions"))
  }

  func testTaskItemIdentityTypeAndSearchKeys() {
    let item = makeTaskItem(makeTask(id: 12, title: "Buy milk", due: nil, labels: ["@errands"]))
    XCTAssertEqual(item.id, "vikunja.task.conn.12")
    XCTAssertEqual(item.typeID, .vikunjaTask)
    XCTAssertEqual(item.path, "https://v.example/tasks/12")
    XCTAssertFalse(item is TextValueProviding, "tasks show an icon card, not a text card")
    XCTAssertEqual(item.copyRepresentation, "https://v.example/tasks/12")
    XCTAssertEqual(item.searchKeys, ["Buy milk", "Inbox", "@errands", "#12"])
  }

  // MARK: Helpers

  private func makeTask(
    id: Int, title: String, due: Date?, priority: Int = 0, labels: [String] = [],
    done: Bool = false
  ) -> VikunjaTask {
    VikunjaTask(
      id: id, title: title, description: "", done: done, dueDate: due, priority: priority,
      projectID: 1, identifier: "#\(id)",
      labels: labels.enumerated().map { VikunjaLabel(id: $0.offset, title: $0.element, hexColor: "") },
      updatedAt: nil)
  }

  private func makeTaskItem(_ task: VikunjaTask) -> VikunjaTaskItem {
    VikunjaTaskItem(
      task: task, connectionID: "conn", projectTitle: "Inbox",
      url: URL(string: "https://v.example/tasks/\(task.id)")!,
      detail: "Inbox")
  }
}

@MainActor
final class VikunjaSortTests: XCTestCase {
  func testDueSortPutsSectionsFirstThenTasksByDueThenOthers() {
    let now = Date()
    let later = VikunjaSectionItem(
      title: "Later", id: "s.later", detail: nil, symbolName: "clock", iconColor: .gray,
      children: [], sortOrder: 3)
    let overdue = VikunjaSectionItem(
      title: "Overdue", id: "s.overdue", detail: nil, symbolName: "exclamationmark.circle",
      iconColor: .red, children: [], sortOrder: 0)
    let soon = VikunjaTaskItem(
      task: VikunjaTask(
        id: 1, title: "z soon", description: "", done: false, dueDate: now, priority: 0,
        projectID: 1, identifier: "", labels: [], updatedAt: nil),
      connectionID: "c", projectTitle: nil, url: URL(string: "https://v/tasks/1")!, detail: "")
    let undated = VikunjaTaskItem(
      task: VikunjaTask(
        id: 2, title: "a undated", description: "", done: false, dueDate: nil, priority: 0,
        projectID: 1, identifier: "", labels: [], updatedAt: nil),
      connectionID: "c", projectTitle: nil, url: URL(string: "https://v/tasks/2")!, detail: "")
    let message = CatalogMessageItem(
      title: "Empty", message: "", symbolName: "tray", tintColor: .gray)

    let sorted = VikunjaSort.options[0].sort([message, undated, later, soon, overdue])
    XCTAssertEqual(sorted.map(\.id), ["s.overdue", "s.later", "vikunja.task.c.1", "vikunja.task.c.2", message.id])
  }

  func testDueComparatorIsAStrictOrderingAcrossServers() {
    let due = Date()
    func item(_ connection: String, id: Int, title: String, due: Date?, priority: Int = 0)
      -> VikunjaTaskItem
    {
      VikunjaTaskItem(
        task: VikunjaTask(
          id: id, title: title, description: "", done: false, dueDate: due, priority: priority,
          projectID: 1, identifier: "", labels: [], updatedAt: nil),
        connectionID: connection, projectTitle: nil,
        url: URL(string: "https://\(connection).example/tasks/\(id)")!, detail: "")
    }
    // Same task id, date, priority, and title on two servers.
    let a = item("a", id: 7, title: "Same", due: due)
    let b = item("b", id: 7, title: "Same", due: due)
    XCTAssertFalse(VikunjaSort.dueSortPrecedes(a, a), "an item never sorts before itself")
    XCTAssertFalse(VikunjaSort.dueSortPrecedes(b, b))
    XCTAssertNotEqual(
      VikunjaSort.dueSortPrecedes(a, b), VikunjaSort.dueSortPrecedes(b, a),
      "exactly one direction holds for distinct items")
    XCTAssertTrue(VikunjaSort.dueSortPrecedes(a, b))

    // Same id across servers but different content: content decides, in both directions.
    let urgent = item("b", id: 7, title: "Same", due: due, priority: 5)
    XCTAssertTrue(VikunjaSort.dueSortPrecedes(urgent, a))
    XCTAssertFalse(VikunjaSort.dueSortPrecedes(a, urgent))
    let earlier = item("b", id: 7, title: "Zed", due: due.addingTimeInterval(-60))
    XCTAssertTrue(VikunjaSort.dueSortPrecedes(earlier, a))
    XCTAssertFalse(VikunjaSort.dueSortPrecedes(a, earlier))
    let undated = item("a", id: 1, title: "Aardvark", due: nil, priority: 5)
    XCTAssertTrue(VikunjaSort.dueSortPrecedes(a, undated))
    XCTAssertFalse(VikunjaSort.dueSortPrecedes(undated, a))

    // Irreflexive, asymmetric, and transitive over every pairing; any input order sorts the same.
    let all = [a, b, urgent, earlier, undated, item("a", id: 8, title: "same", due: due)]
    for x in all {
      XCTAssertFalse(VikunjaSort.dueSortPrecedes(x, x))
      for y in all where x !== y {
        XCTAssertNotEqual(VikunjaSort.dueSortPrecedes(x, y), VikunjaSort.dueSortPrecedes(y, x))
        for z in all where VikunjaSort.dueSortPrecedes(x, y) && VikunjaSort.dueSortPrecedes(y, z) {
          XCTAssertTrue(VikunjaSort.dueSortPrecedes(x, z))
        }
      }
    }
    let expected = all.sorted(by: VikunjaSort.dueSortPrecedes).map(\.id)
    XCTAssertEqual(all.reversed().sorted(by: VikunjaSort.dueSortPrecedes).map(\.id), expected)
  }

  func testSortedByDueBreaksFullTiesByTaskID() {
    func task(_ id: Int) -> VikunjaTask {
      VikunjaTask(
        id: id, title: "Same", description: "", done: false, dueDate: nil, priority: 0,
        projectID: 1, identifier: "", labels: [], updatedAt: nil)
    }
    XCTAssertEqual(VikunjaCatalogSupport.sortedByDue([task(3), task(1), task(2)]).map(\.id), [1, 2, 3])
    XCTAssertEqual(VikunjaCatalogSupport.compareByDue(task(1), task(2)), .orderedSame)
  }

  func testTaskTimestampsMirrorDueDatesSoSoonestSortsNewest() {
    let now = Date()
    let soon = VikunjaSort.timestamp(forDueDate: now)
    let later = VikunjaSort.timestamp(forDueDate: now.addingTimeInterval(86_400))
    let undated = VikunjaSort.timestamp(forDueDate: nil)
    XCTAssertGreaterThan(soon, later)
    XCTAssertGreaterThan(later, undated)
    XCTAssertEqual(undated, .distantPast)
  }

  func testSortScoresOrderSectionsThenSoonestTasksThenUndatedByPriority() {
    let now = Date()
    let section = VikunjaSort.sectionScoreBase - 3
    let soon = VikunjaSort.score(forDueDate: now, priority: 0)
    let later = VikunjaSort.score(forDueDate: now.addingTimeInterval(86_400), priority: 5)
    let undatedHigh = VikunjaSort.score(forDueDate: nil, priority: 4)
    let undatedLow = VikunjaSort.score(forDueDate: nil, priority: 0)
    XCTAssertGreaterThan(section, soon)
    XCTAssertGreaterThan(soon, later)
    XCTAssertGreaterThan(later, undatedHigh)
    XCTAssertGreaterThan(undatedHigh, undatedLow)
  }
}

// MARK: - Networking

/// Serves canned responses keyed by request path + page so the client can be tested offline.
final class VikunjaStubProtocol: URLProtocol {
  nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, [String: String], Data))?

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let handler = Self.handler, let url = request.url else {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }
    let (status, headers, data) = handler(request)
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
    if (300...399).contains(status), let location = headers["Location"],
      let target = URL(string: location, relativeTo: url)
    {
      // Hand the redirect to URLSession exactly as the HTTP loader does: it copies the original
      // request (Authorization included) and asks the task delegate whether to follow.
      var redirected = request
      redirected.url = target.absoluteURL
      client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
      return
    }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: data)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}

  static func session() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [VikunjaStubProtocol.self]
    return URLSession(configuration: configuration)
  }
}

final class VikunjaNetworkingTests: XCTestCase {
  override func tearDown() {
    VikunjaStubProtocol.handler = nil
    super.tearDown()
  }

  private static func tasksPage(_ page: Int, count: Int) -> Data {
    let tasks = (0..<count).map { ["id": page * 1000 + $0, "title": "Task \($0)"] as [String: Any] }
    return try! JSONSerialization.data(withJSONObject: tasks)
  }

  private static func page(of request: URLRequest) -> Int {
    URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
      .queryItems?.first { $0.name == "page" }?.value.flatMap(Int.init) ?? 1
  }

  private func makeClient(host: String = "tasks.example.com") throws -> VikunjaAPIClient {
    VikunjaAPIClient(
      server: try VikunjaServerConfiguration(baseURLString: "https://\(host)"),
      token: "token", session: VikunjaStubProtocol.session())
  }

  func testTaskListingReportsTruncationPastPageLimit() async throws {
    let perPage = VikunjaAPIClient.perPage
    VikunjaStubProtocol.handler = { request in
      (200, ["x-pagination-total-pages": "20"], Self.tasksPage(Self.page(of: request), count: perPage))
    }
    let listing = try await makeClient().fetchOpenTasks()
    XCTAssertTrue(listing.isTruncated)
    XCTAssertEqual(listing.tasks.count, perPage * VikunjaAPIClient.maxTaskPages)

    let search = try await makeClient().searchOpenTasks(query: "x")
    XCTAssertTrue(search.isTruncated)
    XCTAssertEqual(search.tasks.count, perPage * VikunjaAPIClient.maxSearchPages)
  }

  func testTaskListingEndingOnLastPageIsComplete() async throws {
    let perPage = VikunjaAPIClient.perPage
    let pages = VikunjaAPIClient.maxTaskPages
    VikunjaStubProtocol.handler = { request in
      (200, ["x-pagination-total-pages": "\(pages)"], Self.tasksPage(Self.page(of: request), count: perPage))
    }
    let listing = try await makeClient().fetchOpenTasks()
    XCTAssertFalse(listing.isTruncated)
    XCTAssertEqual(listing.tasks.count, perPage * pages)
  }

  func testProjectsAreFetchedPastTheTaskPageLimit() async throws {
    let perPage = VikunjaAPIClient.perPage
    let pages = VikunjaAPIClient.maxTaskPages + 4
    VikunjaStubProtocol.handler = { request in
      let page = Self.page(of: request)
      let projects = (0..<perPage).map { ["id": page * 1000 + $0 + 1, "title": "P\($0)"] as [String: Any] }
      return (
        200, ["x-pagination-total-pages": "\(pages)"],
        try! JSONSerialization.data(withJSONObject: projects)
      )
    }
    let projects = try await makeClient().fetchProjects()
    XCTAssertEqual(projects.count, perPage * pages)
  }

  // MARK: Pagination with server-capped page sizes

  /// A server whose administrator capped pages at ten rows: three pages of ten, however many
  /// the client asks for.
  private static func cappedHandler(pages: Int, rows: Int = 10) -> (URLRequest) -> (Int, [String: String], Data) {
    { request in
      let page = Self.page(of: request)
      let items = (0..<(page <= pages ? rows : 0)).map {
        ["id": page * 1000 + $0 + 1, "title": "Row \($0)"] as [String: Any]
      }
      return (
        200, ["x-pagination-total-pages": "\(pages)"],
        try! JSONSerialization.data(withJSONObject: items)
      )
    }
  }

  func testShortPagesFollowThePaginationHeaderForTasksAndProjects() async throws {
    VikunjaStubProtocol.handler = Self.cappedHandler(pages: 3)

    let listing = try await makeClient().fetchOpenTasks()
    XCTAssertEqual(listing.tasks.count, 30)
    XCTAssertFalse(listing.isTruncated)
    XCTAssertEqual(Set(listing.tasks.map(\.id)).count, 30)

    let projects = try await makeClient().fetchProjects()
    XCTAssertEqual(projects.count, 30)

    let search = try await makeClient().searchOpenTasks(query: "row")
    XCTAssertEqual(search.tasks.count, 20, "search stops at its page limit")
    XCTAssertTrue(search.isTruncated, "and says more remain")
  }

  func testShortPagesPastThePageLimitAreReportedAsTruncated() async throws {
    VikunjaStubProtocol.handler = Self.cappedHandler(pages: VikunjaAPIClient.maxTaskPages + 1)
    let listing = try await makeClient().fetchOpenTasks()
    XCTAssertEqual(listing.tasks.count, 10 * VikunjaAPIClient.maxTaskPages)
    XCTAssertTrue(listing.isTruncated)
  }

  func testEmptyPageBeforeTheAnnouncedEndIsReportedAsIncomplete() async throws {
    VikunjaStubProtocol.handler = { request in
      let rows = Self.page(of: request) == 1 ? 10 : 0
      return (200, ["x-pagination-total-pages": "5"], Self.tasksPage(1, count: rows))
    }
    let listing = try await makeClient().fetchOpenTasks()
    XCTAssertEqual(listing.tasks.count, 10)
    XCTAssertTrue(listing.isTruncated)

    await XCTAssertThrowsErrorAsync(try await self.makeClient().fetchProjects()) { error in
      XCTAssertEqual(error as? VikunjaAPIError, .incompleteListing)
    }
  }

  func testWithoutAPaginationHeaderPagesAreReadUntilOneIsEmpty() async throws {
    // A capped server behind a proxy that strips the header: three pages of ten, then nothing.
    VikunjaStubProtocol.handler = { request in
      let page = Self.page(of: request)
      return (200, [:], Self.tasksPage(page, count: page <= 3 ? 10 : 0))
    }
    let listing = try await makeClient().fetchOpenTasks()
    XCTAssertEqual(listing.tasks.count, 30)
    XCTAssertFalse(listing.isTruncated)

    // Still capped at the page limit, and honest about it.
    VikunjaStubProtocol.handler = { request in (200, [:], Self.tasksPage(Self.page(of: request), count: 10)) }
    let capped = try await makeClient().fetchOpenTasks()
    XCTAssertEqual(capped.tasks.count, 10 * VikunjaAPIClient.maxTaskPages)
    XCTAssertTrue(capped.isTruncated)
  }

  func testServerThatIgnoresPagingIsReadOnceWithoutDuplicates() async throws {
    let seen = LockedRequests()
    VikunjaStubProtocol.handler = { request in
      seen.append(request)
      return (200, [:], Self.tasksPage(1, count: 7))
    }
    let projects = try await makeClient().fetchProjects()
    XCTAssertEqual(projects.count, 7)
    XCTAssertEqual(seen.all.count, 2, "one page, then one repeat that ends the listing")
  }

  func testMergedPaginationHeaderIsStillFollowed() async throws {
    VikunjaStubProtocol.handler = { request in
      let page = Self.page(of: request)
      return (200, ["x-pagination-total-pages": "3, 3"], Self.tasksPage(page, count: page <= 3 ? 10 : 0))
    }
    let listing = try await makeClient().fetchOpenTasks()
    XCTAssertEqual(listing.tasks.count, 30)
    XCTAssertFalse(listing.isTruncated)
  }

  // MARK: Requests and redirects

  func testRequestsCarryTokenTimeoutAndEncodedQuery() async throws {
    let seen = LockedRequests()
    VikunjaStubProtocol.handler = { request in
      seen.append(request)
      return (200, ["x-pagination-total-pages": "1"], Data("[]".utf8))
    }
    _ = try await makeClient().searchOpenTasks(query: "  a&b=c #x/../y?  ")
    let request = try XCTUnwrap(seen.all.first)
    let components = try XCTUnwrap(URLComponents(url: request.url!, resolvingAgainstBaseURL: false))

    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
    XCTAssertEqual(request.timeoutInterval, VikunjaAPIClient.requestTimeout)
    XCTAssertEqual(components.host, "tasks.example.com")
    XCTAssertEqual(components.path, "/api/v1/tasks")
    XCTAssertNil(components.fragment)
    XCTAssertEqual(components.queryItems?.first { $0.name == "s" }?.value, "a&b=c #x/../y?")
    XCTAssertEqual(components.queryItems?.first { $0.name == "filter" }?.value, "done = false")
    XCTAssertEqual(components.queryItems?.filter { $0.name == "s" }.count, 1)
  }

  func testCrossOriginAndDowngradeRedirectsAreRefusedWithoutSendingTheToken() async throws {
    for target in [
      "https://attacker.example/api/v1/tasks", "http://tasks.example.com/api/v1/tasks",
      "https://tasks.example.com:8443/api/v1/tasks",
    ] {
      let seen = LockedRequests()
      VikunjaStubProtocol.handler = { request in
        seen.append(request)
        if request.url?.absoluteString.hasPrefix("https://tasks.example.com/") == true {
          return (302, ["Location": target], Data())
        }
        return (200, ["x-pagination-total-pages": "1"], Self.tasksPage(1, count: 1))
      }
      await XCTAssertThrowsErrorAsync(try await self.makeClient().fetchOpenTasks(), target) { error in
        XCTAssertEqual(error as? VikunjaAPIError, .redirectRefused, target)
      }
      XCTAssertEqual(seen.all.count, 1, "nothing was sent to \(target)")
      XCTAssertEqual(seen.all.first?.url?.host, "tasks.example.com")
    }
  }

  func testWritesAreNotReplayedToARedirectTarget() async throws {
    let seen = LockedRequests()
    VikunjaStubProtocol.handler = { request in
      seen.append(request)
      return (307, ["Location": "https://attacker.example/collect"], Data())
    }
    await XCTAssertThrowsErrorAsync(
      try await self.makeClient().createTask(title: "Private", projectID: 1)
    ) { error in
      XCTAssertEqual(error as? VikunjaAPIError, .redirectRefused)
    }
    XCTAssertEqual(seen.all.map { $0.url?.host }, ["tasks.example.com"])
  }

  func testSameOriginRedirectIsFollowed() async throws {
    let seen = LockedRequests()
    VikunjaStubProtocol.handler = { request in
      seen.append(request)
      if request.url?.absoluteString.contains("/api/v1/tasks?") == true {
        return (301, ["Location": "/api/v1/tasks/"], Data())
      }
      return (200, ["x-pagination-total-pages": "1"], Self.tasksPage(1, count: 2))
    }
    let listing = try await makeClient().fetchOpenTasks()
    XCTAssertEqual(listing.tasks.count, 2)
    XCTAssertEqual(seen.all.count, 2)
  }

  func testOneFailingConnectionDoesNotHideTheOthers() async throws {
    VikunjaStubProtocol.handler = { request in
      if request.url?.host == "broken.example.com" {
        return (401, [:], Data(#"{"message":"invalid token"}"#.utf8))
      }
      return (200, [:], Self.tasksPage(1, count: 2))
    }
    let connections = ["healthy.example.com", "broken.example.com", "other.example.com"].map {
      VikunjaConnection(
        record: ExtensionConnectionRecord(
          providerIdentifier: VikunjaCatalogSupport.providerIdentifier, displayName: $0,
          baseURLString: "https://\($0)"),
        accessToken: "token")
    }
    let session = VikunjaStubProtocol.session()
    let results = await VikunjaCatalogSupport.loadPerConnection(connections) { connection in
      try await VikunjaAPIClient(connection: connection, session: session).fetchOpenTasks()
    }

    XCTAssertEqual(results.map(\.connection.displayName), connections.map(\.displayName))
    XCTAssertEqual(try results[0].payload.get().tasks.count, 2)
    XCTAssertThrowsError(try results[1].payload.get()) { error in
      XCTAssertEqual(error as? VikunjaAPIError, .invalidToken)
    }
    XCTAssertEqual(try results[2].payload.get().tasks.count, 2)
  }
}

/// Requests seen by the stub, collected across URLSession's loading threads.
final class LockedRequests: @unchecked Sendable {
  private let lock = NSLock()
  private var requests: [URLRequest] = []

  func append(_ request: URLRequest) {
    lock.lock()
    requests.append(request)
    lock.unlock()
  }

  var all: [URLRequest] {
    lock.lock()
    defer { lock.unlock() }
    return requests
  }
}

func XCTAssertThrowsErrorAsync<T>(
  _ expression: @autoclosure () async throws -> T,
  _ message: String = "",
  file: StaticString = #filePath,
  line: UInt = #line,
  _ handler: (Error) -> Void = { _ in }
) async {
  do {
    _ = try await expression()
    XCTFail("Expected an error. \(message)", file: file, line: line)
  } catch {
    handler(error)
  }
}
