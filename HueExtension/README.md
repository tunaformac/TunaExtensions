# Tuna Hue Control

Control Philips Hue rooms and zones from the [Tuna launcher](https://tunaformac.com) on your Mac. Connect one or more Hue Bridges, then search for a room or zone by name to turn its lights on or off.

## Connect your first Hue Bridge

Install **Hue Control** from the Tuna Store. You’ll need macOS 15 or later, Tuna 0.113 or later, and a Philips Hue Bridge on the same network as your Mac.

1. In Tuna, search for **Connect First Hue Bridge** and press **Return**.

2. Select your bridge and choose **Continue**. When prompted, press the physical link button on that bridge. You have about 90 seconds. If the prompt times out, choose **Try Again**.

   <img src="../media/screenshots/hue/02-choose-bridge-light.png" alt="Add Hue Bridge dialog with a discovered bridge selected" width="360">
   <img src="../media/screenshots/hue/03-press-link-button-light.png" alt="Tuna waiting for you to press the bridge’s physical link button" width="360">

3. Allow Tuna to access the local network if macOS asks. Once the bridge is connected, its rooms and zones appear in Tuna search.

   <img src="../media/screenshots/hue/04-bridge-connected-light.png" alt="Tuna confirms the Hue Bridge is connected" width="320">

## Turn a room or zone on or off

1. Search by name in Tuna and select the **Hue Room** or **Hue Zone** result.
2. Press **Return** to use the suggested action. Tuna suggests **Turn Off** for a group that's on and **Turn On** for a group that's off. Press **Tab** to choose either action directly.

   <img src="../media/screenshots/hue/05-turn-on-light.png" alt="Bedroom selected in Tuna with the Turn On action" width="360">
   <img src="../media/screenshots/hue/06-turn-off-light.png" alt="Living room selected in Tuna with the Turn Off action" width="360">

## Manage bridges

- Find **Add Hue Bridge**, **Manage Hue Bridges**, and **Verify Hue Bridge** in Tuna search when available. You can also search for **Hue Bridges** and press **Right Arrow** to browse the available commands. Use **In global search** in Tuna’s Sources settings to choose **All** or keep the commands inside **Hue Bridges** with **None**.
- Run **Manage Hue Bridges** to open the Hue Bridges window, where you can rename or remove a bridge, or to change its address. **Test Connection** checks the entered address directly. Both the Hue Bridges window and **Tuna Settings → Sources → Hue Control → Connections** use the same saved connections.
- To use an existing application key, choose **Add Bridge** in Connections. Enter the bridge address, full Bridge ID, and key, then browse **Hue Bridges**, run **Verify Hue Bridge**, and confirm the bridge shown.
- If a room or zone appears offline, select it and choose **Check Connection** to check whether its lights are reachable again.

## Privacy

macOS may ask to give Tuna access to your local network so the extension can reach your Hue Bridge.

- **Bridge discovery** contacts Philips Hue at `https://discovery.meethue.com` to find bridge IDs and local addresses. The extension may contact the same service to find a bridge after its saved address stops responding.
- **Bridge access** uses local HTTPS to pair, read room and zone names and light status, and send on/off commands. Only your bridge receives the application key. Room and zone names stay on your local network.
- **Local storage** keeps each bridge’s application key in macOS Keychain and its name, ID, and address in local settings. Removing a connection in Tuna Settings removes its saved key from your Mac.

The extension includes no analytics or advertising.

## FAQ

### What if Tuna can’t find my bridge?

Check that your bridge is powered on and on the same network as your Mac. Choose **Connect manually…**, enter the bridge’s local IPv4 address, and press its physical link button when prompted.

### Do I need to reconnect my bridges if I used the standalone build?

Yes. After installing Hue Control from the Tuna Store, follow the [bridge setup steps](#connect-your-first-hue-bridge) to reconnect your bridges.
