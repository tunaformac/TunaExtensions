import Foundation
import TunaKit

@objc(HueExtension)
public final class HueExtension: Extension {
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
          id: "hue.groups", type: HueCatalog.self, name: "Hue Groups",
          presentation: .source, enabledByDefault: true, initialGlobalScope: .all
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
        description: "Add an existing application key here, then run Verify Hue Bridge in the launcher. "
          + "To create a new key, use the launcher’s Hue bridge pairing command.",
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
