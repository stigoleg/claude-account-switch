---
name: claude-profiles
description: "Explains and troubleshoots Claude Profile Switcher, the macOS app that keeps several Claude accounts apart. Use when the user asks which Claude account or profile this session uses, wants a project folder to always use a certain profile (.claude-profile), wants to start one session with another profile, asks about the claude-profile command, gets an error such as \"No Claude profile is active\" or \"does not match a configured profile\", or says that switching profiles, signing in or the claude command does not work."
---

# Claude profiles

Claude Profile Switcher gives each Claude account its own profile with separate
settings, history and sign-in. In the terminal, `claude` starts through the
app, which picks the profile and sets `CLAUDE_CONFIG_DIR` for the session.

The app also installs `claude-profile`. If it is not on the `PATH`, use
`~/.config/claude-profile-switcher/bin/claude-profile`. Versions up to 2.0.0 do
not have it; suggest updating the app.

## Limits

- **Never read credentials**: `.credentials.json`, `config.json`, cookies or
  the keychain. No question here needs them.
- **Never edit the app's own files**: anything in
  `~/.config/claude-profile-switcher/` or `ClaudeProfileSwitcher/`. A wrong edit
  can leave the user without access to their profiles.
- **Do not switch the active profile.** `claude-profile use` closes Claude
  Desktop, and with it this session if it runs there. Tell the user to run it,
  or to click the app's menu bar icon.

## Which profile is this session using?

1. Run `echo "$CLAUDE_CONFIG_DIR"`. A path that ends in `profiles/<ID>/cli`
   belongs to the profile with that ID. Empty means that this session was not
   started through the app.
2. Find the ID in `claude-profile list --json` to get the name.

Answer with the name, not the ID. A session keeps its profile until it ends:
switching or pinning affects new sessions only.

## Which profile will `claude` use here, and why?

Run `claude-profile current`. The first of these that applies decides:

1. A profile chosen with `claude-profile run`, for that session and any
   `claude` started inside it.
2. The nearest `.claude-profile` in the current folder or a parent folder.
3. For a `claude` started inside another Claude session: that session's profile.
4. The active profile.

To start one session with another profile without switching, the user runs
`claude-profile run "<name>"` in a new terminal window.

## Pin a folder to a profile

A `.claude-profile` file with a profile name on the first line decides the
profile for that folder and everything below it. The user can also do this in
the app: the profile’s page → Folders → Pin a Folder….

1. Get the names from `claude-profile list`. Ask which one if it is unclear.
2. Look for a `.claude-profile` file in the folder and its parent folders. If
   there is one, tell the user which profile it names and ask before changing
   it. Do not rely on `claude-profile current` for this: it says nothing about
   pins in a session that was started with `claude-profile run`.
3. Run `claude-profile pin "<name>" <folder>` for the project's top folder.
4. In a Git repository, suggest adding the file to `.git/info/exclude`: profile
   names are personal, and a colleague's `claude` stops with an error if it
   uses the app and the name does not exist there.

`claude-profile pins` lists the pinned folders, and `claude-profile unpin
<folder>` removes a pin. Renaming a profile in the app is safe; the old name
keeps working.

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

- **In the app** (recommended): Settings → Diagnose & Repair. It has a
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
