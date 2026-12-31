# Easy Installer

Install an app from a disk image (`.dmg`) without dragging it to Applications yourself. The idea
comes from Jeff Schumann's [EasyDMG](https://github.com/jeff-schumann/EasyDMG); no code is reused.

The window is adapted from [gambithunt/tuna-extensions](https://github.com/gambithunt/tuna-extensions)
(MIT; the notice is in `InstallWindow.swift`).

Requires Tuna 0.113 or later and macOS 15 or later. The window uses Liquid Glass on macOS 26 or
later, and a standard blur on macOS 15.

## Install App

Select a `.dmg` file and run **Install App**. A small window opens and shows each step:

1. It mounts the image out of sight (read-only, not shown in Finder).
2. It copies the app to a staging folder and unmounts the image.
3. It runs the check macOS runs: `codesign --verify --deep --strict` and
   `spctl --assess --type execute`.
   It mounts the image without reading all of it to check its checksum, because `codesign` checks
   every file of a signed app. If the app isn't signed, it checks the image as well.
   If the image can't be unmounted, nothing is installed.
4. It moves the app to the install folder.
5. It moves the disk image to the Trash and opens the app. The window then closes by itself.

Apps go to the folder in the **Install apps in** setting (default `/Applications`). The window shows
the app's name, version and developer check. It stays open to say why an app was refused, why an
image was opened by hand, or what went wrong. Press Esc to cancel; once the app is being moved into
place, it's too late.

## Replacing an app

If the install folder already has an app with the same name, nothing moves yet. A macOS dialog
shows both versions and asks first. Return doesn't replace; click **Replace**, or use Tab and Space with
keyboard navigation turned on in System Settings.

- **Replace:** the installed app goes to the Trash, the new one takes its place, the disk image
  goes to the Trash, and the app opens.
- **Cancel (Esc):** the installed app and the disk image stay where they are, and the staging copy is
  removed.

If the new copy can't be put in place, the old one comes back from the Trash.

Your confirmation covers only the copy the window found. If any file in the installed app changed, or
the app was swapped or removed in the meantime, or an app appeared where there was none, Easy Installer stops without
moving anything. Run **Install App** again to review what is there now. If a different file has
taken the disk image's place, the app still installs and that file is kept.

Some apps are never installed:

- **Damaged apps:** the signature doesn't verify.
- **Revoked apps:** the developer's certificate was revoked.
- **Other rejections:** macOS rejected the app for any other reason.

The disk image is kept when nothing was installed.

Some disk images aren't a simple drag-to-install. If an image does any of the following, Easy
Installer opens it the usual way so you can finish by hand:

- shows a license agreement;
- is password-protected;
- holds an installer package;
- holds no app, or holds more than one app, counting every volume in the image.

## Allow apps from anywhere

The **Allow apps from anywhere** setting is off by default.

- **Off:** apps from unidentified developers are refused. That covers apps that aren't notarized,
  aren't signed, or are ad-hoc signed.
- **On:** Easy Installer installs those apps and removes their download flag
  (`com.apple.quarantine`) before moving them into place, so macOS opens them. This applies only to apps installed this way.
  The system-wide Gatekeeper setting isn't changed.

Apps macOS finds damaged or revoked are refused either way. Trusted apps keep their download flag,
so macOS still shows its usual first-launch check.

## Settings

| Setting | Default |
| --- | --- |
| Install apps in | `/Applications` |
| Allow apps from anywhere | Off |

## Limits

- Replacing an app another app manages can fail with "Operation not permitted". Allow Tuna under
  **App Management** in System Settings → Privacy & Security.
- Easy Installer doesn't become the app that opens `.dmg` files; you run it from Tuna.
- Cancelling takes effect when the step in progress finishes, such as copying a large app.
- A cancelled or failed install removes its staging copy. A copy left behind by a crash, or by
  quitting Tuna while the window is open, is removed by the next install once it is a day old.
- The result doesn't go back to Tuna as an item, and **Install App** needs Tuna's interface, so it
  can't run silently from the `tuna` CLI.

## Privacy

Everything runs on your Mac with the built-in `hdiutil`, `ditto`, `codesign`, `spctl` and `xattr`
tools. Easy Installer makes no network requests. The staging copy lives in
`~/Library/Caches/com.brnbw.tuna.plugins.easyinstaller/`.
