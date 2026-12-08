import Foundation
import Synchronization
import XCTest
@testable import PasswordStoreExtension

final class FieldTests: XCTestCase {
    func testOpeningExposesLabelsAndResolvingPreservesPasswordWhitespace() async throws {
        let fixture = try FieldFixture("  sample secret  \nuser: sample account\n")
        defer { fixture.remove() }

        let descriptors = try await fixture.fields.open(fixture.entryName)
        let password = try XCTUnwrap(descriptors.first)
        let value = try await fixture.fields.resolve(password.handle)

        XCTAssertEqual(descriptors.map(\.label), ["Password", "user"])
        XCTAssertEqual(value, "  sample secret  ")
    }

    func testDuplicateLabelsResolveTheirOwnOccurrenceAndRejectAnEditedEntry() async throws {
        let fixture = try FieldFixture("sample secret\nNotes: first\nNotes: retry: later\n")
        defer { fixture.remove() }

        let notes = try await fixture.fields.open(fixture.entryName).filter { $0.label == "Notes" }
        XCTAssertEqual(Set(notes.map(\.id)).count, 2)
        let second = try XCTUnwrap(notes.last)
        let value = try await fixture.fields.resolve(second.handle)
        XCTAssertEqual(value, "retry: later")

        try Data("sample secret\nNotes: inserted\nNotes: first\nNotes: retry: later\n".utf8).write(to: fixture.file)
        do {
            _ = try await fixture.fields.resolve(second.handle)
            XCTFail("An edited entry must be reopened before delivery")
        } catch {
            XCTAssertEqual(error as? FieldError, .staleSelection)
        }
    }

    func testFieldIDsStayStableAcrossPasswordChangesAndAreScopedToTheirStore() async throws {
        let first = try FieldFixture("fixture password\nUser: first\n")
        defer { first.remove() }
        let second = try FieldFixture("fixture password\nUser: first\n")
        defer { second.remove() }
        let original = try await first.fields.open(first.entryName).map(\.id)
        try Data("new fixture password\nUser: second\n".utf8).write(to: first.file)
        let updated = try await first.fields.open(first.entryName).map(\.id)
        let otherStore = try await second.fields.open(second.entryName).map(\.id)

        XCTAssertEqual(original, updated)
        XCTAssertTrue(Set(original).isDisjoint(with: otherStore))
        XCTAssertFalse(original.joined().contains(first.entryName.rawValue))
    }

    func testReplacingAnEntryDuringDecryptionCannotChangeTheDecryptInput() async throws {
        let fixture = try FieldFixture("original dummy password\n")
        defer { fixture.remove() }

        let offered = try await fixture.fields.open(fixture.entryName)
        let password = try XCTUnwrap(offered.first)
        let entryURL = fixture.file
        let original = try Data(contentsOf: entryURL)
        let replacement = Data("replacement dummy password\n".utf8)
        let observed = Mutex<Data?>(nil)
        let resolving = EntryFields(store: fixture.store, decrypt: { ciphertext in
            try replacement.write(to: entryURL, options: .atomic)
            observed.withLock { $0 = ciphertext }
            return ciphertext
        })

        do {
            _ = try await resolving.resolve(password.handle)
            XCTFail("The changed entry must require a new selection")
        } catch {
            XCTAssertEqual(error as? FieldError, .staleSelection)
        }
        XCTAssertEqual(observed.withLock { $0 }, original)
        XCTAssertEqual(try Data(contentsOf: entryURL), replacement)
    }

    func testReplacingAnEntryWithTheSameBytesInvalidatesItsFieldSelection() async throws {
        let fixture = try FieldFixture("original dummy password\n")
        defer { fixture.remove() }

        let original = try await fixture.fields.open(fixture.entryName)
        let password = try XCTUnwrap(original.first)
        let ciphertext = try Data(contentsOf: fixture.file)
        try ciphertext.write(to: fixture.file, options: .atomic)

        do {
            _ = try await fixture.fields.resolve(password.handle)
            XCTFail("The new entry must be opened before selecting a field")
        } catch {
            XCTAssertEqual(error as? FieldError, .staleSelection)
        }
    }

    func testOTPUsesTheDeliveryTimeAcrossRollover() async throws {
        let timestamp = Mutex<TimeInterval>(59)
        let fixture = try FieldFixture(
            "sample secret\notpauth://totp/Portal?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&digits=8\n",
            clock: { timestamp.withLock { Date(timeIntervalSince1970: $0) } }
        )
        defer { fixture.remove() }

        let fields = try await fixture.fields.open(fixture.entryName)
        let otp = try XCTUnwrap(fields.first { $0.handle.role == .otp })
        let first = try await fixture.fields.resolve(otp.handle)
        timestamp.withLock { $0 = 60 }
        let rolledOver = try await fixture.fields.resolve(otp.handle)

        XCTAssertEqual(first, "94287082")
        XCTAssertEqual(rolledOver, "37359152")
    }

    func testMalformedOTPURIDoesNotHideOrdinaryFields() async throws {
        let fixture = try FieldFixture("""
        sample secret
        otpauth://totp/Dummy Portal?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ
        user: dummy account
        """)
        defer { fixture.remove() }

        let fields = try await fixture.fields.open(fixture.entryName, preferOTP: true)
        let user = try XCTUnwrap(fields.first { $0.label == "user" })
        let value = try await fixture.fields.resolve(user.handle)

        XCTAssertEqual(fields.map(\.label), ["Password", "user"])
        XCTAssertEqual(value, "dummy account")
    }
}

private struct FieldFixture {
    let root: URL
    let entryName: EntryName
    let file: URL
    let store: PasswordStore
    let fields: EntryFields

    init(_ body: String, clock: @escaping @Sendable () -> Date = Date.init) throws {
        root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        entryName = try EntryName(rawValue: "Portal")
        file = root.appending(path: "Portal.gpg")

        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        do {
            store = try PasswordStore(configuration: StoreConfiguration(rootPath: root.path))
            fields = EntryFields(store: store, decrypt: { $0 }, clock: clock)
            try Data(body.utf8).write(to: file)
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
