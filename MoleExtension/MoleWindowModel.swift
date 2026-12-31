import AppKit
import Foundation
import Observation

enum MoleTool: Int, CaseIterable, Identifiable, Sendable {
  case status, clean, optimize, uninstall, analyze, purge, installers, update

  var id: Int { rawValue }

  var title: String {
    switch self {
    case .status: "System Status"
    case .clean: "Clean System"
    case .optimize: "Optimize System"
    case .uninstall: "Uninstall App"
    case .analyze: "Analyze Disk"
    case .purge: "Purge Dev Artifacts"
    case .installers: "Clean Installers"
    case .update: "Update Mole"
    }
  }

  var symbol: String {
    switch self {
    case .status: "gauge.with.dots.needle.67percent"
    case .clean: "sparkles"
    case .optimize: "wrench.and.screwdriver"
    case .uninstall: "trash"
    case .analyze: "chart.pie"
    case .purge: "hammer"
    case .installers: "opticaldisc"
    case .update: "arrow.triangle.2.circlepath"
    }
  }

  var hasList: Bool { ![.status, .update].contains(self) }
}

/// The keys the window reacts to. Everything else goes to the search field.
enum MoleKey: Equatable {
  case up, down, left, right
  case enter, escape, tab, backTab
  case refresh, reveal, trash, trashAll, terminal
  case tool(Int)
}

/// What the window needs from the Mac. Tests replace it.
struct MoleServices: Sendable {
  typealias Progress = @Sendable (String) -> Void

  var settings: @Sendable () -> MoleSettings.Values
  var locate: @Sendable (String) throws -> String
  var homebrew: @Sendable () -> String?
  var run: @Sendable (String, [String], TimeInterval, Progress?) async throws -> MoleOutput
  var identify: @Sendable (String) -> FileIdentity?
  var trash: @Sendable (String, FileIdentity?) throws -> Void
  var installers: @Sendable () -> MoleFiles.InstallerScan
  var isRunning: @MainActor @Sendable (String) -> Bool
  var quit: @MainActor @Sendable (String) async -> Bool
  var openTerminal: @MainActor @Sendable (String, [String]) throws -> Void
  var reveal: @MainActor @Sendable (String) -> Void

  static let live = MoleServices(
    settings: { MoleSettings.current() },
    locate: { try MoleLocator.locate(custom: $0) },
    homebrew: { MoleInstaller.homebrew() },
    run: { try await MoleShell.run($0, $1, timeout: $2, onOutput: $3) },
    identify: { FileIdentity($0) },
    trash: { try MoleFiles.trash($0, reviewed: $1) },
    installers: { MoleFiles.installers() },
    isRunning: { MoleFiles.isRunning($0) },
    quit: { await MoleFiles.quit($0) },
    openTerminal: { try MoleTerminal.open(executable: $0, arguments: $1) },
    reveal: { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: $0)]) })
}

/// All of the window's state and rules. It outlives the window while Mole is changing something.
@MainActor @Observable
final class MoleWindowModel {
  enum Phase: Equatable {
    case idle
    case loading
    case ready
    case failed(String)
    /// Something is being changed.
    case working(String)
    case finished(title: String, detail: String)
  }

  struct Page: Equatable {
    var phase = Phase.idle
    var rows: [MoleRow] = []
    var headline = ""
    var notes: [String] = []
    /// The result of the last change, shown above the list.
    var message: String?
  }

  enum Operation: Equatable {
    case clean
    case optimize
    case trash([MoleRow])
    case uninstall(MoleRow, UninstallPlan)
    case terminal([String])
  }

  struct Confirmation: Equatable {
    var tool: MoleTool
    var title: String
    var message: String
    var lines: [String] = []
    var button: String
    var operation: Operation
    /// The exact copies the question is about, by path.
    var reviewed: [String: FileIdentity] = [:]

    var isDestructive: Bool {
      switch operation {
      case .clean, .trash, .uninstall: true
      case .optimize, .terminal: false
      }
    }
  }

  private(set) var tool = MoleTool.status
  private(set) var pages: [MoleTool: Page] = [:]
  private(set) var status: MoleStatus?
  private(set) var version: String?
  private(set) var confirmation: Confirmation?
  /// The tool that is changing something now. Only one may at a time.
  private(set) var busy: MoleTool?
  private(set) var isInstalled = true
  /// The folders opened in Analyze Disk, outermost first. Empty while choosing where to start.
  private(set) var folders: [String] = []
  private(set) var selectedID: String?
  /// Whether the arrow keys move through the tools on the left or through the tool's own list.
  private(set) var isInSidebar = true

  var query = "" {
    didSet {
      guard query != oldValue else { return }
      selectedID = filtered.first?.id
      if !query.isEmpty { isInSidebar = false }
    }
  }

  @ObservationIgnored let services: MoleServices
  @ObservationIgnored private var tasks: [MoleTool: Task<Void, Never>] = [:]
  @ObservationIgnored private var operationTask: Task<Void, Never>?
  @ObservationIgnored private var analyses: [String: Page] = [:]
  @ObservationIgnored private var isOpen = false
  @ObservationIgnored private var browseTask: Task<Void, Never>?

  init(services: MoleServices = .live) { self.services = services }

  var page: Page { pages[tool] ?? Page() }

  // MARK: Rows

  /// Every word of the query must appear in the title, subtitle or section.
  var filtered: [MoleRow] {
    let words = query.split(whereSeparator: \.isWhitespace)
    guard !words.isEmpty else { return page.rows }
    return page.rows.filter { row in
      words.allSatisfy { word in
        [row.title, row.subtitle, row.section].contains { $0.localizedStandardContains(word) }
      }
    }
  }

  var selected: MoleRow? { filtered.first { $0.id == selectedID } }

  func select(_ row: MoleRow) {
    selectedID = row.id
    isInSidebar = false
  }

  private func move(_ step: Int) {
    let rows = filtered
    guard !rows.isEmpty else { return }
    let index = rows.firstIndex { $0.id == selectedID }
    selectedID = rows[index.map { min(max($0 + step, 0), rows.count - 1) } ?? 0].id
  }

  private func update(_ tool: MoleTool, _ change: (inout Page) -> Void) {
    var page = pages[tool] ?? Page()
    change(&page)
    pages[tool] = page
    guard tool == self.tool else { return }
    let rows = filtered
    if !rows.contains(where: { $0.id == selectedID }) { selectedID = rows.first?.id }
  }

  // MARK: Showing tools

  /// Called each time the window opens.
  func start() {
    isOpen = true
    isInSidebar = true
    show(tool)
  }

  func show(_ next: MoleTool) {
    guard confirmation == nil else { return }
    switchTo(next)
    loadIfNeeded()
  }

  private func switchTo(_ next: MoleTool) {
    browseTask?.cancel()
    guard next != tool else { return }
    // Status has nothing to finish; the slower scans go on in the background.
    if tool == .status { tasks[.status]?.cancel() }
    tool = next
    query = ""
    selectedID = filtered.first?.id
  }

  /// Moves through the tools with the arrow keys. A tool passed on the way doesn't start its scan.
  private func moveTool(_ step: Int) {
    guard let next = MoleTool(rawValue: tool.rawValue + step) else { return }
    switchTo(next)
    browseTask = Task {
      try? await Task.sleep(for: .milliseconds(350))
      if !Task.isCancelled { loadIfNeeded() }
    }
  }

  /// From the tools on the left into the tool itself.
  private func enterTool() {
    isInSidebar = false
    show(tool)
  }

  private func loadIfNeeded() {
    let next = tool
    switch page.phase {
    case .idle, .failed: load(next)
    default: if next == .status { load(next) }
    }
  }

  /// The window closed. Reading stops; a change that was confirmed goes on.
  func stop() {
    isOpen = false
    browseTask?.cancel()
    confirmation = nil
    for (tool, task) in tasks {
      task.cancel()
      if pages[tool]?.phase == .loading { pages[tool]?.phase = .idle }
    }
    tasks = [:]
  }

  func refresh() {
    guard confirmation == nil, busy != tool else { return }
    if tool == .analyze, let folder = folders.last { analyses[folder] = nil }
    load(tool)
  }

  func waitForLoad() async { await tasks[tool]?.value }
  func waitForOperation() async { await operationTask?.value }

  private func mole() throws -> String {
    do {
      let path = try services.locate(services.settings().molePath)
      isInstalled = true
      return path
    } catch {
      isInstalled = (error as? MoleError) != .notInstalled
      throw error
    }
  }

  private func load(_ tool: MoleTool) {
    guard busy != tool else { return }
    tasks[tool]?.cancel()
    if tool != .status || status == nil {
      update(tool) { page in
        page.phase = .loading
        page.message = nil
        page.notes = []
        page.headline = ""
        if tool != .status { page.rows = [] }
      }
    }
    tasks[tool] = Task { [weak self] in
      do {
        try await self?.read(tool)
      } catch {
        guard !Task.isCancelled, let self else { return }
        update(tool) { $0.phase = .failed(error.localizedDescription) }
      }
    }
  }

  private func read(_ tool: MoleTool) async throws {
    let mole = try mole()
    switch tool {
    case .status: try await readStatus(mole)
    case .clean: try await readClean(mole)
    case .optimize:
      let output = try await succeed(mole, ["optimize", "--dry-run"], timeout: 180)
      let preview = OptimizePreview.parse(output.output)
      guard !preview.rows.isEmpty else { throw MoleError.unreadable("optimizations") }
      let count = preview.count ?? 0
      update(tool) {
        $0.rows = preview.rows
        $0.headline = count == 1 ? "1 change to make" : "\(count) changes to make"
        $0.notes = [preview.outcome].compactMap { $0 } + preview.notes
        $0.phase = .ready
      }
    case .uninstall:
      let output = try await succeed(mole, ["uninstall", "--list"], timeout: 120)
      let own = Bundle.main.bundlePath
      let rows = try InstalledApps.parse(output.output).filter { $0.path != own }
      update(tool) {
        $0.rows = rows
        $0.headline = Self.count(rows.count, "app")
        $0.phase = .ready
      }
    case .analyze: try await readFolder(mole)
    case .purge:
      let output = try await succeed(mole, ["purge", "--dry-run"], timeout: 300)
      let rows = try PurgePreview.parse(output.output)
      update(tool) {
        $0.rows = rows
        $0.headline = Self.total(rows, "artifact")
        $0.notes = ["Mole leaves out projects you worked on recently. Press ⌘T to see those too."]
        $0.phase = .ready
      }
    case .installers:
      let scan = await Task.detached { [services] in services.installers() }.value
      try Task.checkCancellation()
      update(tool) {
        $0.rows = scan.rows
        $0.headline = Self.total(scan.rows, "installer")
        if !scan.unreadable.isEmpty {
          $0.notes = [
            "macOS didn't let Tuna read \(scan.unreadable.joined(separator: ", ")). Allow it in System Settings → Privacy & Security → Files & Folders."
          ]
        }
        $0.phase = .ready
      }
    case .update:
      try await readVersion(mole)
      update(tool) { $0.phase = .ready }
    }
  }

  private func run(
    _ mole: String, _ arguments: [String], timeout: TimeInterval,
    progress: MoleServices.Progress? = nil
  ) async throws -> MoleOutput {
    let output = try await services.run(mole, arguments, timeout, progress)
    try Task.checkCancellation()
    return output
  }

  private func succeed(
    _ mole: String, _ arguments: [String], timeout: TimeInterval,
    progress: MoleServices.Progress? = nil
  ) async throws -> MoleOutput {
    let output = try await run(mole, arguments, timeout: timeout, progress: progress)
    guard output.succeeded else { throw Self.failure(output) }
    return output
  }

  private static func failure(_ output: MoleOutput) -> MoleError {
    let reason = MoleText.tail(output.errors.isEmpty ? output.output : output.errors)
    return .failed(reason.isEmpty ? "Mole stopped with code \(output.exitCode)." : reason)
  }

  private func readStatus(_ mole: String) async throws {
    while !Task.isCancelled {
      let output = try await succeed(mole, ["status", "--json"], timeout: 30)
      status = try MoleStatus.parse(output.output)
      update(.status) { $0.phase = .ready }
      try await Task.sleep(for: .seconds(services.settings().refreshSeconds))
    }
  }

  private func readClean(_ mole: String) async throws {
    let output = try await succeed(mole, ["clean", "--dry-run"], timeout: 600) { [weak self] text in
      let preview = CleanPreview.parse(text)
      Task { @MainActor in self?.showCleanProgress(preview) }
    }
    let preview = CleanPreview.parse(output.output)
    guard preview.isComplete else { throw MoleError.unreadable("what can be cleaned") }
    update(.clean) {
      $0.rows = preview.rows
      let total = preview.total ?? MoleText.size(preview.bytes)
      $0.headline =
        preview.rows.contains { !$0.isInfo }
        ? "\(total) to clean" + (preview.itemCount.map { " · \(Self.count($0, "item"))" } ?? "")
        : "Nothing to clean"
      $0.notes = []
      if let skipped = preview.skipped { $0.notes.append("Skipped because they are in use: \(skipped).") }
      if preview.leavesOutSystem {
        $0.notes.append("System caches need your password. Press ⌘T to clean those in Terminal.")
      }
      $0.phase = .ready
    }
  }

  /// Progress arrives on its own task, so it can come after the scan has ended.
  private func showCleanProgress(_ preview: CleanPreview) {
    guard pages[.clean]?.phase == .loading, preview.rows.count >= page(.clean).rows.count else { return }
    update(.clean) {
      $0.rows = preview.rows
      $0.headline = "\(MoleText.size(preview.bytes)) so far"
    }
  }

  private func page(_ tool: MoleTool) -> Page { pages[tool] ?? Page() }

  private func readVersion(_ mole: String) async throws {
    let output = try await succeed(mole, ["--version"], timeout: 30)
    version = MoleAnswers.version(output.output)
  }

  // MARK: Analyze Disk

  private static var startingPlaces: [MoleRow] {
    let home = NSHomeDirectory()
    let places = [
      ("Home", home, "house"), ("Downloads", home + "/Downloads", "arrow.down.circle"),
      ("Desktop", home + "/Desktop", "menubar.dock.rectangle"),
      ("Documents", home + "/Documents", "doc.text"), ("Library", home + "/Library", "building.columns"),
      ("Applications", "/Applications", "square.grid.2x2"), ("Whole Disk", "/", "internaldrive"),
    ]
    return places.map { title, path, symbol in
      MoleRow(
        id: path, title: title, subtitle: MoleText.abbreviated(path), symbol: symbol, path: path,
        isFolder: true)
    }
  }

  private func readFolder(_ mole: String) async throws {
    if folders.isEmpty, let start = services.settings().analyzeFolder { folders = [start] }
    guard let folder = folders.last else {
      update(.analyze) {
        $0.rows = Self.startingPlaces
        $0.headline = "Choose where to start"
        $0.phase = .ready
      }
      return
    }
    let output = try await succeed(mole, ["analyze", "--json", folder], timeout: 900)
    let analysis = try await Task.detached { try DiskAnalysis.parse(output.output) }.value
    try Task.checkCancellation()
    update(.analyze) {
      $0.rows = analysis.rows
      $0.headline = MoleText.size(analysis.total)
      $0.notes = analysis.isPartial ? ["Mole couldn't read everything here, so some sizes are too low."] : []
      $0.phase = .ready
    }
    analyses[folder] = page(.analyze)
  }

  func open(_ row: MoleRow) {
    guard tool == .analyze, let path = row.path else { return }
    guard row.isFolder else { return services.reveal(path) }
    folders.append(path)
    showFolder()
  }

  func back() {
    guard tool == .analyze, !folders.isEmpty else { return }
    let left = folders.removeLast()
    showFolder()
    if filtered.contains(where: { $0.id == left }) { selectedID = left }
  }

  private func showFolder() {
    query = ""
    tasks[.analyze]?.cancel()
    if let folder = folders.last, let known = analyses[folder] {
      update(.analyze) { $0 = known }
      selectedID = filtered.first?.id
    } else if folders.isEmpty {
      update(.analyze) {
        $0 = Page(phase: .ready, rows: Self.startingPlaces, headline: "Choose where to start")
      }
    } else {
      load(.analyze)
    }
  }

  // MARK: Keys

  /// Returns false for a key the window should handle itself: Escape with nothing left to undo.
  func handle(_ key: MoleKey) -> Bool {
    if confirmation != nil {
      // The system's dialog has the keys now; nothing typed here may answer it.
      if key == .escape { confirmation = nil }
      return true
    }
    if isInSidebar {
      switch key {
      case .up: moveTool(-1)
        return true
      case .down: moveTool(1)
        return true
      case .left, .reveal, .trash, .trashAll: return true
      case .right:
        enterTool()
        return true
      case .enter:
        if isInstalled { enterTool() } else { primary() }
        return true
      default: break
      }
    }
    switch key {
    case .up: move(-1)
    case .down: move(1)
    case .left:
      // The arrows move the cursor while there is text to move in.
      guard query.isEmpty else { return false }
      if tool == .analyze, !folders.isEmpty { back() } else { isInSidebar = true }
    case .right:
      guard tool == .analyze, query.isEmpty, let selected, selected.isFolder else { return false }
      open(selected)
    case .enter: primary()
    case .escape:
      if !query.isEmpty { query = "" } else if tool == .analyze, !folders.isEmpty { back() } else { return false }
    case .tab: show(MoleTool(rawValue: (tool.rawValue + 1) % MoleTool.allCases.count)!)
    case .backTab:
      show(MoleTool(rawValue: (tool.rawValue + MoleTool.allCases.count - 1) % MoleTool.allCases.count)!)
    case .refresh: refresh()
    case .reveal: if let path = selected?.path { services.reveal(path) }
    case .trash: if let selected { askToTrash([selected]) }
    case .trashAll: askToTrashAll()
    case .terminal: openTerminal()
    case .tool(let number): 
      if let tool = MoleTool(rawValue: number - 1) {
        isInSidebar = false
        show(tool)
      }
    }
    return true
  }

  /// What Return does. Every change asks first, except updating Mole itself.
  func primary() {
    guard confirmation == nil, busy == nil else { return }
    guard isInstalled else { return installMole() }
    switch page.phase {
    case .failed, .finished: return refresh()
    case .ready: break
    default: return
    }
    switch tool {
    case .status: refresh()
    case .clean: askToClean()
    case .optimize: askToOptimize()
    case .uninstall: if let selected { planUninstall(selected) }
    case .analyze: if let selected { open(selected) }
    case .purge, .installers: if let selected { askToTrash([selected]) }
    case .update: updateMole()
    }
  }

  // MARK: Asking first

  private func askToClean() {
    guard page.rows.contains(where: { !$0.isInfo }) else { return }
    ask(
      "Clean This Mac?",
      "Mole checks again and removes what it finds then, which can differ a little from this list. The files don't go to the Trash, so this can't be undone. (\(page.headline))",
      button: "Clean", .clean)
  }

  private func askToOptimize() {
    ask(
      "Optimize This Mac?",
      "Mole refreshes caches and services and repairs settings. Steps that need your password are skipped here; press ⌘T instead to include them in Terminal.",
      button: "Optimize", .optimize)
  }

  func askToTrash(_ rows: [MoleRow]) {
    guard [.analyze, .purge, .installers].contains(tool), page.phase == .ready, busy == nil,
      confirmation == nil, !(tool == .analyze && folders.isEmpty)
    else { return }
    let rows = rows.filter { $0.path != nil }
    guard let first = rows.first else { return }
    if rows.count == 1, let path = first.path, !MoleFiles.canTrash(path) {
      update(tool) { $0.message = "\(first.title) is needed by macOS, so it can't be trashed here." }
      return
    }
    let size = MoleText.size(rows.reduce(0) { $0 + $1.bytes })
    var message = "\(size) moves to the Trash. The space is free once you empty it."
    if rows.contains(where: \.isCloud) {
      message += " It is in cloud storage, so it also disappears from your other devices."
    }
    let paths = rows.compactMap(\.path)
    var reviewed: [String: FileIdentity] = [:]
    for path in paths { reviewed[path] = services.identify(path) }
    ask(
      rows.count == 1 ? "Trash \(first.title)?" : "Trash \(rows.count) Items?", message,
      lines: paths.map(MoleText.abbreviated), button: "Move to Trash", .trash(rows), reviewed: reviewed)
  }

  /// Everything the list shows, except cloud folders: those go one at a time.
  func askToTrashAll() {
    guard tool == .purge || tool == .installers else { return }
    askToTrash(filtered.filter { !$0.isCloud })
  }

  private func planUninstall(_ app: MoleRow) {
    guard let path = app.path, let name = app.uninstallName else { return }
    if app.isHomebrew {
      ask(
        "Uninstall \(app.title) in Terminal?",
        "Homebrew installed this app and keeps a record of it. Mole removes both, but only in Terminal, where it shows what goes and asks again.",
        button: "Open Terminal", .terminal(["uninstall", name]))
      return
    }
    guard !name.hasPrefix("-") else { return }
    busy = .uninstall
    update(.uninstall) {
      $0.phase = .working("Finding the files \(app.title) keeps…")
      $0.message = nil
    }
    operationTask = Task {
      do {
        // Mole exits with an error code after some previews; the plan itself is what counts.
        let output = try await services.run(try mole(), ["uninstall", "--dry-run", name], 180, nil)
        let plan = try UninstallPlan.parse(output.everything, appPath: path)
        // Off the main thread: a large app has tens of thousands of files to look at.
        let reviewed = await Task.detached { [services] in
          Dictionary(
            plan.items.compactMap { item in services.identify(item.path).map { (item.path, $0) } },
            uniquingKeysWith: { first, _ in first })
        }.value
        busy = nil
        update(.uninstall) { $0.phase = .ready }
        askToUninstall(app, plan, reviewed)
      } catch {
        busy = nil
        update(.uninstall) {
          $0.phase = .ready
          $0.message = error is CancellationError ? nil : error.localizedDescription
        }
      }
    }
  }

  private func askToUninstall(
    _ app: MoleRow, _ plan: UninstallPlan, _ reviewed: [String: FileIdentity]
  ) {
    // The window may have closed or moved on while Mole was looking.
    guard tool == .uninstall, tasks[.uninstall] != nil, let path = app.path else { return }
    var message = "\(MoleText.size(plan.bytes)) moves to the Trash, including the app's data."
    if services.isRunning(path) { message += " \(app.title) is open and quits first." }
    if !plan.leftAlone.isEmpty {
      message += " These need an administrator and stay: "
        + plan.leftAlone.map(MoleText.abbreviated).joined(separator: ", ") + "."
    }
    ask(
      "Uninstall \(app.title)?", message,
      lines: plan.items.map {
        MoleText.abbreviated($0.path) + ($0.bytes > 0 ? " · \(MoleText.size($0.bytes))" : "")
      }, button: "Uninstall", .uninstall(app, plan), reviewed: reviewed)
  }

  private func ask(
    _ title: String, _ message: String, lines: [String] = [], button: String, _ operation: Operation,
    reviewed: [String: FileIdentity] = [:]
  ) {
    confirmation = Confirmation(
      tool: tool, title: title, message: message, lines: lines, button: button, operation: operation,
      reviewed: reviewed)
  }

  func cancelConfirmation() { confirmation = nil }

  // MARK: Changing things

  /// Takes the question that was answered, because the dialog may already have cleared `confirmation`.
  func confirm(_ confirmation: Confirmation) {
    self.confirmation = nil
    guard busy == nil else { return }
    switch confirmation.operation {
    case .clean:
      perform(.clean, "Cleaning…") { [self] mole in
        let output = try await services.run(mole, ["clean"], 3600, nil)
        guard output.succeeded else { throw Self.failure(output) }
        let result = CleanPreview.result(output.output)
        return .finished(title: result.title, detail: result.detail)
      }
    case .optimize:
      perform(.optimize, "Optimizing…") { [self] mole in
        let output = try await services.run(mole, ["optimize"], 1800, nil)
        guard let result = OptimizePreview.result(output) else { throw Self.failure(output) }
        return .finished(title: result.title, detail: result.detail)
      }
    case .trash(let rows): trash(rows, in: confirmation.tool, reviewed: confirmation.reviewed)
    case .uninstall(let app, let plan): uninstall(app, plan, reviewed: confirmation.reviewed)
    case .terminal(let arguments): openTerminal(arguments)
    }
  }

  /// Stops the change that is going on. What it already did stays done.
  func stopOperation() { operationTask?.cancel() }

  var hasHomebrew: Bool { services.homebrew() != nil }

  /// Installs Mole with Homebrew, or opens Mole's own installer in Terminal, which asks for a password.
  func installMole() {
    guard !isInstalled, busy == nil else { return }
    let tool = tool
    guard let brew = services.homebrew() else {
      do {
        try services.openTerminal(MoleInstaller.script[0], Array(MoleInstaller.script.dropFirst()))
        update(tool) { $0.message = "Finish installing in Terminal, then press ⌘R here." }
      } catch {
        update(tool) { $0.message = error.localizedDescription }
      }
      return
    }
    tasks[tool]?.cancel()
    busy = tool
    update(tool) {
      $0.phase = .working("Installing Mole with Homebrew…")
      $0.message = nil
    }
    operationTask = Task {
      var problem: String?
      do {
        let output = try await services.run(brew, ["install", "mole"], 1800, nil)
        guard output.succeeded else { throw Self.failure(output) }
        _ = try self.mole()
      } catch { problem = error is CancellationError ? "Stopped." : error.localizedDescription }
      busy = nil
      update(tool) {
        $0.phase = .idle
        $0.message = problem
      }
      if problem == nil, isOpen { show(self.tool) }
    }
  }

  private func updateMole() {
    perform(.update, "Updating Mole…") { [self] mole in
      let output = try await services.run(mole, ["update"], 900, nil)
      guard output.succeeded else { throw Self.failure(output) }
      let old = version
      try await readVersion(mole)
      let name = version.map { "Mole \($0)" } ?? "Mole"
      return .finished(
        title: old == version ? "\(name) Is Up to Date" : "Updated to \(name)",
        detail: old == version ? "" : old.map { "You had \($0)." } ?? "")
    }
  }

  private func perform(
    _ tool: MoleTool, _ title: String, _ work: @escaping @MainActor (String) async throws -> Phase
  ) {
    tasks[tool]?.cancel()
    busy = tool
    update(tool) {
      $0.phase = .working(title)
      $0.message = nil
    }
    operationTask = Task {
      defer { busy = nil }
      do {
        let phase = try await work(try mole())
        update(tool) {
          $0 = Page(phase: phase)
        }
      } catch {
        let reason =
          error is CancellationError ? "Stopped. What was already done stays done." : error.localizedDescription
        update(tool) { $0.phase = .failed(reason) }
      }
    }
  }

  private func trash(_ rows: [MoleRow], in tool: MoleTool, reviewed: [String: FileIdentity]) {
    busy = tool
    update(tool) { $0.phase = .working("Moving to the Trash…") }
    operationTask = Task {
      let result = await Self.trash(rows.compactMap(\.path), reviewed, with: services.trash)
      let gone = rows.filter { result.trashed.contains($0.path ?? "") }
      for row in gone { forget(row) }
      update(tool) { page in
        page.phase = .ready
        page.rows.removeAll { row in gone.contains { $0.id == row.id } }
        switch tool {
        case .purge: page.headline = Self.total(page.rows, "artifact")
        case .installers: page.headline = Self.total(page.rows, "installer")
        default: page.headline = MoleText.size(page.rows.reduce(0) { $0 + $1.bytes })
        }
        let size = MoleText.size(gone.reduce(0) { $0 + $1.bytes })
        page.message = Self.report(
          gone.isEmpty ? nil : "Moved \(Self.count(gone.count, "item")) to the Trash (\(size)).",
          failures: result.failures)
      }
      if tool == .analyze, let folder = folders.last { analyses[folder] = page(.analyze) }
      busy = nil
    }
  }

  /// Keeps the folders already analyzed right after something in them was trashed.
  private func forget(_ gone: MoleRow) {
    guard let path = gone.path else { return }
    for (folder, page) in analyses {
      var page = page
      page.message = nil
      page.rows = page.rows.compactMap { row in
        guard let own = row.path else { return row }
        if own == path || own.hasPrefix(path + "/") { return nil }
        guard path.hasPrefix(own + "/") else { return row }
        var row = row
        row.bytes = max(row.bytes - gone.bytes, 0)
        row.value = MoleText.size(row.bytes)
        return row
      }
      page.headline = MoleText.size(page.rows.reduce(0) { $0 + $1.bytes })
      analyses[folder] = page
    }
  }

  private func uninstall(_ app: MoleRow, _ plan: UninstallPlan, reviewed: [String: FileIdentity]) {
    guard let path = app.path else { return }
    busy = .uninstall
    update(.uninstall) { $0.phase = .working("Uninstalling \(app.title)…") }
    operationTask = Task {
      defer { busy = nil }
      if services.isRunning(path), await !services.quit(path) {
        update(.uninstall) {
          $0.phase = .ready
          $0.message = "\(app.title) didn't quit, so nothing was removed. Quit it and try again."
        }
        return
      }
      // The app goes first: if it can't be moved, its data stays with it.
      let first = await Self.trash([path], reviewed, with: services.trash)
      guard first.failures.isEmpty else {
        update(.uninstall) {
          $0.phase = .ready
          $0.message = Self.report(nil, failures: first.failures)! + " Nothing was removed. Press ⌘T to try in Terminal."
        }
        return
      }
      let rest = await Self.trash(
        plan.items.dropFirst().map(\.path), reviewed, with: services.trash)
      update(.uninstall) { page in
        page.phase = .ready
        page.rows.removeAll { $0.id == app.id }
        page.headline = Self.count(page.rows.count, "app")
        page.message = Self.report("Moved \(app.title) to the Trash.", failures: rest.failures)
      }
    }
  }

  private struct TrashResult: Sendable {
    var trashed: Set<String> = []
    var failures: [String] = []
  }

  /// Runs off the main thread, and stops between two items.
  private nonisolated static func trash(
    _ paths: [String], _ reviewed: [String: FileIdentity],
    with trash: @Sendable (String, FileIdentity?) throws -> Void
  ) async -> TrashResult {
    var result = TrashResult()
    for path in paths {
      do {
        if Task.isCancelled { throw MoleError.failed("You stopped before it was moved.") }
        try trash(path, reviewed[path])
        result.trashed.insert(path)
      } catch {
        result.failures.append("\(MoleText.abbreviated(path)) stays: \(error.localizedDescription)")
      }
    }
    return result
  }

  private static func report(_ success: String?, failures: [String]) -> String? {
    var lines = [success].compactMap { $0 } + failures.prefix(3)
    if failures.count > 3 { lines.append("\(failures.count - 3) more couldn't be moved.") }
    return lines.isEmpty ? nil : lines.joined(separator: "\n")
  }

  // MARK: Terminal

  /// The same job in Terminal, where Mole can ask for a password or a choice.
  var terminalArguments: [String]? {
    switch tool {
    case .status: ["status"]
    case .clean: ["clean"]
    case .optimize: ["optimize"]
    case .uninstall: selected?.uninstallName.flatMap { $0.hasPrefix("-") ? nil : ["uninstall", $0] }
    case .analyze: ["analyze"] + (folders.last.map { [$0] } ?? [])
    case .purge: ["purge"]
    case .installers: ["installer"]
    case .update: ["update"]
    }
  }

  func openTerminal() {
    guard let arguments = terminalArguments else { return }
    openTerminal(arguments)
  }

  private func openTerminal(_ arguments: [String]) {
    do {
      try services.openTerminal(try mole(), arguments)
      update(tool) { $0.message = "Continue in Terminal, then press ⌘R here." }
    } catch {
      update(tool) { $0.message = error.localizedDescription }
    }
  }

  // MARK: Words

  private static func count(_ number: Int, _ noun: String) -> String {
    "\(number) \(noun)\(number == 1 ? "" : "s")"
  }

  private static func total(_ rows: [MoleRow], _ noun: String) -> String {
    guard !rows.isEmpty else { return "No \(noun)s found" }
    return "\(MoleText.size(rows.reduce(0) { $0 + $1.bytes })) · \(count(rows.count, noun))"
  }
}
