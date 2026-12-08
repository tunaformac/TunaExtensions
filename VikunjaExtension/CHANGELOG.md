# Vikunja Extension Changelog

## 0.1

- Initial release: live task search, due-date browsing with a By Project group, project
  browsing, Open in Vikunja, Mark Done, Add to Vikunja, Add to Vikunja Project, and the New
  Vikunja Task quick-capture entry.
- Server URLs must use HTTPS (plain HTTP only for `localhost` and literal loopback
  addresses), since the API token is sent with every request. Redirects to another host,
  port, or to plain HTTP are refused. Requests give up after 20 seconds without a response
  and after 60 seconds in any case.
- With several connections, one failing server shows its error in its own group without
  hiding results from the others. Tasks, projects, groups, and errors are labelled with
  their connection (plus the server host, user name, or position when names repeat) so
  same-named projects can be told apart.
- Tasks added without choosing a project go to the default connection only. If its API token
  can't be read, or the default connection was removed while several remain, the add fails
  with a message instead of using another account.
- Task lists stop after six pages of open tasks (two per search), which is 300 (100) unless
  the server caps page sizes lower, and say so when cut off; project lists are fetched in
  full.
- Requires Tuna 0.96 / TunaKit 1.22.0 and macOS 15.
