import Foundation
import TunaKit

@objc(HueExtension)
public final class HueExtension: Extension {
  private static let bridgeCommandsID = "hue.bridge-commands"

  public override var declaration: ExtensionDeclaration? {
    ExtensionDeclaration(
      metadata: ExtensionMetadata(
        displayName: "Hue Control",
        author: "Benjamin Jesuiter",
        description: "Find Philips Hue rooms and zones and turn their lights on or off.",
        iconName: "lightbulb"
      ),
      compatibility: ExtensionDeclarationCompatibility(minTuna: "0.113", minTunaKit: "1.23.0"),
      catalogs: [
        CatalogDeclaration(
          id: "hue.groups", type: HueCatalog.self, name: "Hue Rooms and Zones",
          presentation: .source, enabledByDefault: true, initialGlobalScope: .all
        ),
        CatalogDeclaration(
          id: Self.bridgeCommandsID, type: HueBridgeCommandsCatalog.self, name: "Hue Bridge Commands",
          presentation: .source, enabledByDefault: true, initialGlobalScope: .all
        ),
        CatalogDeclaration(
          id: "hue.bridges", type: HueBridgesBrowseCatalog.self, name: "Hue Bridges",
          presentation: .browseRoot(contents: Self.bridgeCommandsID), enabledByDefault: true
        ),
      ],
      actionCatalogs: [
        ActionCatalogDeclaration(id: "hue.actions", type: HueActions.self, name: "Hue Actions"),
      ],
      typeRegistrations: [
        TypeRegistrationDefinition(typeID: .hueGroup, displayName: "Hue Groups", inheritsFrom: [.entity]),
        TypeRegistrationDefinition(typeID: .hueGroupOn, displayName: "Hue Groups (when on)", inheritsFrom: [.hueGroup]),
      ],
      defaultActionRankings: [
        Self.ranking(for: .hueGroup, powerActions: ["on", "off"]),
        Self.ranking(for: .hueGroupOn, powerActions: ["off", "on"]),
      ]
    )
  }

  public override var connectionDefinitions: [ExtensionConnectionDefinition] {
    [
      ExtensionConnectionDefinition(
        providerIdentifier: HueConnections.providerIdentifier,
        providerName: "Philips Hue Bridge",
        kind: .secret,
        supportsBaseURL: true,
        baseURLLabel: "Bridge Address",
        secretLabel: "Application Key",
        description: "Search for Hue Bridges in the launcher and press Right Arrow. "
          + "Choose a pairing command to create a key, or Verify Hue Bridge after saving an existing key here.",
        connectButtonLabel: "Add Bridge",
        fields: [HueConnections.bridgeIDField]
      ),
    ]
  }

  private static func ranking(for type: TypeID, powerActions: [String]) -> DefaultActionRankingDefinition {
    DefaultActionRankingDefinition(
      typeID: type,
      actions: (["check-connection"] + powerActions).map {
        ActionReference(catalogIdentifier: "hue.actions", actionID: $0)
      }
    )
  }
}
