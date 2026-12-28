Margin shows how much Claude and Codex usage you have left, from your Mac's menu bar.

- Live usage for Claude and Codex, using the sign-in their CLIs already created
- Forecasts that say whether you will run out before the reset
- A suggestion for which provider to use now
- Notifications when a window runs low, which you can turn off
- Local-first: no Margin account and no telemetry

**Requires** macOS 14 or later, Apple silicon or Intel.

**Not signed by Apple.** Margin is free and not notarized, so macOS blocks the first launch. Open it once and dismiss
the warning, then go to System Settings → Privacy & Security and click **Open Anyway**. Or run
`xattr -dr com.apple.quarantine /Applications/Margin.app`.

**Privacy:** Margin contacts only Anthropic's and OpenAI's own usage endpoints, with the token each CLI saved. Usage
history stays on your Mac.

**Update or remove:** see the [README](https://github.com/marcusjhang/margin#update).
