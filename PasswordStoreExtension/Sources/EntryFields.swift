import Foundation

enum FieldRole: String, Hashable, Sendable {
    case password
    case metadata
    case otp
}

struct FieldHandle: Hashable, Sendable {
    let entryName: EntryName
    let role: FieldRole
    fileprivate let storeIdentity: URL
    fileprivate let position: Int
    fileprivate let revision: StoreEntryRevision
}

struct FieldDescriptor: Identifiable, Sendable {
    let id: String
    let label: String
    let icon: String
    let handle: FieldHandle
}

enum FieldError: LocalizedError, Equatable {
    case cannotReadEntry
    case decryptionFailed
    case invalidText
    case staleSelection
    case otpUnavailable

    var errorDescription: String? {
        switch self {
        case .cannotReadEntry:
            StoreError.cannotReadEntry.errorDescription
        case .decryptionFailed:
            StoreError.decryptionFailed.errorDescription
        case .invalidText:
            "This entry is not valid UTF-8 text."
        case .staleSelection:
            "This entry changed. Reopen it and select the field again."
        case .otpUnavailable:
            "Could not calculate a one-time code for the current time."
        }
    }
}

struct EntryFields: Sendable {
    private struct Field {
        let label: String
        let role: FieldRole
        let payload: Payload

        enum Payload {
            case text(String)
            case otp(EntryTOTP)
        }

        var icon: String {
            switch role {
            case .password: "key"
            case .otp: "timer"
            case .metadata:
                switch label.lowercased() {
                case "email": "envelope"
                case "username", "user", "cardholder name": "person"
                case "url": "link"
                case "number", "brand": "creditcard"
                case "expiration": "calendar"
                case "security code": "number"
                default: "text.alignleft"
                }
            }
        }
    }

    private let storeIdentity: URL
    private let readEntry: @Sendable (EntryName, StoreEntryRevision?) async throws -> StoreEntryContents
    private let clock: @Sendable () -> Date

    init(
        store: PasswordStore,
        passphrase: @escaping @Sendable () async throws -> String? = { nil },
        clock: @escaping @Sendable () -> Date = Date.init
    ) {
        storeIdentity = store.rootIdentity
        readEntry = { try await store.readEntry($0, matching: $1, passphrase: passphrase) }
        self.clock = clock
    }

    init(
        store: PasswordStore,
        decrypt: @escaping @Sendable (Data) async throws -> Data,
        clock: @escaping @Sendable () -> Date = Date.init
    ) {
        storeIdentity = store.rootIdentity
        readEntry = { try await store.readEntry($0, matching: $1, decrypt: decrypt) }
        self.clock = clock
    }

    func open(_ entryName: EntryName, preferOTP: Bool = false) async throws -> [FieldDescriptor] {
        let opened = try await fields(for: entryName)
        let entryID = PasswordStore.stableEntryID(entryName, in: storeIdentity)
        var counts: [FieldRole: Int] = [:]
        var descriptors = opened.fields.enumerated().map { position, field in
            let ordinal = counts[field.role, default: 0]
            counts[field.role] = ordinal + 1
            let handle = FieldHandle(
                entryName: entryName,
                role: field.role,
                storeIdentity: storeIdentity,
                position: position,
                revision: opened.revision
            )
            return FieldDescriptor(
                id: "\(entryID)/\(field.role.rawValue)/\(ordinal)",
                label: field.label,
                icon: field.icon,
                handle: handle
            )
        }
        if let position = descriptors.firstIndex(where: { $0.handle.role == .otp }) {
            let otp = descriptors.remove(at: position)
            let destination = !preferOTP && descriptors.first?.handle.role == .password ? 1 : 0
            descriptors.insert(otp, at: destination)
        }
        return descriptors
    }

    func resolve(_ handle: FieldHandle) async throws -> String {
        guard handle.storeIdentity == storeIdentity else { throw FieldError.staleSelection }
        let fields = try await fields(for: handle.entryName, matching: handle.revision).fields
        guard fields.indices.contains(handle.position), fields[handle.position].role == handle.role else {
            throw FieldError.staleSelection
        }
        switch fields[handle.position].payload {
        case let .text(value):
            return value
        case let .otp(otp):
            guard let code = otp.code(at: clock()) else { throw FieldError.otpUnavailable }
            return code
        }
    }

    private func fields(
        for entryName: EntryName,
        matching expectedRevision: StoreEntryRevision? = nil
    ) async throws -> (fields: [Field], revision: StoreEntryRevision) {
        let opened: StoreEntryContents
        do {
            opened = try await readEntry(entryName, expectedRevision)
        } catch StoreError.entryChanged {
            throw FieldError.staleSelection
        } catch StoreError.cannotReadEntry {
            throw FieldError.cannotReadEntry
        } catch StoreError.decryptionFailed {
            throw FieldError.decryptionFailed
        }
        guard let text = String(validating: opened.plaintext, as: UTF8.self) else {
            throw FieldError.invalidText
        }
        let lines = text.utf8.split(separator: 10, omittingEmptySubsequences: false)
        var fields: [Field] = []
        var hasOTP = false

        for (index, bytes) in lines.enumerated() {
            let lineBytes = index < lines.count - 1 && bytes.last == 13 ? bytes.dropLast() : bytes
            let line = String(decoding: lineBytes, as: UTF8.self)
            if index == 0 {
                if !line.isEmpty { fields.append(Field(label: "Password", role: .password, payload: .text(line))) }
            } else if line.prefix(10).lowercased() == "otpauth://" {
                if !hasOTP, let otp = EntryTOTP(uri: line) {
                    fields.append(Field(label: "OTP", role: .otp, payload: .otp(otp)))
                    hasOTP = true
                }
            } else if let separator = line.range(of: ": ") {
                let label = String(line[..<separator.lowerBound])
                if !label.trimmingCharacters(in: .whitespaces).isEmpty {
                    fields.append(Field(label: label, role: .metadata, payload: .text(String(line[separator.upperBound...]))))
                }
            }
        }
        return (fields, opened.revision)
    }
}
