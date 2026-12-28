# Margin

![CI](https://github.com/marcusjhang/margin/actions/workflows/ci.yml/badge.svg)

A native macOS menu bar app that shows how much runway you have left across
**Claude** and **Codex** — at a glance, from data already on your machine.

<p align="center">
  <img src="Docs/margin-popover-light.png" width="330" alt="Margin popover in light mode">
  <img src="Docs/margin-popover-dark.png" width="330" alt="Margin popover in dark mode">
</p>

Margin is **local-first**: it reuses the sign-in your Claude Code and Codex
CLIs already created to ask each provider's own usage endpoint, and falls back
to the usage files those tools write to disk. Tokens go only to the provider
that issued them, Margin never refreshes or writes a credential, and no usage
data leaves your Mac. Every number is labelled with where it came from.

## Why another usage meter?

Most menu bar meters show the same bars with the same naive extrapolation.
Margin's direction is a **capacity copilot**: a single glance that tells you
your *most constrained* resource, then which provider to use right now, and
warns you before a window runs out. This is milestone M4 — forecasts, routing
advice, and low-runway notifications.

- [x] **M0** — scaffold, XcodeGen, CI
- [x] **M1** — local providers (Claude cache, Codex rollout logs)
- [x] **M2** — menu bar glyph, popover, provenance labels
- [x] **M3** — forecast engine + routing advisor + history
- [x] **M4** — low-runway notifications

### Later

- WidgetKit widgets. Widgets need a signed build (and an App Group) to install
  and refresh reliably, so they wait for a signed release.

## Notifications

Margin can post one local notification when a provider's binding window crosses
80% or 95%, and when its forecast says it will cap before the reset. Each alert
fires at most once per window per reset period. Right-click the menu bar icon and toggle
**Notify when running low** (on by default); authorization is requested the
first time an alert needs to be posted.

## Install

Requires macOS 14 or later, Apple silicon or Intel.

1. Download `Margin-1.0.0.dmg` from [Releases](https://github.com/marcusjhang/margin/releases).
2. Open it and drag **Margin** to Applications.
3. Open Margin. It appears in the menu bar, not in the Dock.

### Opening it the first time

Margin is free and **not signed or notarized by Apple**, so macOS cannot check who made it and blocks the first launch.
To allow it:

1. Open Margin once and dismiss the warning.
2. Go to **System Settings → Privacy & Security**, scroll to **Security**, and click **Open Anyway**. (On macOS 14 you
   can right-click the app and choose **Open** instead.)

Or run `xattr -dr com.apple.quarantine /Applications/Margin.app`.

To check the download first, run `shasum -a 256 ~/Downloads/Margin-1.0.0.dmg` and compare the result with the checksum
in the release notes. If you would rather not run an unsigned app, build it from source.

### Update

Margin does not check for updates. To update, quit Margin (right-click its menu bar icon → **Quit Margin**), then install
the new version over the old one. Your settings and history stay. macOS asks you to allow the new copy once.

### Remove

Quit Margin and move it from Applications to the Trash. To delete its data as well:

```sh
rm -r ~/Library/Application\ Support/Margin   # usage history
defaults delete ai.margin.app                 # settings
```

### Build from source

Requires macOS 14+, Xcode 16+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
brew install xcodegen
make run     # generate, build, and launch
make test    # unit + local integration tests
VERSION=1.0.0 ./Scripts/package.sh   # the release DMG, in dist/
```

## Privacy

- No account, no analytics, no telemetry, no crash reports.
- Margin contacts only the two provider endpoints listed below, each with the token its own CLI saved. It never changes
  or stores a token.
- It keeps a history of usage percentages in `~/Library/Application Support/Margin`, on your Mac only, for the forecasts.

## Where the data comes from

**Live (default).** Margin asks each provider's own usage endpoint, using the
token that is already on your Mac — it never refreshes or writes a credential:

| Provider | Endpoint | Auth |
|---|---|---|
| Claude | `api.anthropic.com/api/oauth/usage` | access token in the login Keychain (`Claude Code-credentials`) |
| Codex | `chatgpt.com/backend-api/wham/usage` | access token in `~/.codex/auth.json` |

Requests are read-only and go out at most once every two minutes, or every 20 seconds when you press **Refresh**. Both
endpoints are undocumented and can change. The Claude request identifies itself as Claude Code (`claude-code` user agent),
the Codex one as Margin.

A green dot in the panel means the numbers are live. When a window has reset and nothing newer is known, Margin shows
"Reset, waiting for new usage" instead of the old number.

> **No connect step.** Margin never asks you to log in. It reuses the credential
> the official CLI already created, so you need to have signed in to **Claude
> Code** (`claude`) and/or **Codex** (`codex login`) on this Mac at least once.
> If a token is missing or expired, Margin falls back to the local files below;
> if there is no local data either, it shows a "sign in once" empty state.

**Local fallback.** If a token is missing/expired or the network is unavailable,
Margin reads what Claude Code and Codex already write to disk:

| Provider | Source | Provenance |
|---|---|---|
| Claude | `~/.claude.json` → `cachedUsageUtilization` | `cached` |
| Codex | `~/.codex/sessions/**/rollout-*.jsonl` → `rate_limits` | `local` |

Either way nothing is sent anywhere except the two first-party endpoints above,
and no usage data leaves your machine.

## Menu bar icon

Two level bars, Claude on top and Codex below, that fill as each provider's most used window fills up. Point at the icon
or click it for the details; right-click for the menu.

## Architecture

```
MarginCore   logic: models, parsers, providers, store   (static library, testable)
MarginUI     SwiftUI views + design system              (static library)
MarginApp    AppKit menu bar shell + popover            (app)
MarginPreview  dev-only snapshot renderer               (tool)
```

Data flow: `UsageProvider` → `ProviderSnapshot` → `UsageStore` → SwiftUI + the
AppKit menu bar glyph.

### Verify live access

The suite is hermetic by default. To hit the real Claude and Codex endpoints
with the tokens on this Mac and print the parsed windows:

```sh
TEST_RUNNER_MARGIN_LIVE=1 xcodebuild -project Margin.xcodeproj -scheme Margin \
  -derivedDataPath .build test \
  -only-testing:MarginCoreTests/LiveEndpointEvalTests
```

## Development

```sh
make generate   # regenerate Margin.xcodeproj from project.yml
make build
make test
make run
VERSION=1.0.0 ./Scripts/package.sh   # build a DMG into dist/
```

Render the UI without launching the app:

```sh
xcodebuild -scheme MarginPreview -configuration Debug -derivedDataPath .build build
.build/Build/Products/Debug/MarginPreview /tmp
```

### Releasing

Build the DMG from the commit you will tag (`VERSION=1.0.0 ./Scripts/package.sh`), test that exact file, then attach it to
a GitHub Release for the tag with its SHA-256 in the notes.

`.github/workflows/release.yml` can build and publish instead. It only runs when started by hand on a tag. Add these
repository secrets to sign and notarize (all optional):

`MACOS_CERTIFICATE_P12`, `MACOS_CERTIFICATE_PASSWORD`, `KEYCHAIN_PASSWORD`,
`DEVELOPER_ID_APPLICATION`, `DEVELOPMENT_TEAM`, `APPLE_ID`, `APPLE_TEAM_ID`,
`APPLE_APP_PASSWORD`.

## License

MIT. Margin is an independent project and is not affiliated with Anthropic or
OpenAI. "Claude" and "ChatGPT"/"Codex" are trademarks of their respective owners.
