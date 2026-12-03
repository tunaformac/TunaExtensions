import Foundation
import XCTest
@testable import PasswordStoreExtension

final class PassIntegrationTests: XCTestCase {
    func testRealPassLifecycleUsesOnlyTheConfiguredStore() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TUNA_PASSWORD_STORE_INTEGRATION_TESTS"] == "1",
                          "Enable the local pass and GPG integration tests explicitly.")

        let fixture = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("tuna-pass-\(UUID().uuidString)", isDirectory: true)
        let keys = fixture.appendingPathComponent("keys", isDirectory: true)
        let selected = fixture.appendingPathComponent("selected", isDirectory: true)
        let other = fixture.appendingPathComponent("default", isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: fixture) }
        for directory in [keys, selected, other] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        let recipient = "Tuna Fixture <fixture@tuna.invalid>"
        for directory in [selected, other] {
            try Data("fixture@tuna.invalid\n".utf8).write(to: directory.appendingPathComponent(".gpg-id"))
        }
        let store = try PasswordStore(configuration: StoreConfiguration(
            rootPath: selected.path,
            executableSearchPaths: "/opt/homebrew/bin:/usr/local/bin",
            environment: [
                "HOME": fixture.path,
                "GNUPGHOME": keys.path,
                "PASSWORD_STORE_DIR": other.path,
                "PASSWORD_STORE_GENERATED_LENGTH": "19",
                "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            ]
        ))
        let agentControl = ["--homedir", keys.path, "--kill", "gpg-agent"]
        var phase = "generating the disposable key"
        do {
            let key = try await store.run(
                executables: ["gpg"],
                arguments: ["--batch", "--pinentry-mode", "loopback", "--passphrase-fd", "0", "--quick-gen-key", recipient, "rsa2048", "encr", "1d"],
                input: Data([0x0a]), captureOutput: false, timeout: .seconds(15)
            )
            guard key.exitCode == 0 else { throw StoreError.processFailed }
            let original = try EntryName(rawValue: "Demo/O'Brien portal")
            let moved = try EntryName(rawValue: "Archive/Portal")
            let generated = try EntryName(rawValue: "Demo/Generated")
            let password = "  fixture line with spaces  "
            let metadata = "User: dummy\nNotes: retry: later\notpauth://totp/Demo?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
            phase = "inserting the entry"
            try await store.insert(original, password: password, metadata: metadata)
            XCTAssertEqual(try store.entries(), [original])
            let fields = EntryFields(store: store, clock: { Date(timeIntervalSince1970: 59) })
            phase = "opening the entry"
            let offered = try await fields.open(original)
            let secret = try XCTUnwrap(offered.first { $0.handle.role == .password })
            let token = try XCTUnwrap(offered.first { $0.handle.role == .otp })
            let notes = try XCTUnwrap(offered.first { $0.label == "Notes" })
            phase = "resolving the password and metadata"
            let delivered = try await fields.resolve(secret.handle)
            let code = try await fields.resolve(token.handle)
            let note = try await fields.resolve(notes.handle)
            XCTAssertTrue(delivered == password && code == "287082" && note == "retry: later")
            phase = "generating with pass defaults"
            try await store.generate(generated)
            let generatedFields = try await fields.open(generated)
            let generatedPassword = try XCTUnwrap(generatedFields.first)
            let generatedValue = try await fields.resolve(generatedPassword.handle)
            XCTAssertEqual(generatedValue.count, 19)
            phase = "moving the entry"
            try await store.rename(original, to: moved)
            XCTAssertEqual(Set(try store.entries()), [moved, generated])
            phase = "deleting the moved entry"
            try await store.delete(moved)
            try await store.delete(generated)
            XCTAssertTrue(try store.entries().isEmpty)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: other.path), [".gpg-id"])
        } catch {
            _ = try? await store.run(executables: ["gpgconf"], arguments: agentControl, captureOutput: false)
            XCTFail("Failed while \(phase): \(error.localizedDescription)")
            return
        }
        _ = try await store.run(executables: ["gpgconf"], arguments: agentControl, captureOutput: false)
    }
}
