import CryptoKit
import Darwin
import Foundation

struct EntryName: Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) throws {
        let components = rawValue.split(separator: "/", omittingEmptySubsequences: false)
        guard !rawValue.utf8.contains(0),
              components.allSatisfy({
                  !$0.isEmpty && $0 != "." && $0 != ".." && !Self.isReserved($0)
              }) else {
            throw StoreError.invalidEntryName
        }
        self.rawValue = rawValue
    }

    fileprivate static func isReserved(_ component: some StringProtocol) -> Bool {
        let name = component.lowercased()
        return name == ".git" || name == ".extensions"
    }
}

struct StoreConfiguration: Sendable {
    let rootPath: String
    let executableSearchPaths: String
    let environment: [String: String]

    init(
        rootPath: String = "~/.password-store/",
        executableSearchPaths: String = "/opt/homebrew/bin",
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.rootPath = rootPath
        self.executableSearchPaths = executableSearchPaths
        self.environment = environment
    }
}

struct StoreEntryRevision: Hashable, Sendable {
    fileprivate let path: String
    fileprivate let device: Int32
    fileprivate let inode: UInt64
    fileprivate let changeSeconds: Int
    fileprivate let changeNanoseconds: Int
    fileprivate let modifiedSeconds: Int
    fileprivate let modifiedNanoseconds: Int
    fileprivate let size: Int64

    init(file: URL, metadata: stat) {
        path = file.path
        device = metadata.st_dev
        inode = metadata.st_ino
        changeSeconds = metadata.st_ctimespec.tv_sec
        changeNanoseconds = metadata.st_ctimespec.tv_nsec
        modifiedSeconds = metadata.st_mtimespec.tv_sec
        modifiedNanoseconds = metadata.st_mtimespec.tv_nsec
        size = metadata.st_size
    }

    fileprivate func matchesMovedFile(_ other: StoreEntryRevision) -> Bool {
        device == other.device && inode == other.inode && size == other.size
            && modifiedSeconds == other.modifiedSeconds && modifiedNanoseconds == other.modifiedNanoseconds
    }
}

enum StoreError: LocalizedError, Equatable, Sendable {
    case invalidEntryName
    case invalidPassword
    case inaccessibleStore
    case unsafePath
    case missingEntry
    case entryChanged
    case cannotReadEntry
    case decryptionFailed
    case destinationExists
    case missingExecutable
    case processFailed
    case processTimedOut
    case gitFailed
    case moveIncomplete
    case moveRecovered(URL)
    case deleteRecovered(URL)

    var errorDescription: String? {
        switch self {
        case .invalidEntryName: "Enter a store-relative entry name without empty or reserved path components."
        case .invalidPassword: "Enter a nonempty password on a single line."
        case .inaccessibleStore: "The password store is unavailable. Check the configured directory and its permissions."
        case .unsafePath: "The entry path crosses a symbolic link or contains an unsupported file."
        case .missingEntry: "The entry is missing from this password store."
        case .entryChanged: "The entry changed. Reopen it and try again."
        case .cannotReadEntry: "Could not read this entry. Check the store and reopen it."
        case .decryptionFailed: "Could not decrypt this entry. Check your GPG configuration."
        case .destinationExists: "An entry or folder already exists at that destination."
        case .missingExecutable: "A required executable was not found. Check the configured search paths."
        case .processFailed: "A password store command could not run successfully."
        case .processTimedOut: "The password store command timed out."
        case .gitFailed: "The store changed. Git could not record the change."
        case .moveIncomplete: "The move stopped before the original could be safely removed. Check both entries."
        case .moveRecovered(let file): "The new entry was saved. The original ciphertext was preserved at \(file.path)."
        case .deleteRecovered(let file): "The entry could not be deleted safely. Its ciphertext was preserved at \(file.path)."
        }
    }
}

struct PasswordStore: Sendable {
    private static let mutations = StoreMutationGate()

    let rootIdentity: URL
    private let executablePaths: [String]
    private let environment: [String: String]

    nonisolated static func stableEntryID(_ entry: EntryName, in root: URL) -> String {
        var identity = Data(root.path.utf8)
        identity.append(0)
        identity.append(contentsOf: entry.rawValue.utf8)
        let digest = SHA256.hash(data: identity)
        return "entry/" + digest.map { String(format: "%02x", $0) }.joined()
    }

    init(configuration: StoreConfiguration) throws {
        let expandedPath = (configuration.rootPath as NSString).expandingTildeInPath
        guard expandedPath.hasPrefix("/"), !expandedPath.utf8.contains(0) else {
            throw StoreError.inaccessibleStore
        }
        let root = URL(fileURLWithPath: expandedPath, isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
              isDirectory.boolValue, FileManager.default.isReadableFile(atPath: root.path) else {
            throw StoreError.inaccessibleStore
        }
        rootIdentity = root
        let paths = configuration.executableSearchPaths + ":" + (configuration.environment["PATH"] ?? "")
            + ":/usr/bin:/bin:/usr/sbin:/sbin"
        executablePaths = paths.split(separator: ":")
            .map { (String($0) as NSString).expandingTildeInPath }
            .filter { $0.hasPrefix("/") && !$0.utf8.contains(0) }
        var environment = configuration.environment
        environment["PATH"] = executablePaths.joined(separator: ":")
        environment["PASSWORD_STORE_DIR"] = root.path + "/."
        self.environment = environment
    }

    func entries() throws -> [EntryName] {
        guard try fileKind(at: rootIdentity) == .directory else {
            throw StoreError.inaccessibleStore
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        var enumerationFailed = false
        guard let items = FileManager.default.enumerator(
            at: rootIdentity,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in
                enumerationFailed = true
                return false
            }
        ) else {
            throw StoreError.inaccessibleStore
        }
        let rootComponents = rootIdentity.pathComponents
        var entries: [EntryName] = []
        for case let file as URL in items {
            let component = file.lastPathComponent
            if EntryName.isReserved(component) {
                if file.hasDirectoryPath { items.skipDescendants() }
                continue
            }
            guard component.hasSuffix(".gpg") else { continue }
            guard let resources = try? file.resourceValues(forKeys: Set(keys)) else {
                throw StoreError.inaccessibleStore
            }
            guard resources.isRegularFile == true, resources.isSymbolicLink != true else { continue }
            let components = file.standardizedFileURL.pathComponents
            guard components.starts(with: rootComponents) else { continue }
            let relative = components.dropFirst(rootComponents.count).joined(separator: "/")
            if let name = try? EntryName(rawValue: String(relative.dropLast(4))) {
                entries.append(name)
            }
        }
        guard !enumerationFailed else { throw StoreError.inaccessibleStore }
        return entries.sorted { $0.rawValue.localizedStandardCompare($1.rawValue) == .orderedAscending }
    }

    func entryFile(for name: EntryName) throws -> URL {
        let file = try entryTarget(for: name)
        switch try fileKind(at: file) {
        case .regular: return file
        case nil, .directory: throw StoreError.missingEntry
        default: throw StoreError.unsafePath
        }
    }

    func entryRevision(for name: EntryName) throws -> StoreEntryRevision {
        try revision(of: entryFile(for: name))
    }

    func insert(_ name: EntryName, password: String, metadata: String = "") async throws {
        guard !password.isEmpty, !password.contains(where: \.isNewline) else {
            throw StoreError.invalidPassword
        }
        let input = Data((password + "\n" + metadata).utf8)
        try await createEntry(name, arguments: ["insert", "--multiline", "--"], input: input)
    }

    func generate(_ name: EntryName) async throws {
        try await createEntry(name, arguments: ["generate", "--"])
    }

    func rename(
        _ source: EntryName,
        to destination: EntryName,
        passphrase: @Sendable () async throws -> String? = { nil }
    ) async throws {
        try await Self.mutations.perform {
            let oldFile = try entryFile(for: source)
            let original = try revision(of: oldFile)
            let newFile = try moveDestination(for: destination)
            let stage = try await staging(for: destination, destination: newFile)
            defer { stage.remove() }
            do {
                let contents = try await readEntry(source, matching: original, passphrase: passphrase)
                try await writeStage(stage, arguments: ["insert", "--multiline", "--"], input: contents.plaintext)
            }
            guard try entryRevision(for: source) == original else { throw StoreError.entryChanged }
            try Task.checkCancellation()
            let target = try moveDestination(for: destination)
            let written = try revision(of: stage.file)
            try stage.publish(to: target)

            switch removeOriginal(source, at: oldFile, matching: original, preserving: (target, written)) {
            case .removed:
                try await recordGitChanges(
                    [target],
                    removing: [oldFile],
                    message: "Rename \(source.rawValue) to \(destination.rawValue)."
                )
            case .changed, .retained:
                if matchesPublishedEntry(written, at: target) {
                    try? await recordGitChanges([target], message: "Add \(destination.rawValue) to store.")
                }
                throw StoreError.moveIncomplete
            case .recovered(let file):
                if matchesPublishedEntry(written, at: target) {
                    try? await recordGitChanges([target], message: "Add \(destination.rawValue) to store.")
                }
                throw StoreError.moveRecovered(file)
            }
        }
    }

    func delete(_ name: EntryName, ifUnchangedSince revision: StoreEntryRevision? = nil) async throws {
        try await Self.mutations.perform {
            let file = try entryFile(for: name)
            let current = try self.revision(of: file)
            if let revision, revision != current { throw StoreError.entryChanged }
            try Task.checkCancellation()
            switch removeOriginal(name, at: file, matching: current) {
            case .removed:
                try await recordGitChanges([], removing: [file], message: "Remove \(name.rawValue) from store.")
            case .changed: throw StoreError.entryChanged
            case .retained: throw StoreError.processFailed
            case .recovered(let recovery): throw StoreError.deleteRecovered(recovery)
            }
        }
    }

    func run(
        executables: [String],
        arguments: [String],
        input: Data? = nil,
        captureOutput: Bool = true,
        timeout: Duration = .seconds(60)
    ) async throws -> SubprocessResult {
        try await launch(
            executables: executables,
            arguments: arguments,
            environment: environment,
            input: input,
            captureOutput: captureOutput,
            timeout: timeout
        )
    }

    private func launch(
        executables: [String],
        arguments: [String],
        environment: [String: String],
        input: Data? = nil,
        captureOutput: Bool,
        timeout: Duration = .seconds(60)
    ) async throws -> SubprocessResult {
        try Task.checkCancellation()
        for executable in executables {
            for directory in executablePaths {
                let file = URL(fileURLWithPath: directory, isDirectory: true)
                    .appendingPathComponent(executable, isDirectory: false)
                var isDirectory = ObjCBool(false)
                guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory),
                      !isDirectory.boolValue, FileManager.default.isExecutableFile(atPath: file.path) else {
                    continue
                }
                return try await StoreSubprocess(
                    executable: file,
                    arguments: arguments,
                    environment: environment,
                    input: input,
                    captureOutput: captureOutput,
                    timeout: timeout
                ).run()
            }
        }
        throw StoreError.missingExecutable
    }

    private func pass(_ arguments: [String], input: Data? = nil) async throws -> SubprocessResult {
        try await run(executables: ["pass"], arguments: arguments, input: input, captureOutput: false)
    }

    private func createEntry(_ name: EntryName, arguments: [String], input: Data? = nil) async throws {
        try await Self.mutations.perform {
            let file = try availableDestination(for: name)
            let stage = try await staging(for: name, destination: file)
            defer { stage.remove() }
            try await writeStage(stage, arguments: arguments, input: input)
            try Task.checkCancellation()
            let target = try availableDestination(for: name)
            try stage.publish(to: target)
            try await recordGitChanges([target], message: "Add \(name.rawValue) to store.")
        }
    }

    private func moveDestination(for name: EntryName) throws -> URL {
        let file = try availableDestination(for: name)
        switch try fileKind(at: file.deletingPathExtension()) {
        case .directory: throw StoreError.destinationExists
        case .symbolicLink: throw StoreError.unsafePath
        default: return file
        }
    }

    private func writeStage(_ stage: StoreStaging, arguments: [String], input: Data?) async throws {
        let result = try await pass(arguments + [stage.entryName], input: input)
        guard result.exitCode == 0, try fileKind(at: stage.file) == .regular else {
            throw StoreError.processFailed
        }
    }

    private enum RemovalOutcome {
        case removed
        case changed
        case retained
        case recovered(URL)
    }

    private func matchesPublishedEntry(_ expected: StoreEntryRevision, at file: URL) -> Bool {
        guard let current = try? revision(of: file) else { return false }
        return expected.matchesMovedFile(current)
    }

    private func removeOriginal(
        _ name: EntryName,
        at original: URL,
        matching revision: StoreEntryRevision,
        preserving destination: (file: URL, revision: StoreEntryRevision)? = nil
    ) -> RemovalOutcome {
        do {
            guard try entryRevision(for: name) == revision else { return .changed }
            let holding = try StoreStaging(parent: original.deletingLastPathComponent(), name: name)
            var keepHolding = false
            defer { if !keepHolding { holding.remove() } }
            try FileManager.default.createDirectory(at: holding.storage, withIntermediateDirectories: false)
            try StoreStaging.move(original, to: holding.file)
            do {
                guard try revision.matchesMovedFile(self.revision(of: holding.file)) else {
                    throw StoreError.entryChanged
                }
                if let destination, !matchesPublishedEntry(destination.revision, at: destination.file) {
                    throw StoreError.entryChanged
                }
                try FileManager.default.removeItem(at: holding.file)
                return .removed
            } catch {
                let outcome: RemovalOutcome = (error as? StoreError) == .entryChanged ? .changed : .retained
                do {
                    try StoreStaging.move(holding.file, to: original)
                    return outcome
                } catch {
                    let recovery = original.deletingLastPathComponent()
                        .appendingPathComponent("Recovered-\(UUID().uuidString).gpg", isDirectory: false)
                    do {
                        try StoreStaging.move(holding.file, to: recovery)
                        return .recovered(recovery)
                    } catch {
                        keepHolding = true
                        return .recovered(holding.file)
                    }
                }
            }
        } catch {
            return .retained
        }
    }

    private func staging(for name: EntryName, destination: URL) async throws -> StoreStaging {
        let parent = destination.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: parent,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw StoreError.processFailed
        }
        _ = try entryTarget(for: name)
        let stage: StoreStaging
        do {
            stage = try StoreStaging(parent: parent, name: name)
        } catch {
            throw StoreError.processFailed
        }
        do {
            if let result = try await git(["init", "--quiet", "--bare", "--template=", stage.storage.path]) {
                guard result.exitCode == 0 else { throw StoreError.processFailed }
            } else {
                try FileManager.default.createDirectory(at: stage.storage, withIntermediateDirectories: false)
            }
            return stage
        } catch {
            stage.remove()
            if error is CancellationError { throw error }
            throw StoreError.processFailed
        }
    }

    private func git(_ arguments: [String], captureOutput: Bool = false) async throws -> SubprocessResult? {
        var gitEnvironment = environment
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_NAMESPACE", "GIT_INDEX_FILE", "GIT_INDEX_VERSION",
                    "GIT_OBJECT_DIRECTORY", "GIT_COMMON_DIR"] {
            gitEnvironment.removeValue(forKey: key)
        }
        gitEnvironment["GIT_CEILING_DIRECTORIES"] = rootIdentity.deletingLastPathComponent()
            .resolvingSymlinksInPath().path
        do {
            return try await launch(
                executables: ["git"],
                arguments: ["--literal-pathspecs"] + arguments,
                environment: gitEnvironment,
                captureOutput: captureOutput
            )
        } catch StoreError.missingExecutable {
            return nil
        }
    }

    private func recordGitChanges(_ files: [URL], removing removedFiles: [URL] = [], message: String) async throws {
        do {
            var paths: [String: [String]] = [:]
            for file in files + removedFiles {
                let parent = file.deletingLastPathComponent()
                guard let location = try await git(["-C", parent.path, "rev-parse", "--show-toplevel"], captureOutput: true),
                      location.exitCode == 0,
                      let line = String(data: location.output, encoding: .utf8), line.hasSuffix("\n") else {
                    continue
                }
                let repository = URL(fileURLWithPath: String(line.dropLast()), isDirectory: true)
                    .resolvingSymlinksInPath().standardizedFileURL
                guard repository.pathComponents.starts(with: rootIdentity.pathComponents) else { continue }
                if removedFiles.contains(file) {
                    guard try fileKind(at: file) == nil,
                          try await git(["-C", repository.path, "ls-files", "--error-unmatch", "--", file.path])?.exitCode == 0 else {
                        continue
                    }
                }
                paths[repository.path, default: []].append(file.path)
            }
            for (repository, changedPaths) in paths {
                let location = ["-C", repository]
                guard try await git(location + ["add", "--all", "--"] + changedPaths)?.exitCode == 0 else {
                    throw StoreError.gitFailed
                }
                let diff = try await git(location + ["diff", "--cached", "--quiet", "--"] + changedPaths)
                if diff?.exitCode == 0 { continue }
                guard diff?.exitCode == 1 else { throw StoreError.gitFailed }
                let signing = try await git(location + ["config", "--bool", "--get", "pass.signcommits"], captureOutput: true)
                let sign = signing?.output == Data("true\n".utf8) ? ["-S"] : []
                guard try await git(location + ["commit"] + sign + ["--only", "-m", message, "--"] + changedPaths)?.exitCode == 0 else {
                    throw StoreError.gitFailed
                }
            }
        } catch {
            throw StoreError.gitFailed
        }
    }

    private func availableDestination(for name: EntryName) throws -> URL {
        let file = try entryTarget(for: name)
        switch try fileKind(at: file) {
        case nil: return file
        case .symbolicLink, .other: throw StoreError.unsafePath
        default: throw StoreError.destinationExists
        }
    }

    private func entryTarget(for name: EntryName) throws -> URL {
        guard try fileKind(at: rootIdentity) == .directory else {
            throw StoreError.inaccessibleStore
        }
        let components = name.rawValue.split(separator: "/")
        var directory = rootIdentity
        for component in components.dropLast() {
            directory.appendPathComponent(String(component), isDirectory: true)
            switch try fileKind(at: directory) {
            case .directory, nil: break
            default: throw StoreError.unsafePath
            }
        }
        return directory.appendingPathComponent(String(components.last!) + ".gpg", isDirectory: false)
    }

    private enum FileKind: Equatable {
        case regular
        case directory
        case symbolicLink
        case other
    }

    private func fileKind(at url: URL) throws -> FileKind? {
        guard let metadata = try fileMetadata(at: url) else { return nil }
        switch metadata.st_mode & S_IFMT {
        case S_IFREG: return .regular
        case S_IFDIR: return .directory
        case S_IFLNK: return .symbolicLink
        default: return .other
        }
    }

    private func revision(of file: URL) throws -> StoreEntryRevision {
        guard let metadata = try fileMetadata(at: file),
              metadata.st_mode & S_IFMT == S_IFREG else {
            throw StoreError.entryChanged
        }
        return StoreEntryRevision(file: file, metadata: metadata)
    }

    private func fileMetadata(at url: URL) throws -> stat? {
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0 else {
            if errno == ENOENT { return nil }
            throw StoreError.inaccessibleStore
        }
        return metadata
    }
}
