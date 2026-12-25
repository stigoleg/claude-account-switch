<img src="docs/images/icon.webp" alt="" width="96">

# Claude Profile Switcher

A macOS menu bar app for using several Claude accounts on one Mac. Each account gets its own profile and its own color, and one click switches both Claude Desktop and Claude Code (the CLI).

> Not affiliated with Anthropic. A personal tool, shared as is.

[![build](https://github.com/stigoleg/claude-account-switch/actions/workflows/build.yml/badge.svg)](https://github.com/stigoleg/claude-account-switch/actions/workflows/build.yml)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/window-dark.webp">
  <img src="docs/images/window-light.webp" alt="The window on the page of the active profile “Personal”: signed in to Claude Desktop and Claude Code, 37% left of the 5-hour limit, 59% left of the weekly one, and the tokens used today and in the last 7 days" width="860">
</picture>

## Why

Claude assumes one account per Mac: Claude Code keeps its state in `~/.claude`, Claude Desktop in `~/Library/Application Support/Claude`. Signing in with a second account overwrites the first. `CLAUDE_CONFIG_DIR` only helps the CLI, and only where you remember to set it.

## How it works

```
~/Library/Application Support/ClaudeProfileSwitcher/profiles/
├── <personal>/
│   ├── cli/        ← used through CLAUDE_CONFIG_DIR
│   └── desktop/    ← parked here while the profile is inactive
└── <work>/
    ├── cli/
    └── desktop/
```

- **Desktop:** the active profile always lives at the real `~/Library/Application Support/Claude` (no symlink, so Cowork works). Switching swaps directories atomically on APFS, with a journal for crash recovery.
- **CLI:** a small dispatcher installed as `claude` sets the right `CLAUDE_CONFIG_DIR` and starts the real binary. Running sessions keep their account; new ones use the selected profile.

## Install

```bash
brew tap stigoleg/tap
brew install --cask claude-profile-switcher
```

If Homebrew warns that the tap is untrusted, run `brew trust --cask stigoleg/tap/claude-profile-switcher`.

Or download the notarized `.dmg` or `.zip` from the [latest release](https://github.com/stigoleg/claude-account-switch/releases/latest). Requires macOS 14 (Sonoma) or newer.

**Updates.** The app looks for new releases on GitHub and shows when there is one. Choose Update…, and it downloads, checks and installs the new version and opens again. To have that done by itself, when none of the app's windows are open, turn on "Install updates automatically" in Settings → General. Homebrew leaves updates to the app; to use Homebrew anyway, run `brew upgrade --cask --greedy claude-profile-switcher`. Version 2.0.0 and older can't update themselves, so update those with that command or a new download.

## Getting started

1. **Set up (once).** The window opens the first time you start the app. What you have in Claude now becomes your first profile. Your data is backed up first, one line is added to your shell startup files, and you sign in to Claude Code once more.
2. **Add an account.** Click the icon in the menu bar, then New Profile. Give it a name and a color, and sign in to Claude Desktop, Claude Code or both.
3. **Switch.** Click the icon in the menu bar and pick a profile. If Claude Desktop is open, it reopens with that profile. New terminal sessions use it too.

## Features

The window and the panel have the color of the active profile, so you can see at a glance who you are. If you prefer the same colors all the time, choose a [theme](#themes). A filled circle is the active profile, an open circle is one you can switch to. The rings around it show how much is used: the outer one of the 5-hour limit, the inner one of the weekly limit. Accounts with a spend limit instead have one ring. Rest the pointer on a profile to see the numbers.

**The panel.** Opens from the icon in the menu bar. Type to search, press Return to switch, or use the keys below. It shows the progress while Claude Desktop closes and opens again.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-dark.webp">
  <img src="docs/images/panel-light.webp" alt="The panel with a search field, three profiles with rings and what they have left, the usage of the one that is looked at, and buttons for opening Claude Desktop and Claude Code" width="406">
</picture>

| Key | What it does |
|---|---|
| Return | Switches to the selected profile |
| ⌘1 to ⌘9 | Switches to that profile |
| ⌥Return | Opens Claude Code with the selected profile, without switching |
| ⌘N, ⌘, | New profile, Settings |
| Esc | Clears the search, then closes the panel |

**Keyboard shortcut.** Record one under Settings → General to open the panel in the middle of the screen from any app. It is off until you do.

<a name="themes"></a>**Themes.** Settings → Appearance shows each theme as a small picture of the window. Profile Color follows the active profile. With the others, the window and the panel keep their colors when you switch. Your profiles keep their own colors either way.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-dark.webp">
  <img src="docs/images/settings-light.webp" alt="The Appearance section in Settings, with eight themes as small pictures of the window" width="860">
</picture>

**A page for each profile.** Change the name and color, sign in or out of each app, see the usage, pin folders, copy settings, or delete the profile (to the Trash). Copying settings brings MCP servers, plugins, skills and settings from another profile, never sign-ins or history, and warns when passwords or keys may come along.

**Open Claude Code with any profile.** Open Claude Code, in the panel or on a profile's page, starts a session in a new terminal window with the profile and folder you choose. The active profile and Claude Desktop stay as they are. Works with Terminal and Ghostty; choose which under Settings → Terminal. Ghostty asks you to allow it each time.

**Pin a folder to a profile.** On the profile's page, choose Pin a Folder…. `claude` then always uses that profile in the folder and everything in it. The pin is a small file, so this does the same:

```bash
echo "Work" > ~/repos/work-monorepo/.claude-profile
```

Pins that were made this way show up on the page after you have used `claude` there. Under Settings → General you can also get a notification when you use `claude` in a folder pinned to another profile than the one Claude Desktop uses.

**From the command line.** Profiles in Terminal is on after setup, for zsh, bash and fish; Settings → Terminal turns it off for each of them or altogether. Next to `claude` you also get `claude-profile`:

| Command | What it does |
|---|---|
| `claude-profile list` | Shows the profiles, and which one is active |
| `claude-profile current` | Shows which profile `claude` uses in this folder, and why |
| `claude-profile run Work [arguments]` | Starts Claude Code with a profile, without switching |
| `claude-profile use Work` | Switches, Claude Desktop included. The app asks first if Claude Desktop is open |
| `claude-profile pin Work [folder]`, `unpin`, `pins` | Pins folders and shows the pins |

`list`, `current` and `pins` take `--json` for use in scripts.

**Usage.** Profiles with a limit have rings that show how much is used, in the window and in the panel. The numbers are on the profile's page, next to a profile in the window when you rest the pointer on it, and below the list in the panel, for the profile you point at or go to with the arrow keys.

- **Limits:** how much is used and left of the 5-hour and weekly limits, and when they reset. While the window is open, and when you open the panel, the app has Claude Code ask for them with each profile's own sign-in, at most every five minutes. That uses no tokens and needs a recent Claude Code. The shared Claude setup below also updates them while you work in a terminal. The time next to them says how old they are. Limits for a single model are not shown; type `/usage` in Claude Code to see them.
- **Spend limits:** Team and Enterprise accounts show what is spent and left in money. So does Claude Code behind a company gateway that sets a limit for you, but only with the shared Claude setup. If your account is billed only by use, the app shows what Claude Code last saved. Claude Code updates that now and then while you use it in a terminal, and when you type `/usage` there. A limit for the whole organization is not included, because Claude Code doesn't tell it.
- **Tokens:** how many you used today and in the last 7 days. The app counts them from the history of that profile's terminal sessions on this Mac. What Claude reuses from its cache is shown apart. Claude says how much is left only in percent or money, so the app can't show it in tokens.

**iCloud sync.** Keeps the names, colors and deletions of your profiles the same on all your Macs. Sign-ins never sync, and a profile deleted on another Mac is not removed here without asking.

**Shared Claude setup (optional).** A bundled Claude Code setup you can install per profile: a `CLAUDE.md` operating model, four subagents (`code-scout`, `doc-researcher`, `implementer`, `verifier`) with the Karpathy coding principles built in, two skills (`claude-profiles` answers which account a session uses and helps when something doesn't work, `deliverable-production` writes polished documents), a status line that also shows the profile, and a hook that pins subagent models. Add it on the profile's page, or when creating a profile. Updating it updates every profile that uses it.
- Your own skills, hooks and settings are kept, and `settings.json` is backed up first.
- "No permission prompts" is a separate choice that is off by default.
- The status line and the hook need [jq](https://jqlang.org) (`brew install jq`).
- Details and developer scripts are in [`SharedConfig/`](SharedConfig/README.md).

**Diagnose & Repair.** A section in Settings that checks your profiles, Claude Desktop's Cowork files, the `claude` command and the shared setup. Checking changes nothing. Fixes are per item, and Copy Report gives text you can paste into a support request. The same report works without the UI:

```sh
"/Applications/Claude Profile Switcher.app/Contents/MacOS/ClaudeProfileSwitcher" --doctor [--json] [--fix]
```

`--fix` only runs safe repairs and refuses while the menu bar app or Claude Desktop is running.

## Troubleshooting

| Symptom | Fix |
|---|---|
| Cowork: `failed to open SDK binary … too many levels of symbolic links` | Run Diagnose & Repair. Either the Desktop folder is still a symlink from version 1 (the fix is setup), or there is a symlink in `claude-code-vm`/`vm_bundles`. The fix moves that folder to `ClaudeProfileSwitcher/repairs/` and Desktop downloads a fresh one. Delete the moved copy once Desktop works, because `vm_bundles` can be many GB. |
| "Something needs repair before you can switch profiles" | Choose Diagnose & Repair… next to the message. It explains what is wrong and what each repair does. |
| "No Claude profile is active" in the terminal | Profiles are turned off or setup is not finished. Click the icon in the menu bar; the panel shows how to go on. |
| An open terminal still uses the old account | Expected. Open a new terminal. |
| Claude Desktop won't quit during a switch | The app force quits after 8 seconds. If that fails, quit it manually and retry. |
| Go back to how things were before setup | Settings → General → Backup → Manage → Restore… |
| Stop using the app | Settings → General → Turn Off…. Claude goes back to its standard folders with the active profile's data. Your other profiles stay on disk, and you can turn it on again. Don't move profile folders by hand. |

## Privacy

Profile data stays on disk with normal permissions, as with Claude's own defaults. iCloud sync carries metadata only. To count tokens, the app reads Claude Code's session files on your Mac, and keeps only the numbers, in memory. To show your limits, it starts Claude Code, which asks Anthropic with its own sign-in, and reads what Claude Code saved about them in its own `.claude.json`. The app never reads the sign-in. It saves only the limits and the ID of the account they are for, in the profile. The app asks GitHub for the newest release when it opens and once a day; it sends nothing about you or your profiles, but GitHub sees your IP address, as with any web request. Turn this off in Settings → General → Updates. The app isn't sandboxed, because managing files outside its own container is its job. Releases are Developer ID signed, hardened and notarized, with SHA-256 checksums and an SPDX SBOM. An update is installed only if it has the same developer signature as the app you run and is notarized by Apple.

## Development

Requires the Swift 6 toolchain (Xcode 16+).

```bash
make build    # ./build/Claude Profile Switcher.app
make run      # build and launch (use this, not Xcode's Run, to get the menu bar behaviour)
make test     # unit tests
make lint     # swift format lint
make          # all targets
```

**Releasing.** Signing and notarization run locally, so the Developer ID key never leaves the Mac. Put the signing values in `.env` (gitignored, see [SIGNING.md](SIGNING.md)), then run:

```bash
make release-check VERSION=2.1.0   # lint, tests, signed and notarized dist/; pushes nothing
make release VERSION=2.1.0         # the same, then tag, push and create the GitHub release
```

The published release triggers [`cask.yml`](.github/workflows/cask.yml), which updates [`stigoleg/homebrew-tap`](https://github.com/stigoleg/homebrew-tap) from `Packaging/homebrew/`. Versions such as `2.1.0-rc.1` become prereleases and leave the cask alone. [`build.yml`](.github/workflows/build.yml) runs lint, tests and builds on macOS 15 and 26 for every push and PR. GitHub no longer offers macOS 14, so test that by hand. [`release.yml`](.github/workflows/release.yml) is a manual CI fallback that needs the signing secrets. The git tag is the version; untagged builds are `0.0.0-dev`.

```
Sources/ClaudeProfileSwitcher/       app entry point (+ --doctor)
Sources/ClaudeProfileDispatcher/     claude and claude-profile in the terminal
Sources/ClaudeProfileSwitcherCore/   models, services, UI
Tests/                               XCTest suite
SharedConfig/                        optional shared Claude setup, bundled into the app
Packaging/homebrew/                  cask template
Scripts/, Makefile, build-app.sh     build, sign, package, release
```
