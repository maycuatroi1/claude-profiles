# Claude Profiles

A macOS menu bar app that runs Claude Desktop under several accounts side by side, for example a personal and a work account, and switches between them in one click. It can also share your Code tab session history between those accounts.

> **Unofficial.** Not affiliated with or endorsed by Anthropic. It relies on Electron's `--user-data-dir` flag and on Claude Desktop's internal session file layout. A Claude Desktop update can change either one.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/menu-dark.png">
  <img src="docs/menu-light.png" width="420" alt="The Claude Profiles menu with two running profiles, Personal and Work">
</picture>

## What it does

- **One profile per account.** A profile is a separate Claude data folder, signed in to its own account. The default profile is Claude's own folder (`~/Library/Application Support/Claude`). Profiles can run at the same time.
- **Switch in one click.** Click a profile, or press ⌘1 to ⌘9 while the menu is open. A running profile comes to the front and its window reopens if you had closed it. A stopped profile is started.
- **Add a profile.** A new Claude window opens; sign in there with the other account. You can also point a profile at an existing folder. Folders like `~/ClaudeWork` that you already started with `--user-data-dir` are picked up on first run.
- **Share Code tab history.** Sessions you start in the Code tab of one profile show up in the others.
- **See every open Code session.** The menu lists the Code sessions open right now in each running profile, newest first. Click one to open it in its profile. A warning sign marks a session open in two profiles at once.
- **Notifications that name the profile.** When a Code session finishes its turn or asks you a question, Claude Profiles posts a notification titled with the session and the profile. Clicking it opens that session in that profile. macOS asks once whether Claude Profiles may send notifications; if they are off, the menu shows a *Turn On* button. Turn off Claude's own notifications (System Settings, Notifications, Claude) so each one arrives once.
- **Several profiles side by side.** The arrange button in the menu header (or `--arrange`) places every running profile in its own slot: one display each when there are enough displays, otherwise columns, and two rows past three windows on one display. It needs the Accessibility permission. Each profile remembers its slot, so it opens there again next time.
- **A name tag on every window.** A small tag in the profile's colour sits just above each Claude window, or just inside its top edge when the window touches the menu bar, so you can tell side-by-side accounts apart. It follows the window and hides with it. Turn it off with *Profile name on each window*.
- **Sessions that wait for you.** ⌃⌥` opens a panel with every open Code session of every running profile: first the ones with a question for you, then the ones that finished a turn you have not looked at, then the ones working, then the rest. Type to filter by title, folder or profile; ↑ ↓ and ↩ open one in its profile; esc closes. The menu bar shows how many sessions wait for you, and the menu marks them.
- **One window, several accounts.** Set *Other profiles when switching* to *Hide*: the others keep running in the background, and with the Accessibility permission the profile you switch to opens in the same place as the one you left. ⌃⌥⇥ rotates through the running profiles and shows the profile's name in the middle of the screen.
- **Know where you are.** The menu bar icon shows the initials and colour of the profile you used last.
- Optional: quit the other profiles when you switch, and start at login.

## Limits of running one app several times

Every profile is the same Claude app, `com.anthropic.claudefordesktop`, started with a different data folder. macOS tells apps apart by that bundle id, so:

- **Notifications.** Clicking one of Claude's own notifications can bring up a different profile than the one that sent it, and that profile may then open the session under the wrong account. Claude Profiles' notifications avoid this: it sends the session link to the one Claude process of that profile. They come from the transcript in `~/.claude/projects`, so they cover a finished turn and a question, but not a tool waiting for permission, which looks like a tool still running.
- **Dock and ⌘⇥.** Every profile shows the Claude icon. Only the app itself can change its Dock icon, so Claude Profiles cannot give each profile its own. The menu bar badge and the ⌃⌥⇥ overlay are there for that.

A separate copy of Claude.app per profile, with its own bundle id and icon, would fix both, but it has to be re-signed without Claude's keychain entitlements and loses Claude's automatic updates, so Claude Profiles does not do that.

## Sharing Code session history

Claude Desktop keeps each Code session in two places:

- the transcript, in `~/.claude/projects/`, which every profile already reads;
- a small session record, in `<data folder>/claude-code-sessions/<account>/<org>/local_<id>.json`, which decides what the sidebar lists.

Claude Profiles copies those records between the profiles that have sharing turned on. Claude refuses session files reached through a symlink or a hard link, so the records are copied, not linked. The rules:

- A session missing from a profile is copied in, about once a minute and whenever a profile starts or quits.
- A session present on both sides is replaced by the copy with the newer activity, but only while the receiving profile is closed. A running Claude keeps its sessions in memory and would write over the change.
- Claude reads its session list when it starts, so restart a profile (⋯ menu, *Restart*) to see sessions copied into it.
- A session you remove from one profile stays removed there.
- *Share sessions active in* limits sharing to sessions active in the last 7, 14 or 30 days. A quieter session is not copied, and a closed profile sets its copy aside when another profile keeps the record, so each Claude loads fewer records when it starts. The copy goes to the `Aged` folder (see below) and comes back by itself once the session is active again; set-aside copies are deleted after a week. The default, *Any time*, shares everything.
- Remote Control links belong to one account and are dropped when a record crosses to another account.

Not shared: **Chat tab history**, which lives on Anthropic's servers per account, and Cowork sessions.

Keep in mind:

- When you continue a session from account A inside account B, its context is sent under account B.
- Don't keep the same session open in two profiles at once.

## Install

Requires macOS 13 or later and Claude Desktop. The app is universal (Apple silicon and Intel).

**Homebrew.**

```bash
brew install --cask maycuatroi1/tap/claude-profiles
```

Upgrade with `brew upgrade --cask claude-profiles`. The app is not notarized, so the cask clears its quarantine flag after install; see [the tap](https://github.com/maycuatroi1/homebrew-tap).

**One command.** Downloads the latest release, checks its SHA-256, installs it into `~/Applications` and starts it:

```bash
curl -fsSL https://raw.githubusercontent.com/maycuatroi1/claude-profiles/main/scripts/get.sh | bash
```

**Download.** Get `Claude-Profiles-<version>.zip` from [Releases](https://github.com/maycuatroi1/claude-profiles/releases/latest), unzip it and move `Claude Profiles.app` to Applications. The app is not notarized, so macOS blocks the first launch of a browser download. Open System Settings, Privacy & Security, and click *Open Anyway*, or run:

```bash
xattr -dr com.apple.quarantine "/Applications/Claude Profiles.app"
```

**From source.** Needs a Swift 5.9+ toolchain (Xcode or `xcode-select --install`):

```bash
git clone https://github.com/maycuatroi1/claude-profiles.git
cd claude-profiles
make install
```

Look for the two-person icon in the menu bar. The first time you switch to a running profile, macOS may ask whether Claude Profiles may control Claude; that permission is what reopens a closed Claude window.

## Terminal commands

The app binary answers a few commands too:

```bash
app="$HOME/Applications/Claude Profiles.app/Contents/MacOS/ClaudeProfiles"
"$app" --list               # profiles, accounts, Code session counts; * marks running ones
"$app" --list --json
"$app" --sessions           # Code sessions open in each running profile
"$app" --watch              # print when an open session finishes or asks a question
"$app" --notify-test        # post a test notification and say whether macOS allows it
"$app" --open work          # switch to a profile by id or name
"$app" --sync --dry-run     # count what a sync would copy and set aside
"$app" --sync
"$app" --arrange            # place the running profiles side by side
"$app" --waiting            # show or hide the open sessions panel
```

## Where things live

| What | Where |
| --- | --- |
| Profile list and settings | `~/Library/Application Support/tech.omelet.ClaudeProfiles/profiles.json` |
| Sync state | `~/Library/Application Support/tech.omelet.ClaudeProfiles/sync-state.json` |
| Copies set aside for a week | `~/Library/Application Support/tech.omelet.ClaudeProfiles/Aged/<profile id>` |
| Data folders of new profiles | `~/Library/Application Support/tech.omelet.ClaudeProfiles/Profiles/<id>` |

## Uninstall

`brew uninstall --cask claude-profiles` if you used Homebrew (add `--zap` to also move its settings and the data folders of profiles it created to the Trash). Otherwise quit the app from its menu and delete `Claude Profiles.app`, or from a clone run `make uninstall`. Without `--zap` this removes only the app. Profiles, Claude data folders and sessions stay where they are.

## Development

```bash
make test       # unit tests (swift test)
make app        # release build of build/Claude Profiles.app
make snapshot   # draw the menu with your real profiles to build/menu.png
UNIVERSAL=1 make app   # arm64 + x86_64 (needs full Xcode)
```

Started from a terminal inside a Claude Code session (for example `make install` in the Code tab), the app drops the variables Claude Code sets for its commands, so the Claude instances it opens do not inherit that session's socket and account.

Releases: bump `VERSION`, commit, then push a matching tag (`git tag v0.2.0 && git push origin v0.2.0`). The release workflow tests, builds the universal app and publishes the zip with its checksum. The Homebrew cask follows within about an hour.

Source layout, under `Sources/ClaudeProfiles/`:

- `Core/` - profiles, account detection, running instances, launching, session sync
- `App/` - entry point and the observable app model
- `Views/` - SwiftUI views of the menu window
- `Support/` - terminal commands and the icon renderer

## License

MIT
