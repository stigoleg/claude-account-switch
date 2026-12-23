---
name: claude-profiles
description: "Explains and troubleshoots Claude Profile Switcher, the macOS app that keeps several Claude accounts apart. Use when the user asks which Claude account or profile this session uses, wants a project folder to always use a certain profile (.claude-profile), gets an error such as \"No Claude profile is active\" or \"does not match a configured profile\", or says that switching profiles, signing in or the claude command does not work."
---

# Claude profiles

Claude Profile Switcher gives each Claude account its own profile with separate
settings, history and sign-in. In the terminal, `claude` starts through the
app, which picks the profile and sets `CLAUDE_CONFIG_DIR` for the session.

## Limits

- **Never read credentials**: `.credentials.json`, `config.json`, cookies or
  the keychain. No question here needs them.
- **Never edit the app's own files**: `profiles.json`, `dispatcher.json`,
  `operation-journal.json`, or anything under `profiles/`. Reading
  `dispatcher.json` is fine. A wrong edit can leave the user without access to
  their profiles.
- **You cannot switch the active profile.** That quits Claude Desktop, so the
  user does it from the app's menu bar icon.

## Which profile is this session using?

1. Run `echo "$CLAUDE_CONFIG_DIR"`. A path that ends in `profiles/<ID>/cli`
   belongs to the profile with that ID. Empty means that this session was not
   started through the app.
2. Look the ID up in `~/.config/claude-profile-switcher/dispatcher.json`. Each
   entry in `profiles` has an `id`, a `name`, `aliases` and a `cliPath`.
3. Explain why it was chosen. The first match wins:
   1. The nearest `.claude-profile` in the current folder or a parent folder.
   2. For a `claude` started inside another Claude session: that session's
      profile.
   3. The active profile, `activeProfileID` in the same file.

Answer with the profile's name and the reason, not the ID.

A session keeps its profile until it ends. Switching in the app or changing
`.claude-profile` affects new sessions only.

## Pin a folder to a profile

A `.claude-profile` file with a profile name on the first line decides the
profile for that folder and everything below it. The user can also do this in
the app: Settings → Terminal → Pin a Folder to a Profile.

1. Get the exact names from `dispatcher.json`. Ask which one if it is unclear.
2. Tell the user if the folder or a parent already has a `.claude-profile`, and
   ask before replacing it.
3. Write the name to `.claude-profile` in the project's top folder.
4. In a Git repository, suggest adding the file to `.git/info/exclude`: profile
   names are personal, and a colleague's `claude` stops with an error if it
   uses the app and the name does not exist there.

Renaming a profile in the app is safe; the old name keeps working. To unpin,
delete the file.

## When something does not work

Run the app's own check. It only reads:

```bash
"/Applications/Claude Profile Switcher.app/Contents/MacOS/ClaudeProfileSwitcher" --doctor --json
```

If the app is not there, find it with
`mdfind "kMDItemCFBundleIdentifier == 'com.stigole.ClaudeProfileSwitcher'"`.

Exit status 1 means that it found something, not that the check failed. In
`findings`, `severity` is `error`, `warning` or `ok`. Explain the errors first,
then the warnings, in plain words: what it means for the user and what fixes
it. Leave out the `ok` ones. The report can contain profile names and folder
paths, so do not send it anywhere.

How to fix a finding:

- **In the app** (recommended): menu bar icon → Diagnose & Repair. It has a
  button for each finding it can repair and explains what will happen.
- **From here**: `--doctor --fix` applies the safe repairs only. Run it **only
  when the user asks for it**, and tell them first that the app must be quit.
- **A finding without `repair`** has to be solved by the user; its `detail`
  says how.

Common errors from `claude` itself:

| Message | Cause and fix |
|---|---|
| No Claude profile is active | Profiles are turned off or setup is unfinished. Open the app. |
| does not match a configured profile | `.claude-profile` has a misspelled or deleted name. Correct the file. |
| real claude executable could not be found | Claude Code is not installed, or was moved. Install it, then open the app. |
| refused to dispatch recursively | A wrapper or alias called `claude` starts itself. Check `type -a claude`. |
| Not logged in | This profile has no sign-in yet. Run `claude auth login`, or sign in from the app. |
