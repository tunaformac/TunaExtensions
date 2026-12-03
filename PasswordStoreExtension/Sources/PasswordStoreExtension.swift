import Foundation
import TunaKit

@objc(PasswordStoreExtension)
public final class PasswordStoreExtension: Extension {
    nonisolated static let catalogID = "password-store"
    nonisolated static let actionCatalogID = "password-store-actions"
    nonisolated static let bundleID = "com.brnbw.tuna.plugins.password-store"

    public override var declaration: ExtensionDeclaration? {
        ExtensionDeclaration(
            metadata: ExtensionMetadata(
                displayName: "Password Store",
                author: "Eduardo Rodriguez",
                description: "Copy or paste passwords, fields and one-time codes from your pass store.",
                iconName: "lock.shield"
            ),
            compatibility: ExtensionDeclarationCompatibility(minTuna: "0.114", minTunaKit: "1.23.0"),
            settings: [PasswordStoreSettings.root, PasswordStoreSettings.searchPaths, PasswordStoreSettings.passphrase],
            catalogs: [
                CatalogDeclaration(
                    id: Self.catalogID,
                    type: PasswordStoreCatalog.self,
                    name: "Password Store",
                    presentation: .source,
                    enabledByDefault: true,
                    initialGlobalScope: .all
                )
            ],
            actionCatalogs: [
                ActionCatalogDeclaration(id: Self.actionCatalogID, type: PasswordStoreActionsCatalog.self, name: "Password Store Actions")
            ],
            typeRegistrations: [
                .passwordStoreRoot, .passwordStoreEntry, .passwordStoreField, .passwordStoreInsert, .passwordStoreGenerate
            ].map {
                TypeRegistrationDefinition(typeID: $0, inheritsFrom: [])
            },
            defaultActionRankings: [
                (TypeID.passwordStoreRoot, ["browse"]),
                (TypeID.passwordStoreEntry, ["show-fields", "rename", "delete"]),
                (TypeID.passwordStoreField, ["paste", "copy"]),
                (TypeID.passwordStoreInsert, ["insert"]),
                (TypeID.passwordStoreGenerate, ["generate"])
            ].map { type, actions in
                DefaultActionRankingDefinition(
                    typeID: type,
                    actions: actions.map { ActionReference(catalogIdentifier: Self.actionCatalogID, actionID: $0) }
                )
            }
        )
    }
}
