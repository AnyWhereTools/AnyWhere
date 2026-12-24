# TAPD bug reminders

English · [简体中文](README.zh.md)

1. In an AnyWhere build with the `polling` capability, import this folder under Extension Packs, review it and enable the launcher.
2. Search for `tapd` and enter a personal access token in the native secure field. You can also save or clear it in the pack settings. Use read-only user, project, bug and optional comment permissions.
3. Test the connection to check identity and project membership. Run a manual check to verify accessible projects and todos. Each project's first successful check sets a silent baseline. Checks default to 30 seconds with a 30–180 second range and optional local time windows. Overnight windows belong to the start day. Comment monitoring also starts with a silent baseline.
4. Choose projects under “监控项目” and save. All projects are selected by default, including new memberships. Manual and automatic checks query only selected projects. Clearing all keeps project discovery active without querying bugs. The next check removes excluded todos and reminders. Reselecting a project creates a fresh silent baseline.
5. Panels announce new assignments, transfers and reopened bugs. Status changes, comments and macOS notifications are optional. Open the detail link or snooze for ten minutes. System notifications require permission. Keep AnyWhere running after closing the page.

Only read requests go to `api.tapd.cn`. Details open at `www.tapd.cn`. The host encrypts the token. Project names, bug titles, statuses and reminders are stored locally and can be removed on uninstall. Notifications may show titles.

Account and project metadata refresh hourly and on manual checks. A 401 pauses checks and a 429 defers them for five minutes. Polling resumes when connectivity returns. Assignments that disappear between snapshots may be missed. The host allows 20 seconds per command and retains up to 50 reminders. Run `node scripts/test-tapd.mjs` from the repository root for offline tests.
