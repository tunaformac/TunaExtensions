---
categories: [notes]
support_url: https://github.com/tunaformac/TunaExtensions/tree/main/NotePlanExtension
requires_app: true
warnings: [automation]
---
Find any NotePlan note or folder by title and open it with **Open in NotePlan**, in a new window, or in split view. Jump to today's, tomorrow's, or yesterday's daily note, or to this month's, quarter's, or year's note.

Select or type some text and run **Add to Today in NotePlan**, **Add Task to Today in NotePlan**, **Append to NotePlan Note...**, **Create NotePlan Note**, or **Search NotePlan**. Select a note and run **Append Text...** to add a line to it.

Browse **NotePlan Plugin Commands** to run the commands of your NotePlan plugins with **Run in NotePlan**. They run plugin code in NotePlan, so they stay out of global search until you add them in Settings › Sources › NotePlan.

You need NotePlan 3.20.2 or later. Tuna asks NotePlan for the list of notes, so macOS asks you once to let Tuna control NotePlan. Tuna never starts NotePlan to do this: the lists load when NotePlan launches and refresh each time you leave it, and the last lists stay searchable while NotePlan is closed. Tuna keeps note titles, paths and plugin command names on your Mac, never note content.
