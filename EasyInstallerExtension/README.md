# Easy Installer

Install an app from a disk image (`.dmg`) without dragging it to Applications yourself. The idea
comes from Jeff Schumann's [EasyDMG](https://github.com/jeff-schumann/EasyDMG); no code is reused.

Requires Tuna 0.113 or later and macOS 15 or later.

## Install App

Select a `.dmg` file and run **Install App**. Easy Installer then works through these steps:

1. It mounts the image out of sight (read-only, not shown in Finder).
2. It copies the app to a staging folder and unmounts the image.
3. It runs the check macOS runs: `codesign --verify --deep --strict` and
   `spctl --assess --type execute`.
4. It moves the app to the install folder.
5. It moves the disk image to the Trash and opens the app. The app opening is your sign that the
   install finished.

Apps go to the folder in the **Install apps in** setting (default `/Applications`). The install
runs in the background on Tuna's shelf, which shows why an app was refused, why an image was
opened by hand, or what went wrong.

## Replace App

If the install folder already has an app with the same name, nothing moves yet. The shelf shows a
**Replace** item instead. Press Enter on it to run **Replace App**, and Tuna asks you to confirm.

- **Replace:** the installed app goes to the Trash, the new one takes its place, the disk image
  goes to the Trash, and the app opens.
- **Cancel:** the installed app and the disk image stay where they are, and the staging copy is
  removed.

Your confirmation covers only the copy you reviewed. If the installed app was updated, swapped or
removed in the meantime, or an app appeared where there was none, Easy Installer stops without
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
- holds no app, or holds more than one app.

## Allow apps from anywhere

The **Allow apps from anywhere** setting is off by default.

- **Off:** apps from unidentified developers are refused. That covers apps that aren't notarized,
  aren't signed, or are ad-hoc signed.
- **On:** Easy Installer installs those apps and removes their download flag
  (`com.apple.quarantine`), so macOS opens them. This applies only to apps installed this way.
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
- A cancelled or failed install removes its staging copy. A copy left behind by a crash, or by a
  **Replace** item you never confirmed, is removed by the next install once it is a day old.

## Privacy

Everything runs on your Mac with the built-in `hdiutil`, `ditto`, `codesign`, `spctl` and `xattr`
tools. Easy Installer makes no network requests. The staging copy lives in
`~/Library/Caches/com.brnbw.tuna.plugins.easyinstaller/`.
