---
categories: [security]
warnings: [accessibility]
support_url: https://github.com/tunaformac/TunaExtensions/tree/main/PasswordStoreExtension
privacy_url: https://github.com/tunaformac/TunaExtensions/tree/main/PasswordStoreExtension#privacy
---
Open **Password Store** in Tuna and search an existing `pass` store by entry name. Select an entry to see its **Password**, labeled fields and one-time code, when present. If GPG takes longer to unlock, follow its prompt and choose **Show Fields** again once Tuna says the fields are ready. Press Return to paste a field into the app you were using, or press Tab and choose **Copy**.

Use **Insert** or **Generate** from the entry list to add a password. Select an existing entry and press Tab to rename, move or delete it. Tuna asks you to confirm deletion. Reopen Password Store after a change to see the updated entries.

You need the `pass` and GnuPG command-line tools and access to your store’s GPG key. Tuna looks in `~/.password-store/` by default. Change the directory or the tools’ search paths under **Settings → Sources → Password Store**.

Entries are decrypted locally when you open them or use a field. The extension makes no network requests. Local tools use your GPG configuration and Git hooks. Global search shows the Password Store command. Entry names and field labels stay in the launcher’s temporary lists. Paste requires Tuna’s Accessibility permission. Copied values are marked concealed and cleared after 30 seconds if the clipboard is unchanged. An optional GPG passphrase is kept in Keychain.
