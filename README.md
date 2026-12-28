<p align="center">
  <img src=".github/app-icon.png" width="256" alt="Roger">
</p>

# Roger

[![CI](https://github.com/jordiboehme/roger/actions/workflows/ci.yml/badge.svg)](https://github.com/jordiboehme/roger/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/github/license/jordiboehme/roger)](LICENSE)
[![Latest release](https://img.shields.io/github/v/release/jordiboehme/roger)](https://github.com/jordiboehme/roger/releases/latest)
[![Works best with Crystalline](.github/badges/works-best-with-crystalline.svg)](https://github.com/jordiboehme/crystalline)

Speak. It types. Anywhere on your Mac.

Roger lives in your menu bar and turns your voice into text - in any app. Hold a hotkey, say what you need and it appears at your cursor. No cloud. No latency. Just your voice and Apple Silicon.

**Your voice stays on your machine.** Speech recognition runs entirely on-device using the Neural Engine. Cloud AI is available for text cleanup but always opt-in.

## Features

- **Fast results** - release the key and a full minute of dictation transcribes in about a second, entirely on Apple Silicon's Neural Engine
- **Works everywhere** - Notes, Warp, VS Code, Slack, browsers - if it has a cursor, Roger can type into it
- **Drop files to transcribe** - drag an audio or video file onto the menu bar icon (or pick Open With > Roger, or Services > Transcribe with Roger in Finder) and Roger writes a Markdown transcript into the library, or next to the source file if you prefer. Works on `.m4a`, `.mp3`, `.wav`, `.mp4`, `.mov` and anything else AVFoundation can open. Always runs locally
- **Feeds your agents** - a small MCP server inside Roger tells Claude Code, Codex, Gemini CLI, Cursor, Copilot CLI, Kiro and Claude Desktop what is new in your library: log entries, meetings and transcripts. Your agent picks them up, files them into its knowledge base and confirms. Nothing is read twice, nothing is missed and Roger does not even have to run
- **Record meetings** - capture your mic and the system audio (what the other side says) on two separate tracks. Roger encodes both, transcribes each track and diarizes the remote one, then writes a diarized markdown transcript with `Me` and `Other 1, 2…` labels and absolute timestamps - ready for your knowledge base. Saved to your library, optional global hotkey, optional mic-side diarization for shared-mic setups
- **Slide checkpoints** - drop a screenshot of a shared slide onto the recording overlay and Roger saves it next to a timestamped transcript segment of the audio since the last drop, while the recording keeps running. The session folder becomes a chronological record of what was said and shown, ready for an AI agent
- **Mute yourself everywhere** - while a meeting is recording, tap your dictation hotkey to toggle a system-level mic mute. One press silences you in Teams, Zoom, Meet and Roger's own track at once - no per-app setup, no plugin
- **Completely private** - Powered by [Cohere Transcribe 2 Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano) via [FluidAudio](https://github.com/FluidInference/FluidAudio) on Apple Silicon. Your audio never leaves your Mac
- **Speaks your language** - 14 languages with automatic detection: Arabic, Chinese, Dutch, English, French, German, Greek, Italian, Japanese, Korean, Polish, Portuguese, Spanish and Vietnamese. Set your main language to help with very short dictations
- **Cheat-sheet menu bar** - one glance at the popup tells you which Caps Lock combo maps to which preset
- **Quick copy** - click the last-dictation preview in the menu bar to drop it on the clipboard, handy when the insertion target wasn't quite right
- **Modifier-bound presets** - bind your favorite presets to `⇪ + ⇧/⌥/⌃/⌘` for instant access
- **Switch presets mid-sentence** - hold Caps Lock and tap ← / → to swap how Roger will process what you're still dictating. The overlay updates live
- **Eight built-in presets** - Plain, Polished, Professional and Code for serious work. Caveman, Yoda and Emoji for the rest. Log saves what you say as a log entry instead of typing it, optionally with the sound of your Mac. Or build your own with a custom prompt and dictionary
- **Bring your own AI** - Apple Intelligence, Ollama, Claude or OpenAI for post-processing. Local-first, cloud if you want it
- **Auto-submit prompts** - configure a preset to append a newline or press Return so a dictated prompt fires straight into the chatbox
- **Pick your mics** - a priority list in the Microphone pane. Roger uses the first mic that is connected, with the system default as the last fallback
- **Commands** - run your coding agent or any shell command after a log, a meeting or a file transcript is saved. In the background or in a terminal, optionally with a question first
- **Caps Lock push-to-talk** - hold to listen, release to transcribe. Toggle mode and configurable minimum duration if you prefer
- **Session safety** - a configurable recording cap (default five minutes) auto-stops long sessions, with a live countdown that intensifies in the final 10 seconds
- **Stays out of the way** - menu bar only, no Dock icon except while the library or Settings is open. A capsule overlay tracks the whole pipeline: Listening while you speak, Thinking while Roger processes

## Installation

### Homebrew (recommended)

New to [Homebrew](https://brew.sh/)? It's the standard macOS package manager - install it first, then:

```bash
brew tap jordiboehme/tap
brew install --cask roger
```

### Download

Grab the latest DMG from [GitHub Releases](https://github.com/jordiboehme/roger/releases), open it and drag Roger to Applications.

### Build from Source

```bash
git clone https://github.com/jordiboehme/roger.git
cd roger
xcodebuild -project Roger/Roger.xcodeproj -scheme Roger -configuration Release build CONFIGURATION_BUILD_DIR=build
```

Then move `build/Roger.app` to `/Applications` and launch it.

## Requirements

- **Apple Silicon** - transcription runs on the Neural Engine, which Intel Macs don't have
- **macOS 15 Sequoia** or later
- **Microphone permission** (prompted on first launch)
- **Accessibility permission** (for text insertion and global hotkey)
- **System Audio Recording permission** (prompted on first use, only needed if you record meetings or turn on system audio for a log)
- **Screen Recording permission** (only needed for the experimental images of shared screens)

## How It Works

Roger captures audio from the first connected mic on your priority list (the system default is always the last fallback), transcribes it on-device using [Cohere Transcribe 2 Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano) via [FluidAudio](https://github.com/FluidInference/FluidAudio) (CoreML on the Neural Engine), optionally cleans up the text with an AI provider and inserts the result at your cursor. Transcription kicks off the instant you release the key and is fast enough that even a long dictation is ready in a moment. Insertion uses the Accessibility API first. Where an app does not support it (terminals, Electron apps), Roger types the text. Only text with line breaks and remote desktops go through the clipboard, and your clipboard comes back once the app has read it. When Roger sees that the text did not arrive, it tells you and leaves it on the clipboard.

### Transcribing files

Drop any audio or video file on Roger's menu bar icon, or right-click it in Finder and pick Open With > Roger or Services > Transcribe with Roger, and it writes the transcript to a Markdown file (`talk.mp4.md`) in the library's `Transcripts` folder. You can also have it written next to the source file. Video files have their audio track extracted on the fly. File transcription always uses an AI-free preset so it stays fully on-device; destination and preset live under Settings > Files. A floating overlay shows progress with a Cancel button for long files.

### Recording meetings

Roger records your mic and everything you hear from the system on two separate tracks, encodes both as M4A on stop, then transcribes each track and diarizes the remote one to label participants. The result lands in a per-meeting folder under `~/Documents/Roger/Meetings/`, sorted by year and month, with `mic.m4a`, `system.m4a` and `transcript.md`. The markdown stamps every speaker turn with both an elapsed offset and the absolute local time, so a knowledge base can ingest it directly - and screenshots or notes you capture mid-call line up with what was said. Audio is chunked to disk every 30 minutes, so a crash mid-call doesn't lose work - Roger offers to finalise it on next launch. Start from the menu bar item or assign a global hotkey under Settings > General. While a recording is live, your dictation hotkey toggles a system-level mic mute - one press silences you in the meeting app and on the recording alike, with no per-app setup. Turn on mic-side speaker detection there too if more than one person speaks into the same mic.

While a recording is live you can also drop screenshots of shared slides onto the floating overlay - straight from the macOS screenshot thumbnail, from Finder or from a browser. Each drop lands in the session folder named by its capture time and triggers a transcript segment covering the audio since the previous drop, written as a matching timestamped markdown file while the recording continues. Speaker labels stay stable across segments because every checkpoint transcribes the meeting from the start. On stop, Roger rewrites all segments from the final full-quality pass and weaves the screenshots into `transcript.md` as inline images, so the folder reads as a chronological dataset of what was said and shown - hand it to an AI agent and it can follow the meeting slide by slide.

**Experimental: Microsoft Teams.** Under Settings > Experimental, Roger can read the Teams window while it records. It uses the names Teams shows instead of `Other 1, 2…` and adds an image to the transcript when somebody shares a screen or shows new content. No bot joins the meeting. Both are off by default and may not work with your version of Teams. Roger writes `teams-debug.log` next to the transcript, with names and texts replaced, so you can attach it to an issue.

If you finalise a meeting again, Roger keeps your edited segments and the old transcript as `.previous.md` files and lists any leftover audio in the transcript.

### Library

Log entries, meetings and file transcripts all live in one folder, `~/Documents/Roger/` by default, sorted into `Logs`, `Meetings` and `Transcripts` by year and month. Open the library window from the menu bar, or set your own shortcut under Settings > General. Search everything Roger wrote, filter by kind and date and sort by date, title or duration. Read an entry in place, fix a typo, give it a better title, drag it into a terminal or an agent, copy its path or move it to the Trash. File names never change, so paths you hand to an agent stay valid. While the library or Settings is open, Roger shows up in the Dock and in Cmd-Tab. Change the library folder under Settings > Library & Meetings.

### Log entries

The Log preset does not type anything. What you say is saved as a Markdown file in the library's `Logs` folder instead, sorted by year and month. Turn on Keep audio for the preset to save the recording as an `.m4a` file next to the entry. Use it for quick notes, a work journal or ideas you want to keep for later.

Turn on Record system audio for the preset and Roger records your mic and the sound of your Mac. The entry labels who said what (`Me`, `Other 1`) and the kept audio is one file with both. If macOS does not allow system audio, the log is saved with your mic only.

### Commands

A command runs after a log, a meeting or a file transcript is saved. Add one under Settings > Commands, then pick it in a log preset, under Library & Meetings or under Files. A background command runs quietly, one run at a time. A terminal command opens in Terminal, iTerm2, Ghostty or Warp. The placeholders `{prompt}`, `{file}`, `{key}`, `{title}` and `{kind}` fill in the prompt and the entry, and Roger quotes them for the shell. With Ask before running, a small panel asks first and does not take the focus from your app. Suggest Commands offers ready-made commands for the coding agents Roger finds on your Mac. A failed run shows one line in the menu bar popover. Quit Roger and a running command stops too.

### Agents (MCP)

Roger ships a small MCP server, `roger-mcp`, inside the app. An agent starts it and reads your library through six tools: `status`, `get_changes`, `ack`, `get_item`, `list_items` and `search`. Roger keeps a list of every change in `.roger/changes.jsonl` inside the library folder. Each agent has a bookmark there, so it gets exactly what is new since its last visit and confirms with `ack`. The server only reads your files. The only thing it writes is that bookmark. Roger does not have to run for this.

The easy way: open Settings > Agents. Roger finds Claude Code, Codex, Gemini CLI, Cursor, Copilot CLI and Kiro on your Mac. Install puts the ingest skill in place and adds the server through the agent's own command line tool. Roger never edits another app's config file. Where that is not possible, the row shows the command or JSON to copy. For Claude Desktop, "Add to Claude Desktop" builds an extension and hands it over, and "Save skill for Claude Desktop" writes a zip you upload in Claude under Settings > Capabilities > Skills.

By hand, with Homebrew (the cask links `roger-mcp` into your `PATH`):

```bash
claude mcp add --scope user roger -- /opt/homebrew/bin/roger-mcp
codex mcp add roger -- /opt/homebrew/bin/roger-mcp
gemini mcp add --scope user roger /opt/homebrew/bin/roger-mcp
copilot mcp add roger -- /opt/homebrew/bin/roger-mcp
kiro-cli mcp add --name roger --command /opt/homebrew/bin/roger-mcp --scope global
```

Without Homebrew, use `/Applications/Roger.app/Contents/MacOS/roger-mcp`. For Cursor and other clients, add this to their MCP config (for example `~/.cursor/mcp.json`):

```json
{ "mcpServers": { "roger": { "command": "/opt/homebrew/bin/roger-mcp", "args": [] } } }
```

The first time an agent reads the library, macOS may ask whether Terminal (or the app that runs the agent) may access your Documents folder. Allow it. You can change it later in System Settings > Privacy & Security > Files and Folders.

The skill `skills/ingest-roger/SKILL.md` teaches an agent how to get the data from Roger: what is new, what changed and how to confirm it. Call it with `/ingest-roger [consumer]`. The consumer names who reads the changes and defaults to `crystalline`. What the agent does with the entries is up to you and your prompt, for example filing them into [Crystalline](https://github.com/jordiboehme/crystalline). To run it on a schedule, use `scripts/ingest-roger.sh <prompt> [max-runs]`. It runs Claude Code with the prompt and only the Roger tools allowed. Add more servers with `EXTRA_MCP_SERVERS`, for example `EXTRA_MCP_SERVERS=crystalline`. It stops with exit code 1 when something fails, so the next run tries the same range again. Run the script once by hand in Terminal first, so macOS can ask for access to your Documents folder. A LaunchAgent cannot show that prompt. The native Claude Code installer puts `claude` in `~/.local/bin`, so the example adds it to `PATH`. If `claude` is somewhere else, set `CLAUDE_BIN` to its full path. Example LaunchAgent, saved as `~/Library/LaunchAgents/com.example.ingest-roger.plist` and loaded with `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.example.ingest-roger.plist`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.example.ingest-roger</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>/Users/you/git/roger/scripts/ingest-roger.sh</string>
    <string>Use the ingest-roger skill to read what is new in Roger and fold it into the work domain in Crystalline.</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>EXTRA_MCP_SERVERS</key>
    <string>crystalline</string>
    <key>PATH</key>
    <string>/Users/you/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string>
  </dict>
  <key>StartCalendarInterval</key>
  <dict>
    <key>Hour</key>
    <integer>18</integer>
    <key>Minute</key>
    <integer>30</integer>
  </dict>
  <key>StandardOutPath</key>
  <string>/tmp/ingest-roger.log</string>
  <key>StandardErrorPath</key>
  <string>/tmp/ingest-roger.log</string>
</dict>
</plist>
```

### Transcript format

Every transcript Roger writes is a Markdown file in the [Open Knowledge Format](https://okf.md) (OKF v0.2) that [Crystalline](https://github.com/jordiboehme/crystalline) can index without changes. The YAML frontmatter says what the file is, which speech model wrote it and when the recording took place:

```yaml
---
type: source
title: "Meeting 2026-10-08 14:03"
description: "Meeting transcript, 31 minutes, 2 speakers, recorded and transcribed on this Mac by Roger."
tags: [meeting, transcript]
generated: { by: roger/0.28.1, model: "FluidInference/cohere-transcribe-2.0-nano-coreml", at: 2026-10-08T14:35:12+02:00 }
recorded_at: 2026-10-08
source_date: 2026-10-08
temporal_confidence: explicit
sources:
  - { id: mic, resource: "mic.m4a" }
  - { id: system, resource: "system.m4a" }
status: stable
started_at: 2026-10-08T14:03:00+02:00
ended_at: 2026-10-08T14:33:32+02:00
duration_seconds: 1832
speaker_count: 2
language: "en"
diarization_model: "FluidInference/speaker-diarization-coreml"
---
```

For a dropped file, `resource` points at the source file and the recording time comes from the file's own metadata. If the file has none, Roger uses its creation date and marks it with `temporal_confidence: inferred`. Slide segment files carry `status: draft` while the meeting is still running and `stable` after the final pass.

### Presets

| Preset | What it does |
|--------|-------------|
| **Plain** | Strips filler words and repeated words. No AI needed. |
| **Polished** | Adds punctuation, capitalization and paragraph breaks. |
| **Professional** | Full cleanup with an AI rewrite for send-ready prose. |
| **Code** | Preserves technical terms, function names and code references. |
| **Caveman** | Drops articles and pleasantries. Short, blunt, fragments OK. |
| **Yoda** | Rewrites in Yoda's speech pattern. Fun, you will have. |
| **Emoji** | Sprinkles emojis through the text the way a friend would text. |
| **Custom** | Your own pipeline - pick which steps run, write your own prompts, add a dictionary. |

Each preset also controls what lands at the cursor: append nothing, a space or a newline, and optionally press Return after insertion - useful for firing dictated prompts directly into a chatbox.

### AI Providers

| Provider | Type | Notes |
|----------|------|-------|
| **Apple Intelligence** | Local | On-device, macOS 26+, zero setup |
| **Ollama** | Local | Your Mac, your NAS, your homelab |
| **Claude** | Cloud | Anthropic API |
| **OpenAI** | Cloud | OpenAI API |

## Support

Roger is free and open source. If it earned its place on your Mac, you can support the work here:

[![ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/V7V31T6CL9)

## Privacy

Roger is built around a simple principle: your voice is yours.

- **Speech recognition** is 100% on-device. Audio never leaves your Mac.
- **Local AI** (Apple Intelligence, Ollama) keeps your text on your machine too.
- **Cloud providers** are opt-in and clearly marked. Your text is sent to their servers only if you choose to.

## License

MIT License - See [LICENSE](LICENSE) for details.
