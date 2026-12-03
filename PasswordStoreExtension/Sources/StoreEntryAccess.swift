import Darwin
import Foundation

struct StoreEntryContents: Sendable {
    let plaintext: Data
    let revision: StoreEntryRevision
}

extension PasswordStore {
    func readEntry(
        _ name: EntryName,
        matching expected: StoreEntryRevision? = nil,
        passphrase: @Sendable () async throws -> String?
    ) async throws -> StoreEntryContents {
        try await readEntry(name, matching: expected, decrypt: { ciphertext in
            var arguments = ["--decrypt"]
            var input = ciphertext
            if let secret = try await passphrase(), !secret.isEmpty {
                guard !secret.utf8.contains(0), !secret.utf8.contains(10) else {
                    throw StoreError.decryptionFailed
                }
                arguments = ["--batch", "--pinentry-mode", "loopback", "--passphrase-fd", "0"] + arguments
                input = Data(secret.utf8)
                input.append(10)
                input.append(ciphertext)
            }
            let result = try await run(executables: ["gpg2", "gpg"], arguments: arguments, input: input)
            guard result.exitCode == 0 else { throw StoreError.decryptionFailed }
            return result.output
        })
    }

    func readEntry(
        _ name: EntryName,
        matching expected: StoreEntryRevision? = nil,
        decrypt: @Sendable (Data) async throws -> Data
    ) async throws -> StoreEntryContents {
        try Task.checkCancellation()
        let opened = try encryptedEntry(for: name, matching: expected)
        let result: Result<Data, any Error>
        do {
            result = .success(try await decrypt(opened.bytes))
        } catch {
            result = .failure(error)
        }
        try Task.checkCancellation()
        guard (try? entryRevision(for: name)) == opened.revision else { throw StoreError.entryChanged }
        return StoreEntryContents(plaintext: try result.get(), revision: opened.revision)
    }

    private func encryptedEntry(
        for name: EntryName,
        matching expected: StoreEntryRevision?
    ) throws -> (bytes: Data, revision: StoreEntryRevision) {
        let file: URL
        let handle: FileHandle
        do {
            file = try entryFile(for: name)
            handle = try openEntry(name, filename: file.lastPathComponent)
        } catch {
            if let expected, (try? entryRevision(for: name)) != expected { throw StoreError.entryChanged }
            throw error
        }
        defer { try? handle.close() }

        let revision = try revision(of: file, opened: handle)
        if let expected, revision != expected { throw StoreError.entryChanged }

        let bytes: Data
        do {
            bytes = try handle.readToEnd() ?? Data()
        } catch {
            throw StoreError.cannotReadEntry
        }
        guard try revision == self.revision(of: file, opened: handle),
              (try? entryRevision(for: name)) == revision else { throw StoreError.entryChanged }
        return (bytes, revision)
    }

    private func openEntry(_ name: EntryName, filename: String) throws -> FileHandle {
        let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var directory = Darwin.open(rootIdentity.path, directoryFlags)
        guard directory >= 0 else { throw StoreError.cannotReadEntry }
        defer { Darwin.close(directory) }
        for component in name.rawValue.split(separator: "/").dropLast() {
            let next = Darwin.openat(directory, String(component), directoryFlags)
            guard next >= 0 else { throw StoreError.cannotReadEntry }
            Darwin.close(directory)
            directory = next
        }
        let descriptor = Darwin.openat(directory, filename, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw StoreError.cannotReadEntry }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private func revision(of file: URL, opened handle: FileHandle) throws -> StoreEntryRevision {
        var metadata = stat()
        guard fstat(handle.fileDescriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else {
            throw StoreError.cannotReadEntry
        }
        return StoreEntryRevision(file: file, metadata: metadata)
    }
}
