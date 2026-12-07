<p align="center">
  <img src="docs/images/icon.png" alt="" width="128" height="128">
</p>

<h1 align="center">maloche</h1>

<p align="center">Native macOS menu bar time tracker. No timers to start, no lists to manage. Just log what you are working on.</p>

<p align="center">
  <a href="https://github.com/antonztsv/maloche/releases/latest"><strong>Download the latest release</strong></a><br>
  macOS 26 or later, free and open source
</p>

<p align="center">
  <img src="docs/images/hero.png" alt="The check-in panel next to the day view, in dark mode" width="900">
</p>

## How it works

- At an interval you choose, maloche asks "What are you working on?" in a small panel below its menu bar icon.
- One answer books the time since the last one: type a few letters, press Return.
- The dashboard shows your day, week and month by customer, project and activity.

## Private by design

Everything stays on your Mac: no server, no account, no telemetry, and the update check only runs once you turn it on. AI clients can read your time only after you allow it in Settings.

## Install

1. Download `maloche-<version>.dmg` from the [latest release](https://github.com/antonztsv/maloche/releases/latest) and open it.
2. Drag maloche onto the Applications folder.
3. Open maloche from Applications. macOS blocks this first launch because the app is not notarized.
4. Open System Settings > Privacy & Security, click "Open Anyway" next to the message about maloche and confirm.

<details>
<summary>Why it is not notarized</summary>

Notarization needs an Apple Developer ID, and maloche is signed with a self-signed certificate instead. That is why macOS asks you to confirm the first launch. On macOS 15 and later the "Open Anyway" button only appears after you have tried to open the app once.

Without a Developer ID there is no Team ID. With the hardened runtime on, macOS would then refuse to load the bundled Sparkle framework (used for the update check), because library validation requires the app and its libraries to share a Team ID. So the app has the `com.apple.security.cs.disable-library-validation` entitlement. Only library validation is turned off, the other hardened runtime protections stay on.

</details>

## Read your time in Claude

maloche can answer AI clients that speak MCP, such as Claude Desktop and Claude Code, so you can ask for a timesheet or the hours per customer last month. Clients can only read your time, never change it.

1. In maloche, open Settings > Integrations and turn on "Allow AI clients to read your time".
2. Add maloche to your client:
   - Claude Desktop: click "Copy Configuration" in the same tab. In Claude, open Settings > Developer > Edit Config and paste the entry into `claude_desktop_config.json`; if the file already has `mcpServers`, add the `maloche` entry to it. Quit Claude with Cmd+Q and open it again.
   - Claude Code: run the command below in Terminal.
3. Ask, for example, "How many hours did I work per customer last month?"

```bash
claude mcp add --scope user --transport stdio maloche -- /Applications/maloche.app/Contents/MacOS/Maloche mcp
```

The client starts `maloche mcp`, which hands each question to the running app over a private socket on your Mac and starts maloche in the background when it is not running. maloche itself sends nothing anywhere, but a connected client may send what it reads to its AI provider. With the switch off, maloche answers with a note instead of your data.

The tools are `list_activities`, `list_entries` with `from` and `to`, and `summarize` with `from`, `to` and `group_by` (day, activity, project or customer). Dates are local days like `2026-11-30`, at most 366 days per call, and totals follow the rounding in Settings.

## Development

Building from source, releases and where maloche keeps its data: [docs/development.md](docs/development.md).

## License

MIT, see [LICENSE](LICENSE). The bundled GRDB.swift and Sparkle are MIT licensed as well (Sparkle also contains code under BSD, MIT and zlib style licenses), see [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
