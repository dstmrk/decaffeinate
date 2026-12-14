# Decaffeinate

A tiny macOS menu bar app that keeps a MacBook awake with the lid closed, so long-running jobs (AI coding agents, builds) keep working on a fraction of the power.

Decaffeinate is a fork of [Pilot Light](https://github.com/CyrisXD/pilot-light) by [sudolabs](https://pilotlight.sudolabs.nz). The idea, the original design and the measurements below are theirs. This fork has since restructured the code into separate modules, fixed bugs, simplified setup for non-technical users and added one-click updates and a virtual display for agents. It has its own minimal page ([decaffeinate-app.pages.dev](https://decaffeinate-app.pages.dev), source in [`site/`](site)), and its update check looks for this fork's releases.

## What it does

When the lid closes while you're logged in, Decaffeinate:

- keeps the Mac awake (power assertions like `caffeinate` can't survive a lid close; this uses the system sleep setting that can),
- switches to Low Power Mode, then restores your exact battery and charger settings when the lid opens,
- turns the display off,
- lets the Mac sleep anyway when it gets hot: on battery as soon as it runs warm, since a closed MacBook in a bag can't cool down; on power only once macOS starts slowing it down, so long builds on a desk can finish. It also sleeps when the battery drops below your limit (20% by default, set under **Settings**).

When Decaffeinate puts a closed Mac to sleep on its own, for heat, battery or because the last job is done (below), the menu says when and why, for example **Slept at 03:12: battery 19%**, with the date once a day has passed. The line stays until the next time Decaffeinate keeps the Mac awake with the lid closed.

It keeps working behind the lock screen. Log out or switch users, and closing the lid sleeps the Mac as normal. To let it sleep, quit Decaffeinate or use **Sleep now**. With an external display connected, a closed lid is treated as a normal desk setup and left alone.

An agent that works from screenshots (computer use) sees nothing once the lid closes: macOS has no active display left. Turn on **Settings › Don't lock while lid is closed** (off by default) and Decaffeinate gives it a 1280×800 virtual display instead of turning the screen off, and keeps that display from sleeping. The trade-off: the Mac never locks while the lid is closed, so whoever opens it gets an unlocked Mac; while the option is on, the menu bar cup shows an open padlock. The display goes away when the lid opens and on every path that ends the stay-awake. The option is hidden if your macOS doesn't offer virtual displays.

It costs battery: on a MacBook Air on battery with the lid closed, the whole Mac drew 0.45 W with the option off and about 2.6 W with it on (`measure.sh`, 15 minutes each), so a closed Mac lasts hours instead of days. The cost is keeping a display awake, not the virtual display itself: the same display-sleep assertion with no virtual display at all drew the same, and halving the refresh rate changed nothing measurable.

### Sleep when the work is done

An agent that finishes at 1 a.m. keeps the Mac awake until morning, or until a cutoff. Decaffeinate can let it sleep as soon as the work is done, if the work says so. Each job opens with `open -g "decaffeinate://start?id=<id>"` and closes with `open -g "decaffeinate://done?id=<id>"`. When the last open job is done while the lid is closed and no external display is in use, the Mac sleeps. With the lid open nothing happens, so the same hook can run while you sit at the Mac.

Each caller opens and closes its own job: two agents with their own ids keep the Mac awake until both are done, and a done for an id that isn't open does nothing. These URLs can make the Mac sleep sooner, never keep it awake longer. While jobs are open the menu shows how many; quitting Decaffeinate forgets them. If Decaffeinate isn't running, `open` starts it.

For a build or a script, close the job whether the command succeeds or not:

```sh
open -g "decaffeinate://start?id=build"; make; open -g "decaffeinate://done?id=build"
```

For Claude Code, add these hooks to `~/.claude/settings.json` (every project) or to a project's `.claude/settings.json`. Each session is a job named after its `session_id`. A turn that leaves background tasks or a scheduled loop running doesn't close it. `StopFailure` covers a turn ended by an API error, `SessionEnd` a session you leave after interrupting a turn. They need `jq`, which macOS 15 and later include (`brew install jq` on older versions).

```json
{
  "hooks": {
    "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "open -g \"decaffeinate://start?id=$(jq -r .session_id)\"" }] }],
    "Stop": [{ "hooks": [{ "type": "command", "command": "id=$(jq -r 'select((.background_tasks // []) == [] and (.session_crons // []) == []) | .session_id'); [ -z \"$id\" ] || open -g \"decaffeinate://done?id=$id\"" }] }],
    "StopFailure": [{ "hooks": [{ "type": "command", "command": "open -g \"decaffeinate://done?id=$(jq -r .session_id)\"" }] }],
    "SessionEnd": [{ "hooks": [{ "type": "command", "command": "open -g \"decaffeinate://done?id=$(jq -r .session_id)\"" }] }]
  }
}
```

It makes no network requests unless you ask for an update check: **Check for updates…** checks once, **Check for updates daily** (off by default) checks once a day. Each is one anonymous request for this repository's latest GitHub release; nothing about your Mac is sent. A newer version appears at the top of the menu as **Install Decaffeinate x.y.z**: one click downloads it from the GitHub release, with the progress shown in that same item, replaces the app in place and reopens it, with no trip through System Settings. Decaffeinate never downloads or installs anything unless you click. If it can't replace itself (it runs from the dmg, or you can't write to its folder), it offers the release page instead.

| | Measured upstream¹ |
|---|---|
| Lid open | 16.7 W · ~6 h battery |
| Lid closed, app on | 4.8 W · 20+ h battery |
| App memory | ~25 MB |
| App CPU while waiting | ~0% |

¹ Pilot Light's figures: MacBook Pro with M5 Max (macOS 26.6), on battery. With Claude Code building and testing a website, lid closed: 2.3 W. Heavy local builds draw more, and battery hours are estimates.

## Install

Download `Decaffeinate-<version>.dmg` from the [latest release](https://github.com/dstmrk/decaffeinate/releases/latest) and drag the app to Applications.

### Opening Decaffeinate for the first time

macOS will block Decaffeinate the first time, saying *"Apple cannot check it for malicious software"*. This is expected: Decaffeinate is free and open source, and isn't signed with a paid Apple developer account (it is ad-hoc signed, not notarized). It's safe to open:

1. Double-click Decaffeinate. When macOS blocks it, click **Done** (not *Move to Bin*).
2. Open **System Settings › Privacy & Security** and scroll down to the **Security** section.
3. Click **Open Anyway** next to "Decaffeinate was blocked", then enter your password.
4. You only need to do this once.

If you prefer the Terminal: `xattr -dr com.apple.quarantine /Applications/Decaffeinate.app`.

## Build from source

```bash
git clone https://github.com/dstmrk/decaffeinate
cd decaffeinate
./build.sh
open ~/Applications/Decaffeinate.app
```

Needs the Xcode command line tools. Builds a universal app (Apple silicon and Intel) for macOS 13 and later, ad-hoc signed. The whole app is in [`Sources/`](Sources), one file per domain; `Sources/Selftest.swift` holds the self-test.

## First launch

1. On first launch, click **Continue…**. The admin prompt that follows adds a sudoers rule that allows only `pmset` sleep and Low Power changes. Decaffeinate can't work without it, so declining quits the app.
2. Close the lid.

While the app is on, the Mac also won't idle-sleep with the lid open (the display still turns off), and Apple menu › Sleep does nothing: use **Sleep now** in Decaffeinate's menu.

If the app crashes or is force-quit, a small background check (installed with the helper) turns lid-close sleep back on within a minute, puts the Mac to sleep if its lid is still closed, and puts back your Low Power Mode settings.
If macOS has that check switched off (System Settings › General › Login Items), Decaffeinate warns at launch and adds **Crash protection is off, fix…** to the menu.

If you previously installed Pilot Light, remove its helper first (**Remove helper…** in its menu, or `sudo rm /etc/sudoers.d/pilotlight`): the two apps use separate helpers and would fight over the same `pmset` setting.

## Uninstall

Choose **Settings › Uninstall…** from the menu. Decaffeinate turns lid-close sleep back on, removes the helper, the background check, the login item and its settings, moves itself to the Bin and quits. Dragging the app to the Bin instead leaves the helper behind; remove it by hand with `sudo pmset -a disablesleep 0 && sudo rm /etc/sudoers.d/decaffeinate`. Turn sleep back on first: once the rule is gone, neither the app nor the watchdog can.

## Development

- `Decaffeinate --selftest` (the binary inside the app bundle) checks the core logic; CI runs it on a macOS runner with the universal build on every pull request that touches the app.
- Releases: `git tag v1.0.0 && git push origin v1.0.0`, or publish a release with a new `v1.0.0` tag on GitHub. CI runs every check, then attaches `Decaffeinate-1.0.0.dmg` and a copy named `Decaffeinate.dmg` to the release, creating it if the tag came from git, plus `Decaffeinate.zip`, the app that the menu's **Install** downloads (`releases/download/<tag>/Decaffeinate.zip`): that name must not change either. The page's download button links to the copy (`releases/latest/download/Decaffeinate.dmg`), so its name must not change.
- `./measure.sh closed-batt 10` logs whole-Mac power from battery telemetry, to reproduce the numbers above.
- The app icon is `assets/AppIcon.svg`; `build.sh` renders it into the bundle's `.icns` on every build. The release `.dmg` window (icons, arrow, volume icon) is laid out by `assets/dmg-settings.py` with [dmgbuild](https://github.com/dmgbuild/dmgbuild) in CI.

## Credits and license

MIT. Original work © 2026 sudolabs ([Pilot Light](https://github.com/CyrisXD/pilot-light)); see [LICENSE](LICENSE), which the app bundle also carries in `Contents/Resources/`. The cup icon is [Lucide](https://lucide.dev)'s "coffee" (ISC). If the app is useful to you, you can support it on [Ko-fi](https://ko-fi.com/dstmrk).
