import Darwin
import Foundation
import XCTest
@testable import PasswordStoreExtension

final class StoreTests: XCTestCase {
    func testStoreListsNestedEntryNamesAlphabeticallyWithoutDecrypting() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("Places.gpg/Portal.gpg", in: root)
        try write("Archive.gpg", in: root)
        try write("not-an-entry.txt", in: root)

        let store = try PasswordStore(configuration: StoreConfiguration(rootPath: root.path))

        XCTAssertEqual(try store.entries().map(\.rawValue), ["Archive", "Places.gpg/Portal"])
    }

    func testStoreRejectsEntryPathsThatCrossSymbolicLinks() throws {
        let root = try makeTemporaryDirectory()
        let outside = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { try? FileManager.default.removeItem(at: outside) }
        try write("dummy.gpg", in: outside)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("external"),
            withDestinationURL: outside
        )
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("link.gpg"),
            withDestinationURL: outside.appendingPathComponent("dummy.gpg")
        )

        let store = try PasswordStore(configuration: StoreConfiguration(rootPath: root.path))

        for path in ["external/dummy", "link"] {
            let name = try EntryName(rawValue: path)
            XCTAssertThrowsError(try store.entryFile(for: name))
        }
    }

    func testStoreProcessDeliversStdinAndEOFWhileCapturingOutput() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try PasswordStore(configuration: StoreConfiguration(rootPath: root.path))
        let input = Data(String(repeating: " dummy line \n", count: 20_000).utf8)

        let result = try await store.run(executables: ["cat"], arguments: [], input: input)

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.output, input)
    }

    func testStoreRejectsRenameToAnExistingDirectoryWithoutMovingTheEntry() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("Old.gpg", in: root)
        try write("New/Other.gpg", in: root)
        let store = try PasswordStore(configuration: StoreConfiguration(rootPath: root.path))

        do {
            try await store.rename(EntryName(rawValue: "Old"), to: EntryName(rawValue: "New"))
            XCTFail("Expected the existing directory to block the rename")
        } catch StoreError.destinationExists {
            XCTAssertEqual(try store.entries().map(\.rawValue), ["New/Other", "Old"])
        }
    }

    func testStoreRejectsInsertAtAnExistingEntry() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("Account.gpg", in: root)
        let store = try PasswordStore(configuration: StoreConfiguration(rootPath: root.path))

        do {
            try await store.insert(EntryName(rawValue: "Account"), password: "dummy replacement")
            XCTFail("Expected the existing entry to block the insert")
        } catch StoreError.destinationExists {
            XCTAssertEqual(try store.entries().map(\.rawValue), ["Account"])
        }
    }

    func testInsertKeepsAnOptionLikeEntryPathInOnePassOperand() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let executables = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: executables) }
        let folder = "-dash O'Brien $literal ; fixture"
        try writeExecutable(
            "pass",
            """
            test "$#" -eq 4 && test "$1" = insert && test "$2" = --multiline && test "$3" = -- || exit 1
            test "${4%%/*}" = "$FIXTURE_FOLDER" || exit 1
            /bin/cat > "$PASSWORD_STORE_DIR/$4.gpg"
            """,
            in: executables
        )
        let store = try PasswordStore(configuration: StoreConfiguration(
            rootPath: root.path,
            executableSearchPaths: executables.path,
            environment: ["FIXTURE_FOLDER": folder]
        ))
        let name = try EntryName(rawValue: folder + "/Demo")
        try await store.insert(name, password: "  dummy credential  ", metadata: "User: dummy")
        XCTAssertEqual(try store.entries(), [name])
        XCTAssertEqual(try Data(contentsOf: store.entryFile(for: name)), Data("  dummy credential  \nUser: dummy".utf8))
    }

    func testStoreReportsMissingPassWhenGenerating() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try PasswordStore(configuration: StoreConfiguration(
            rootPath: root.path,
            executableSearchPaths: root.path,
            environment: [:]
        ))

        do {
            try await store.generate(EntryName(rawValue: "Account"))
            XCTFail("Expected a missing executable error")
        } catch StoreError.missingExecutable {
            XCTAssertEqual(try store.entries(), [])
        }
    }

    func testStoreKeepsAnEmptyRootAfterDeletingItsLastEntry() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("nested/dummy.gpg", in: root)
        let store = try PasswordStore(configuration: StoreConfiguration(rootPath: root.path))

        try await store.delete(EntryName(rawValue: "nested/dummy"))

        XCTAssertEqual(try store.entries(), [])
    }

    func testStoreFindsHiddenEntriesWhileIgnoringInternalDirectories() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(".private/-site.gpg", in: root)
        try write(".git/dummy.gpg", in: root)
        try write(".extensions/dummy.gpg", in: root)
        let store = try PasswordStore(configuration: StoreConfiguration(rootPath: root.path))
        let name = try EntryName(rawValue: ".private/-site")

        XCTAssertEqual(try store.entries(), [name])
        XCTAssertThrowsError(try EntryName(rawValue: ".git/dummy"))
        XCTAssertThrowsError(try EntryName(rawValue: ".extensions/dummy"))
    }

    func testStoreProcessTimesOutInsteadOfWaitingIndefinitely() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try PasswordStore(configuration: StoreConfiguration(rootPath: root.path))

        do {
            _ = try await store.run(executables: ["sleep"], arguments: ["1"], timeout: .milliseconds(50))
            XCTFail("Expected the process to time out")
        } catch StoreError.processTimedOut {
        }
    }

    func testStoreDeletePreservesAnEntryReplacedSinceReview() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("Account.gpg", in: root)
        let store = try PasswordStore(configuration: StoreConfiguration(rootPath: root.path))
        let name = try EntryName(rawValue: "Account")
        let revision = try store.entryRevision(for: name)
        let replacement = Data("dummy fixture".utf8)
        try replacement.write(to: store.entryFile(for: name), options: .atomic)

        do {
            try await store.delete(name, ifUnchangedSince: revision)
            XCTFail("Expected the replacement entry to remain in the store")
        } catch StoreError.entryChanged {
            XCTAssertEqual(try Data(contentsOf: store.entryFile(for: name)), replacement)
        }
    }

    func testStoreProcessCanBeCancelled() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try PasswordStore(configuration: StoreConfiguration(rootPath: root.path))
        let pending = Task {
            try await store.run(executables: ["sleep"], arguments: ["1"])
        }
        try await Task.sleep(for: .milliseconds(50))
        pending.cancel()

        do {
            _ = try await pending.value
            XCTFail("Expected the process to be cancelled")
        } catch is CancellationError {
        }
    }

    func testStoreSerializesConflictingDeletesAcrossStoreInstances() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("Account.gpg", in: root)
        let configuration = StoreConfiguration(rootPath: root.path)
        let stores = try [
            PasswordStore(configuration: configuration),
            PasswordStore(configuration: configuration),
        ]
        let name = try EntryName(rawValue: "Account")

        let deleted = try await withThrowingTaskGroup(of: Bool.self) { group in
            for store in stores {
                group.addTask {
                    do {
                        try await store.delete(name)
                        return true
                    } catch StoreError.missingEntry {
                        return false
                    }
                }
            }
            var deleted = 0
            for try await success in group where success {
                deleted += 1
            }
            return deleted
        }
        XCTAssertEqual(deleted, 1)
    }

    func testStoreGeneratePreservesAnEntryWrittenByAnOutsideProcessDuringEncryption() async throws {
        let root = try makeTemporaryDirectory()
        let executables = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { try? FileManager.default.removeItem(at: executables) }
        try writeExecutable(
            "pass",
            """
            for name do :; done
            printf 'outside fixture' > "$PASSWORD_STORE_DIR/Account.gpg"
            printf 'generated fixture' > "$PASSWORD_STORE_DIR/$name.gpg"
            """,
            in: executables
        )
        let store = try PasswordStore(configuration: StoreConfiguration(
            rootPath: root.path,
            executableSearchPaths: executables.path
        ))
        let name = try EntryName(rawValue: "Account")

        do {
            try await store.generate(name)
            XCTFail("Expected the outside entry to block publication")
        } catch StoreError.destinationExists {
            XCTAssertEqual(try Data(contentsOf: store.entryFile(for: name)), Data("outside fixture".utf8))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["Account.gpg"])
        }
    }

    func testStoreMovePreservesBothEntriesWhenAnOutsideWriterClaimsTheDestination() async throws {
        let root = try makeTemporaryDirectory()
        let executables = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { try? FileManager.default.removeItem(at: executables) }
        try write("Origin.gpg", in: root)
        try writeExecutable("gpg2", "exec /bin/cat", in: executables)
        try writeExecutable(
            "pass",
            """
            for name do :; done
            printf 'outside fixture' > "$PASSWORD_STORE_DIR/Destination.gpg"
            if [ "$1" = "mv" ]; then
                /bin/mv "$PASSWORD_STORE_DIR/Origin.gpg" "$PASSWORD_STORE_DIR/$name.gpg"
            else
                /bin/cat > "$PASSWORD_STORE_DIR/$name.gpg"
            fi
            """,
            in: executables
        )
        let store = try PasswordStore(configuration: StoreConfiguration(
            rootPath: root.path,
            executableSearchPaths: executables.path
        ))
        let origin = try EntryName(rawValue: "Origin")
        let destination = try EntryName(rawValue: "Destination")

        do {
            try await store.rename(origin, to: destination)
            XCTFail("Expected the outside destination to block the move")
        } catch StoreError.destinationExists {
            XCTAssertEqual(try Data(contentsOf: store.entryFile(for: origin)), Data("dummy fixture".utf8))
            XCTAssertEqual(try Data(contentsOf: store.entryFile(for: destination)), Data("outside fixture".utf8))
        }
    }

    func testStoreDeleteCommitsOnlyTheConfirmedEntryAndPreservesTheOtherStagedFile() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("Account.gpg", in: root)
        let environment = [
            "HOME": root.path,
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "Tuna Fixture",
            "GIT_AUTHOR_EMAIL": "fixture@tuna.invalid",
            "GIT_COMMITTER_NAME": "Tuna Fixture",
            "GIT_COMMITTER_EMAIL": "fixture@tuna.invalid",
        ]
        let store = try PasswordStore(configuration: StoreConfiguration(rootPath: root.path, environment: environment))
        func git(_ arguments: [String]) async throws -> String {
            let result = try await store.run(executables: ["git"], arguments: ["-C", root.path] + arguments)
            guard result.exitCode == 0 else { throw StoreError.gitFailed }
            return String(decoding: result.output, as: UTF8.self)
        }

        do {
            _ = try await git(["init", "--quiet"])
        } catch StoreError.missingExecutable {
            throw XCTSkip("This test requires Git")
        }
        _ = try await git(["add", "--", "Account.gpg"])
        _ = try await git(["commit", "--quiet", "-m", "Fixture entry"])
        try write("unrelated.txt", in: root)
        _ = try await git(["add", "--", "unrelated.txt"])
        let name = try EntryName(rawValue: "Account")
        let reviewed = try store.entryRevision(for: name)

        try await store.delete(name, ifUnchangedSince: reviewed)

        let committed = try await git(["diff-tree", "--no-commit-id", "--name-only", "-r", "HEAD"])
        let staged = try await git(["diff", "--cached", "--name-only"])
        XCTAssertEqual(committed, "Account.gpg\n")
        XCTAssertEqual(staged, "unrelated.txt\n")
    }

    func testStorePreservesBothCopiesWhenItCannotSafelyRemoveTheOriginal() async throws {
        try XCTSkipIf(geteuid() == 0, "This test requires filesystem permissions to apply")
        let root = try makeTemporaryDirectory()
        let executables = try makeTemporaryDirectory()
        let sourceDirectory = root.appendingPathComponent("Origin", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        defer { try? FileManager.default.removeItem(at: executables) }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sourceDirectory.path) }
        try write("Origin/Account.gpg", in: root)
        try writeExecutable("gpg2", "exec /bin/cat", in: executables)
        try writeExecutable(
            "pass",
            """
            for name do :; done
            /bin/cat > "$PASSWORD_STORE_DIR/$name.gpg"
            /bin/chmod 0555 "$PASSWORD_STORE_DIR/Origin"
            """,
            in: executables
        )
        let store = try PasswordStore(configuration: StoreConfiguration(
            rootPath: root.path,
            executableSearchPaths: executables.path
        ))
        let source = try EntryName(rawValue: "Origin/Account")
        let target = try EntryName(rawValue: "Destination")

        do {
            try await store.rename(source, to: target)
            XCTFail("Expected partial move to be reported")
        } catch StoreError.moveIncomplete {
            let original = try Data(contentsOf: store.entryFile(for: source))
            let copy = try Data(contentsOf: store.entryFile(for: target))
            XCTAssertEqual(original, Data("dummy fixture".utf8))
            XCTAssertEqual(copy, original)
        }
    }

    func testStoreMoveFeedsExactDecryptedBytesToDestinationEncryption() async throws {
        let root = try makeTemporaryDirectory()
        let executables = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { try? FileManager.default.removeItem(at: executables) }
        let bytes = Data([32, 32, 10, 0, 0xFF, 13, 10, 32])
        try bytes.write(to: root.appendingPathComponent("Origin.gpg"))
        try writeExecutable("gpg2", "exec /bin/cat", in: executables)
        try writeExecutable(
            "pass",
            """
            for name do :; done
            /bin/cat > "$PASSWORD_STORE_DIR/$name.gpg"
            """,
            in: executables
        )
        let store = try PasswordStore(configuration: StoreConfiguration(
            rootPath: root.path,
            executableSearchPaths: executables.path
        ))
        let origin = try EntryName(rawValue: "Origin")
        let destination = try EntryName(rawValue: "Archive/Destination")

        try await store.rename(origin, to: destination)

        XCTAssertEqual(try Data(contentsOf: store.entryFile(for: destination)), bytes)
        XCTAssertEqual(try store.entries(), [destination])
    }

    func testStorePreservesOriginalWhenDestinationEncryptionFailsAfterWriting() async throws {
        let root = try makeTemporaryDirectory()
        let executables = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { try? FileManager.default.removeItem(at: executables) }
        try write("Origin.gpg", in: root)
        try writeExecutable("gpg2", "exec /bin/cat", in: executables)
        try writeExecutable(
            "pass",
            """
            for name do :; done
            /bin/cat > "$PASSWORD_STORE_DIR/$name.gpg"
            exit 1
            """,
            in: executables
        )
        let store = try PasswordStore(configuration: StoreConfiguration(
            rootPath: root.path,
            executableSearchPaths: executables.path
        ))
        let origin = try EntryName(rawValue: "Origin")
        let destination = try EntryName(rawValue: "Destination")

        do {
            try await store.rename(origin, to: destination)
            XCTFail("Expected encryption failure to abort publication")
        } catch StoreError.processFailed {
            XCTAssertEqual(try Data(contentsOf: store.entryFile(for: origin)), Data("dummy fixture".utf8))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["Origin.gpg"])
        }
    }

    private func writeExecutable(_ name: String, _ body: String, in directory: URL) throws {
        let script = directory.appendingPathComponent(name)
        try Data(("#!/bin/sh\n" + body + "\n").utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private func write(_ relativePath: String, in root: URL) throws {
        let file = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("dummy fixture".utf8).write(to: file)
    }
}
