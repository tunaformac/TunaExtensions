import Darwin
import Foundation

struct StoreStaging {
    let directory: URL
    let storage: URL
    let entryName: String
    let file: URL

    init(parent: URL, name: EntryName) throws {
        directory = parent.appendingPathComponent(".tuna-\(UUID().uuidString)", isDirectory: true)
        storage = directory.appendingPathComponent(".git", isDirectory: true)
        file = storage.appendingPathComponent("entry.gpg", isDirectory: false)
        let parentComponents = name.rawValue.split(separator: "/").dropLast().map(String.init)
        entryName = (parentComponents + [directory.lastPathComponent, ".git", "entry"]).joined(separator: "/")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    func publish(to destination: URL) throws {
        try Self.move(file, to: destination)
    }

    static func move(_ source: URL, to destination: URL) throws {
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST || errno == ENOTEMPTY { throw StoreError.destinationExists }
            throw StoreError.processFailed
        }
    }
}
