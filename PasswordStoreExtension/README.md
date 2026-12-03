# Password Store

Browse an existing Unix `pass` store in Tuna. Copy or paste a password, a labeled field or a time-based one-time code. Add, move and delete entries from the launcher.

## Setup

1. Install `pass` and GnuPG. With Homebrew, run `brew install pass gnupg`.
2. If you already have a store, open an entry with `pass show` to make sure your GPG key and pinentry work. To start a new store with an existing GPG key, run `pass init YOUR_GPG_KEY_ID`.
3. Install **Password Store** in Tuna. It requires Tuna 0.114 or later and macOS 15 or later. If the launcher command is missing, open **Tuna Settings → Sources → Password Store** and include **Password Store** in global search.
4. Open **Tuna Settings → Sources → Password Store** to point **Store Directory** at your store if you keep it outside `~/.password-store/`. **Executable Search Paths** accepts colon-separated directories and defaults to `/opt/homebrew/bin`. If you installed the tools elsewhere, add the directory containing them, such as `/usr/local/bin`.

Leave the optional **GPG Passphrase** empty to use your normal GPG agent and pinentry. If you set a passphrase in Tuna, the extension retrieves it from Keychain and sends it to GPG through a pipe.

## Use it

1. Focus the destination app, summon Tuna, type **Password Store** and press Return. Type any part of an entry’s store-relative path, such as `Studio/Atlas Cloud`. Browsing names does not run GPG.
2. Press Return on the entry to **Show Fields**. The first line is **Password**, including surrounding spaces. A line such as `Notes: retry: later` appears as **Notes** and delivers `retry: later`. Duplicate labels retain their places in the entry. On a slow GPG unlock, complete pinentry if prompted and wait for the **Password Store fields are ready** notice. Reopen Password Store and choose **Show Fields** on the same entry.
3. Press Return to **Paste**, or press Tab and choose **Copy**. For Paste, give Tuna Accessibility permission and focus a text field in the destination app. If the app supports neither direct insertion nor an enabled Paste menu command, use **Copy** and paste manually. Reopen the entry if its encrypted file changed while the field list was open.
4. After a successful Copy or Paste, the entry comes first for just under two minutes. If you used the first-line password, **OTP** comes first when you reopen the entry within that window.

**Insert** and **Generate** are available even in an empty store. Insert takes a relative path, a password and optional multiline metadata. Generate uses your `pass` defaults. To move or delete an entry, select it, press Tab and choose **Rename or Move** or **Delete…**. Enter the complete destination path for a move. Deletion requires confirming the named entry. After a successful change, reopen Password Store to see the updated entries.

A move re-encrypts the original bytes for the destination’s recipients. If the source changes or cannot be removed safely, the extension keeps the available copies and reports the outcome. In Git-backed stores it commits only the affected entry paths. Moving or deleting the last entry in a folder can leave the empty folder on disk.

### One-time codes

Put a standard `otpauth://totp/…` URI on a metadata line. The first supported URI supplies **OTP**. The extension generates the code at delivery time, including if you leave the field picker open across a rollover. It supports SHA-1, SHA-256 and SHA-512, six or eight digits and positive whole-second periods. The defaults are SHA-1, six digits and 30 seconds. An invalid URI leaves the ordinary fields available. Tuna computes codes locally using CryptoKit.

## Privacy

- The extension browses files in the configured store and uses local `pass`, GPG and, for Git-backed stores, Git. The extension makes no network requests. Local tools still use your GPG configuration and Git hooks. Plaintext passes through Tuna’s process when you open an entry or deliver a field.
- Global search indexes the Password Store command. Entry names and field labels appear in temporary results. Password Store actions disable Tuna command history. The resume record stays in process memory for use within two minutes. It contains the store path, entry name, time and whether you used the first-line password.
- Paste uses Accessibility to insert into the focused field in the previous app. Copy and the Paste menu fallback mark the clipboard item as concealed, transient and local to this Mac. Other clipboard managers may handle those markers differently. The extension clears the item if unchanged after 30 seconds for Copy or two seconds for the Paste fallback.
- Tuna saves the optional GPG passphrase in Keychain. With that setting empty, GPG handles unlocking through its agent and pinentry.

## Development

From the TunaExtensions repository root, build and install into Tuna’s development extensions folder. Restart Tuna to load the framework.

```sh
./scripts/tuna-extension install --scheme PasswordStoreExtension --release
```

In a standalone checkout, build with `xcodebuild -project PasswordStoreExtension.xcodeproj -scheme PasswordStoreExtension -configuration Release -destination 'generic/platform=macOS' -derivedDataPath build build`. Quit Tuna, copy `build/Build/Products/Release/PasswordStoreExtension.framework` into `~/Library/Application Support/Tuna/ExtensionsDev/`, then reopen Tuna. Approve the local extension if Tuna asks.

From the directory containing `PasswordStoreExtension.xcodeproj`, run the offline suite with full Xcode. For the integration suite, prefix the same command with `TEST_RUNNER_TUNA_PASSWORD_STORE_INTEGRATION_TESTS=1`. The integration tests need `pass` and GnuPG and use their own short-lived keys and disposable stores.

```sh
xcodebuild -project PasswordStoreExtension.xcodeproj -scheme PasswordStoreExtension \
  -configuration Debug -destination 'platform=macOS' -derivedDataPath build test
```
