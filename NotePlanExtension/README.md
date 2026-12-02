# NotePlan Extension

Search and open [NotePlan](https://noteplan.co) notes, folders, and calendar notes from Tuna, run NotePlan plugin commands, and capture text into NotePlan.

Requires **NotePlan 3.20.2 or later**: the first release with the `listNotes` and `listInstalledPlugins` scripting commands and the `YYYY-MM`, `YYYY-Qn` and `YYYY` forms of the x-callback `noteDate` parameter. With an older NotePlan the sources say "Update NotePlan to 3.20.2".

## What it adds

**Sources**

- **NotePlan Notes** — every project note and folder, as NotePlan lists them. In global search.
- **NotePlan Calendar Notes** — Today, Tomorrow, Yesterday, This Month, This Quarter, This Year. In global search.
- **NotePlan Plugin Commands** — every visible command of the enabled NotePlan plugins. Running one runs plugin code in NotePlan, so this source starts **outside** global search: browse it from NotePlan in Tuna (→), or add it under Settings › Sources › NotePlan › NotePlan Plugin Commands › **In global search: All**.

Tuna up to 0.113 adds a newly installed extension with "In global search: None" for every source (fixed in the next Tuna release). Until then, set **In global search** to **All** for NotePlan Notes and NotePlan Calendar Notes in Settings › Sources › NotePlan, and restart Tuna.

Select NotePlan in Tuna and press → to browse all three.

**Actions**

| Subject | Action |
| --- | --- |
| Note, folder, calendar note | Open in NotePlan |
| Note, calendar note | Open in New NotePlan Window, Open in NotePlan Split View, Append Text... |
| Text | Add to Today in NotePlan, Add Task to Today in NotePlan, Append to NotePlan Note..., Create NotePlan Note, Search NotePlan |
| Plugin command | Run in NotePlan |
| NotePlan (the app) + text | Search, Create Note, Add to Today, Add Task to Today |

## How it reads NotePlan

The extension never opens NotePlan's storage (local folder, iCloud Drive, CloudKit, or a shared space). It asks the running NotePlan through Apple Events, only if it is running and with a 10-second timeout:

```applescript
if application id "co.noteplan.NotePlan3" is running then
  with timeout of 10 seconds
    tell application id "co.noteplan.NotePlan3"
      listNotes
      listNotes of type "folders"
      listInstalledPlugins
    end tell
  end timeout
end if
```

All three commands return JSON. All actions open `noteplan://x-callback-url/…` links (`openNote`, `addText`, `addNote`, `search`, `runPlugin`).

**When the lists refresh:** when Tuna starts, when NotePlan launches (after a few seconds, once it has loaded its notes), and each time you leave NotePlan. Tuna never starts NotePlan to scan. Before NotePlan has run once, the sources say "Open NotePlan to load your notes". NotePlan returns no notes without a subscription or trial; the source then says so.

Both the App Store / direct build (`co.noteplan.NotePlan3`) and the Setapp build (`co.noteplan.NotePlan-setapp`) are supported.

## Privacy

- macOS asks once to let Tuna control NotePlan (Privacy & Security › Automation). No Full Disk Access is needed, and the extension makes no network requests.
- To keep notes searchable while NotePlan is closed, the last lists are cached in Tuna's caches folder, in `com.brnbw.tuna.plugins.noteplan/notes.json` (note titles, paths and change dates) and `plugins.json` (plugin and command names). Note content is never read or stored. The files stay when you turn the sources off or remove the extension; delete that folder to remove them.
- Logs contain no note titles, paths or typed text.

## Limitations

- Weekly notes are not offered: their numbering follows NotePlan's first-day-of-week setting.
- Tasks are added as `- [ ] text`, which NotePlan reads as a task with every task-marker setting.
- Notes in `@Trash` are left out.
- Item IDs come from note paths, so moving or renaming a note in NotePlan resets its ranking in Tuna.

## Development

From the repository root:

```bash
./scripts/tuna-extension install --scheme NotePlanExtension --restart
./scripts/tuna-extension logs --last 20m
```

In Tuna, type `.` to enter text mode before you run a text action.
