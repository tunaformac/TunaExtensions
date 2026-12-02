---
categories: [tasks, productivity]
warnings: [network]
support_url: https://github.com/tunaformac/TunaExtensions/tree/main/VikunjaExtension
---
Search and browse the open tasks in your self-hosted **Vikunja**, add new ones from any text, and mark them done without leaving Tuna.

Select **Vikunja** and type to search open tasks by title and description, or browse them grouped as Overdue, Today, Next 7 Days, Later and No Due Date. **Projects** lists your projects; browse into one to see its sub-projects and open tasks.

Select any text and run **Add to Vikunja** to file it in your default project, or **Add to Vikunja Project** to pick the project. **New Vikunja Task** is a quick-capture entry: select it, choose **To…** and type the title. **Mark Done** completes a task, and Return opens it in Vikunja.

Connect one or more servers in the extension's settings with the server's HTTPS URL and an API token that can read and write Projects and Tasks. With several connections, tasks, projects and errors are labelled by connection.

Long lists are cut off after six pages of open tasks (usually 300; two pages, usually 100, for a search), with a row saying so.

## Privacy

Tuna talks only to the Vikunja servers you connect, over HTTPS, with the API token you entered. The token is kept in the macOS Keychain and is never sent to another address: a redirect to a different host is refused. Requests are made only when you search, browse or run an action.
