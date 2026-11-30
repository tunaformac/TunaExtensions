---
categories: [developer]
support_url: https://github.com/tunaformac/TunaExtensions/tree/main/OpenTerminalHereExtension
---
Select a folder or a file and run **Open Terminal Here** to open it in your terminal. A file opens the folder that contains it, and text that is an existing path works too.

Choose your terminal in the extension's **Terminal** setting: Alacritty, Ghostty, iTerm2, kitty, Terminal, Warp, or WezTerm. The default is Terminal. If the one you chose isn't installed, the action fails instead of opening another app.

The action only checks that the path exists and hands the folder to your terminal. It needs no permissions and makes no network requests.
