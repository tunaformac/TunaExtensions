import Foundation
import Synchronization

final class Recency: Sendable {
    private struct RecentUse {
        let store: URL
        let entryName: EntryName
        let usedPassword: Bool
        let time: Date
    }

    static let shared = Recency()
    private let recentUse = Mutex<RecentUse?>(nil)
    private let clock: @Sendable () -> Date

    init(clock: @escaping @Sendable () -> Date = Date.init) {
        self.clock = clock
    }

    func recordSuccessfulUse(store: PasswordStore, entryName: EntryName, role: FieldRole) {
        recentUse.withLock { use in
            use = RecentUse(store: store.rootIdentity, entryName: entryName, usedPassword: role == .password, time: clock())
        }
    }

    func orderedEntries(_ entries: [EntryName], store: PasswordStore) -> [EntryName] {
        recentUse.withLock { use in
            guard let recent = currentUse(&use), recent.store == store.rootIdentity else { return entries }
            guard let index = entries.firstIndex(of: recent.entryName) else {
                use = nil
                return entries
            }
            var ordered = entries
            ordered.insert(ordered.remove(at: index), at: 0)
            return ordered
        }
    }

    func prefersOTP(for entryName: EntryName, store: PasswordStore) -> Bool {
        recentUse.withLock { use in
            guard let recent = currentUse(&use), recent.store == store.rootIdentity, recent.entryName == entryName else {
                return false
            }
            guard (try? store.entryFile(for: entryName)) != nil else {
                use = nil
                return false
            }
            return recent.usedPassword
        }
    }

    func forget(_ entryName: EntryName, store: PasswordStore) {
        recentUse.withLock { use in
            if let recent = currentUse(&use), recent.store == store.rootIdentity, recent.entryName == entryName {
                use = nil
            }
        }
    }

    private func currentUse(_ use: inout RecentUse?) -> RecentUse? {
        if let use, (0..<120).contains(clock().timeIntervalSince(use.time)) {
            return use
        }
        use = nil
        return nil
    }
}
