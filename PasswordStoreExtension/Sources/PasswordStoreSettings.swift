import TunaKit

enum PasswordStoreSettings {
    static let root = CatalogSettingDefinition(
        key: "store-root",
        type: .string,
        label: "Store Directory",
        defaultValue: "~/.password-store/",
        description: "Directory containing your pass entries."
    )
    static let searchPaths = CatalogSettingDefinition(
        key: "executable-search-paths",
        type: .string,
        label: "Executable Search Paths",
        defaultValue: "/opt/homebrew/bin",
        description: "Colon-separated directories to search for pass and gpg."
    )
    static let passphrase = CatalogSettingDefinition(
        key: "gpg-passphrase",
        type: .secret,
        label: "GPG Passphrase",
        defaultValue: "",
        description: "Optional decryption passphrase saved in Keychain."
    )

    static func configuration() -> StoreConfiguration {
        let settings = store
        return StoreConfiguration(
            rootPath: settings.stringValue(for: root),
            executableSearchPaths: settings.stringValue(for: searchPaths)
        )
    }

    static func decryptionPassphrase() throws -> String? {
        switch store.readSecretValue(for: passphrase) {
        case .found(let value): value
        case .notFound: nil
        case .failed: throw PasswordStoreInterfaceError.keychainUnavailable
        @unknown default: throw PasswordStoreInterfaceError.keychainUnavailable
        }
    }

    private static var store: CatalogSettingStore {
        CatalogSettingStore(catalogIdentifier: PasswordStoreExtension.bundleID)
    }
}
