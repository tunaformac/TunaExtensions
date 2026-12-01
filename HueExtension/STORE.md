---
categories: [productivity]
tags: [Philips Hue, smart home, lighting]
warnings: [network]
developer_url: https://github.com/tunaformac/TunaExtensions
support_url: https://github.com/tunaformac/TunaExtensions/tree/main/HueExtension
privacy_url: https://github.com/tunaformac/TunaExtensions/blob/main/HueExtension/README.md#privacy
---

Turn Philips Hue rooms and zones on or off directly from Tuna. Search for a room by name, press Tab, and choose **Turn On** or **Turn Off**. If a light is offline, use **Check Connection** to refresh its status.

To get started, search for **Hue Bridges**, press **Right Arrow**, and choose **Connect First Hue Bridge**. Press the physical link button when prompted. You can also enter a bridge’s local IPv4 address to start pairing manually and connect multiple bridges. Manage them under **Settings → Sources → Hue Control → Connections**. If you already have an application key, add it there, then browse **Hue Bridges** and run **Verify Hue Bridge**.

Requires a Philips Hue Bridge on the same network as your Mac. Automatic discovery contacts `discovery.meethue.com` to find bridge IDs and addresses. Pairing, room and zone reads, and light control go directly to your bridge over HTTPS. Application keys stay in macOS Keychain and are sent only to the bridge they belong to.
