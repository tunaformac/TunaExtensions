# Tuna Hue Control

Control Philips Hue rooms and zones from the [Tuna launcher](https://tunaformac.com) on your Mac. Connect one or more Hue Bridges, then search for a room or zone by name to turn its lights on or off.

## Connect your first Hue Bridge

Install **Hue Control** from the Tuna Store. You’ll need macOS 15 or later, Tuna 0.113 or later, and a Philips Hue Bridge on the same network as your Mac. To install a development build, run `./scripts/tuna-extension install --scheme HueExtension --restart` from the TunaExtensions root.

If you used the earlier standalone build, connect your bridges again after installing this extension.

1. In Tuna, search for **Hue** and choose **Connect First Hue Bridge**. If the command is missing, open Tuna’s **Sources** settings and set **Hue Groups → In global search** to **All**.

   <img src="../media/screenshots/hue/01-find-hue-command-light.png" alt="Connect First Hue Bridge selected in Tuna search" width="480">

2. Select your bridge and choose **Continue**. When prompted, press the physical link button on that bridge. You have about 90 seconds. If the prompt times out, choose **Try Again**.

   <img src="../media/screenshots/hue/02-choose-bridge-light.png" alt="Add Hue Bridge dialog with a discovered bridge selected" width="360">
   <img src="../media/screenshots/hue/03-press-link-button-light.png" alt="Tuna waiting for you to press the bridge’s physical link button" width="360">

3. Allow Tuna to access the local network if macOS asks. Once the bridge is connected, its rooms and zones appear in Tuna search.

   <img src="../media/screenshots/hue/04-bridge-connected-light.png" alt="Tuna confirms the Hue Bridge is connected" width="320">

## Turn a room on or off

1. Search for the room by name in Tuna and select the **Hue Room** result.
2. Press **Return** to use the suggested action. Tuna suggests **Turn Off** for a group that's on and **Turn On** for a group that's off. Press **Tab** to choose either action directly.

   <img src="../media/screenshots/hue/05-turn-on-light.png" alt="Bedroom selected in Tuna with the Turn On action" width="360">
   <img src="../media/screenshots/hue/06-turn-off-light.png" alt="Living room selected in Tuna with the Turn Off action" width="360">

## Manage bridges

To add a bridge when automatic discovery fails, choose **Connect manually…** and enter its local IPv4 address. Press the physical link button when prompted. Use **Manage Hue Bridges** to disconnect a bridge. To refresh the reachability of a room or zone shown as offline, select it and choose **Check Connection**.

## Privacy

macOS may ask to give Tuna access to your local network so the extension can reach your Hue Bridge.

- **Bridge discovery** contacts Philips Hue at `https://discovery.meethue.com` to find bridge IDs and local addresses. The extension may contact the same service to find a bridge after its saved address stops responding.
- **Bridge access** uses local HTTPS to pair, read room and zone names and light status, and send on/off commands. Only your bridge receives the application key. Room and zone names stay on your local network.
- **Local storage** keeps each bridge’s application key in macOS Keychain and its name, ID, and address in local settings. **Manage Hue Bridges → Disconnect** removes the saved connection and its key from your Mac.

The extension includes no analytics or advertising.
