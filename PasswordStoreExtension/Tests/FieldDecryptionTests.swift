import Foundation
import XCTest
@testable import PasswordStoreExtension

final class FieldDecryptionTests: XCTestCase {
    func testProtectedGPGKeyUsesTheConfiguredPassphraseAndHidesFailures() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TUNA_PASSWORD_STORE_INTEGRATION_TESTS"] == "1",
                          "Enable the local pass and GPG integration tests explicitly.")

        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("tuna-fields-\(UUID().uuidString)", isDirectory: true)
        let keys = root.appendingPathComponent("keys", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: keys, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])

        let store = try PasswordStore(configuration: StoreConfiguration(
            rootPath: root.path,
            executableSearchPaths: "/opt/homebrew/bin:/usr/local/bin",
            environment: ["HOME": root.path, "GNUPGHOME": keys.path]
        ))
        let gpg = ["gpg2", "gpg"]
        let agentArguments = ["--homedir", keys.path, "--kill", "gpg-agent"]
        let recipient = "Tuna Field Fixture <field-fixture@example.invalid>"
        let passphrase = "  dummy private-key passphrase  "
        let password = "  dummy field password  "
        let entry = try EntryName(rawValue: "Portal")

        do {
            let key = try await store.run(
                executables: gpg,
                arguments: ["--batch", "--pinentry-mode", "loopback", "--passphrase-fd", "0",
                            "--quick-gen-key", recipient, "rsa2048", "encr", "1d"],
                input: Data((passphrase + "\n").utf8), captureOutput: false
            )
            guard key.exitCode == 0 else { throw StoreError.processFailed }
            let encrypted = try await store.run(
                executables: gpg,
                arguments: ["--batch", "--trust-model", "always", "--recipient", recipient, "--encrypt"],
                input: Data((password + "\n").utf8)
            )
            XCTAssertEqual(encrypted.exitCode, 0)
            try encrypted.output.write(to: root.appendingPathComponent("Portal.gpg"))
            let cold = try await store.run(executables: ["gpgconf"], arguments: agentArguments, captureOutput: false)
            XCTAssertEqual(cold.exitCode, 0)

            let wrongPassphrase = EntryFields(store: store, passphrase: { "dummy incorrect passphrase" })
            do {
                _ = try await wrongPassphrase.open(entry)
                XCTFail("A cold agent must reject the wrong passphrase")
            } catch {
                XCTAssertEqual(error as? FieldError, .decryptionFailed)
            }

            let fields = EntryFields(store: store, passphrase: { passphrase })
            let descriptors = try await fields.open(entry)
            let field = try XCTUnwrap(descriptors.first)
            let delivered = try await fields.resolve(field.handle)
            XCTAssertTrue(delivered == password)
        } catch {
            _ = try? await store.run(executables: ["gpgconf"], arguments: agentArguments, captureOutput: false)
            throw error
        }
        _ = try await store.run(executables: ["gpgconf"], arguments: agentArguments, captureOutput: false)
    }
}
