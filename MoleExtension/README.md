# Mole

Clean, check and tidy your Mac from one window. It is an interface for
[Mole](https://github.com/tw93/mole), the command-line tool by tw93, and isn't affiliated with that
project. The set of tools follows the
[Mole extension for Raycast](https://github.com/raycast/extensions/tree/d7ce3b9d4d40775612d2dc5c5e760c454c67bce7/extensions/mole) (MIT).

The window is adapted from [gambithunt/tuna-extensions](https://github.com/gambithunt/tuna-extensions)
(MIT; the notice is in `MoleWindow.swift`).

Requires Tuna 0.113 or later and macOS 15 or later. If Mole isn't installed, the window offers to
install it:

- **With Homebrew**, it runs `brew install mole` in the background.
- **Without Homebrew**, it opens Mole's own
  [install script](https://github.com/tw93/mole#quick-start) in your terminal, which can ask for your
  password. Press ⌘R in the window when it is done.

It was built with Mole 1.77 and 1.78. The window reads text Mole prints for people, so a later
version can change something it relies on. The window uses Liquid Glass on macOS 26 or later, and a
standard blur on macOS 15.

## Tools

Run **Mole** and choose a tool on the left.

| Tool | What it does |
| --- | --- |
| System Status | Health score, processor, memory, disks, battery, network and the busiest processes |
| Clean System | Shows the caches, logs and temporary files Mole would remove, then runs `mo clean` |
| Optimize System | Shows what Mole would refresh or repair, then runs `mo optimize` |
| Uninstall App | Moves an app and the files Mole finds for it to the Trash |
| Analyze Disk | Measures folders so you can open the largest ones and trash what you don't need |
| Purge Dev Artifacts | Lists old `node_modules`, `dist`, `target` and similar folders to trash |
| Clean Installers | Lists `.dmg`, `.pkg`, `.iso` and `.xip` files directly in Downloads, Desktop and Documents |
| Update Mole | Shows the version and runs `mo update` |

## Keys

| Key | Action |
| --- | --- |
| ↑ ↓ | Move through the menu on the left, or through the tool's list |
| → ← | Go from the menu into the tool, and back. In Analyze Disk they also open folders and go back |
| Return | Go into the tool; there, its main action |
| ⌘1–⌘8, Tab, ⇧Tab | Switch tools directly |
| ⌘Return | Show in Finder |
| ⌘⌫, ⇧⌘⌫ | Trash the selected item, or all (Purge and Installers) |
| ⌘R | Check again |
| ⌘T | Do the same job in your terminal |
| Esc | Cancel, clear the search, go back, or close |

## What gets removed

Nothing is removed until you confirm it in a macOS dialog. Return never presses a button that removes
something; click it, or use Tab and Space with keyboard navigation turned on in System Settings.

- **Clean System** deletes files for good, and **Optimize System** changes caches and settings directly.
  Mole checks again when you confirm, so
  the result can differ a little from the preview. Files Mole lists but doesn't clean say "Not cleaned".
- **Everything else goes to the Trash.** The space is free once you empty it. The extension moves
  only the items the dialog lists. If a file or app was updated or swapped since the dialog opened, it
  stays and the window says so. Changes inside a folder that isn't an app aren't checked. It refuses folders macOS depends on, such as Documents or
  Library.
- **Uninstall App** asks Mole which files belong to the app. If the app is open, it is asked to quit
  first; if it doesn't, nothing is removed. If the app itself can't be moved, its files stay too.
  Files that need an administrator are named and left alone. A background helper the app started can
  run until you log out.
- **Purge Dev Artifacts** leaves out projects you worked on recently, as Mole does. **Trash All** skips
  folders in cloud storage.

## What needs Terminal

Mole can't ask for a password from this window. System caches, some optimizations and apps
installed with Homebrew are done in your terminal instead: press ⌘T. This opens a small script in the
app that opens `.command` files, and the script deletes itself when it starts.

Closing the window stops a scan, but not a change you confirmed. Its result is there when you open
the window again. **Stop** ends a change early, and so does turning the extension off; what was
already done stays done.

## Settings

| Setting | Default |
| --- | --- |
| Mole path | Found automatically |
| Analyze Disk starts in | Ask each time |
| Refresh System Status every (seconds) | 5 |

## Limits

- The menu bar item, the widget and the Touch ID command of the Raycast extension aren't included.
- macOS can stop Tuna from reading or trashing some files. Allow it under **Files & Folders**,
  **App Management** or **Full Disk Access** in System Settings → Privacy & Security.
- Measuring a large folder, such as your home folder, can take a few minutes.

## Privacy

The extension doesn't save or log what it finds. The network is used only when you install or update Mole, through
Homebrew or Mole's own scripts on GitHub. Mole runs on your Mac and writes its own logs.
