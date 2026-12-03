import AppKit
import TunaKit

final class PasswordStoreCatalog: Catalog {
    let identifier: String
    let name: String
    private(set) var objects: [CatalogItem] = []

    required init(definition: CatalogDefinition) {
        identifier = definition.identifier
        name = definition.name
    }

    func scan() async {
        objects = [PasswordStoreCatalogItem(id: "browse", title: name, symbol: "lock.shield", type: .passwordStoreRoot)]
        reportScanFinished()
    }
}

extension TypeID {
    static let passwordStoreRoot = TypeID(PasswordStoreExtension.bundleID + ".root")
    static let passwordStoreEntry = TypeID(PasswordStoreExtension.bundleID + ".entry")
    static let passwordStoreField = TypeID(PasswordStoreExtension.bundleID + ".field")
    static let passwordStoreInsert = TypeID(PasswordStoreExtension.bundleID + ".insert")
    static let passwordStoreGenerate = TypeID(PasswordStoreExtension.bundleID + ".generate")
}

class PasswordStoreCatalogItem: CatalogItem, ActionFilteringProviding, @unchecked Sendable {
    private let symbol: String

    init(id: String, title: String, symbol: String, type: TypeID) {
        self.symbol = symbol
        super.init(id: id, title: title, type: .entity)
        typeID = type
    }

    func allowsAction(_ action: CatalogAction, catalogIdentifier: String?) -> Bool {
        catalogIdentifier == PasswordStoreExtension.actionCatalogID
    }

    override var detail: String? { nil }
    override var extended: String? { nil }

    override func image(size: Int) -> NSImage? {
        NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }

    override func preview(maxDimension: CGFloat) -> CatalogItemPreview {
        .systemSymbol(symbol, tintColor: .systemIndigo)
    }

    override func placeholderPreview(maxDimension: CGFloat) -> CatalogItemPreview {
        preview(maxDimension: maxDimension)
    }
}

final class PasswordStoreEntryItem: PasswordStoreCatalogItem, @unchecked Sendable {
    let entry: EntryName
    let context: PasswordStoreContext

    init(entry: EntryName, context: PasswordStoreContext) {
        self.entry = entry
        self.context = context
        super.init(
            id: PasswordStore.stableEntryID(entry, in: context.root),
            title: entry.rawValue,
            symbol: "lock",
            type: .passwordStoreEntry
        )
    }
}

struct PasswordStoreContext: Sendable {
    let root: URL
    let pasteTarget: PasswordStorePasteTarget?
}

final class PasswordStoreCommandItem: PasswordStoreCatalogItem, @unchecked Sendable {
    let context: PasswordStoreContext

    init(id: String, title: String, symbol: String, type: TypeID, context: PasswordStoreContext) {
        self.context = context
        super.init(id: id, title: title, symbol: symbol, type: type)
    }
}

final class PasswordStoreFieldItem: PasswordStoreCatalogItem, @unchecked Sendable {
    let field: FieldHandle
    let context: PasswordStoreContext

    init(descriptor: FieldDescriptor, context: PasswordStoreContext) {
        self.field = descriptor.handle
        self.context = context
        super.init(id: descriptor.id, title: descriptor.label, symbol: descriptor.icon, type: .passwordStoreField)
    }

    override var searchKeys: [String] { [title] }
}
