import Foundation
import Synchronization
import XCTest
@testable import PasswordStoreExtension

final class RecencyTests: XCTestCase {
    func testRecentPasswordUseExpiresAtExactly120Seconds() throws {
        let fixture = try RecencyFixture()
        defer { fixture.remove() }

        let timestamp = Mutex<TimeInterval>(1_000)
        let clock: @Sendable () -> Date = { timestamp.withLock { Date(timeIntervalSince1970: $0) } }
        let recency = Recency(clock: clock)
        recency.recordSuccessfulUse(
            store: fixture.store,
            entryName: fixture.recent,
            role: .password
        )

        timestamp.withLock { $0 = 1_119.99 }
        XCTAssertEqual(recency.orderedEntries(fixture.entries, store: fixture.store), [fixture.recent, fixture.first])
        XCTAssertTrue(recency.prefersOTP(for: fixture.recent, store: fixture.store))

        timestamp.withLock { $0 = 1_120 }
        XCTAssertEqual(recency.orderedEntries(fixture.entries, store: fixture.store), fixture.entries)
        XCTAssertFalse(recency.prefersOTP(for: fixture.recent, store: fixture.store))
    }

    func testRecentUseStaysWithItsStoreAndDoesNotResurfaceAfterDeletion() throws {
        let fixture = try RecencyFixture()
        defer { fixture.remove() }
        let other = try RecencyFixture()
        defer { other.remove() }
        let recency = Recency()

        recency.recordSuccessfulUse(store: fixture.store, entryName: fixture.recent, role: .metadata)
        XCTAssertEqual(recency.orderedEntries(other.entries, store: other.store), other.entries)
        XCTAssertEqual(recency.orderedEntries(fixture.entries, store: fixture.store), [fixture.recent, fixture.first])
        XCTAssertFalse(recency.prefersOTP(for: fixture.recent, store: fixture.store))

        let file = try fixture.store.entryFile(for: fixture.recent)
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(recency.orderedEntries(try fixture.store.entries(), store: fixture.store), [fixture.first])

        try Data().write(to: file)
        XCTAssertEqual(recency.orderedEntries(try fixture.store.entries(), store: fixture.store), fixture.entries)
    }
}

private struct RecencyFixture {
    let root: URL
    let store: PasswordStore
    let first: EntryName
    let recent: EntryName

    var entries: [EntryName] { [first, recent] }

    init() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let first = try EntryName(rawValue: "Alpha")
        let recent = try EntryName(rawValue: "Portal")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        do {
            for entry in [first, recent] {
                try Data().write(to: root.appending(path: entry.rawValue + ".gpg"))
            }
            store = try PasswordStore(configuration: StoreConfiguration(rootPath: root.path))
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
        self.root = root
        self.first = first
        self.recent = recent
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
