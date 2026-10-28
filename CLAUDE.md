# Refshot

A Claude-themed macOS menu-bar screenshot tool. A hotkey, then a drag, pastes the shot into
the Claude desktop app's message box and/or saves it to a library folder (default
`~/References`), where Claude Haiku 5.5 classifies it by type, style, mood and colours. It
also records short video clips. The `refshot` MCP server lets any Claude Code session
search the library. User guide: README.md. Unofficial; not affiliated with Anthropic.

Stack: SwiftPM, Swift 6.3, macOS 15+, SwiftUI + AppKit, ScreenCaptureKit. The MCP server
is one stdlib-only file, `mcp/refshot_mcp.py`, on the system Python 3.9 (no venv).

## Run

It's a native app, so there's no `.claude/launch.json`.
- Build and open: `./scripts/build-app.sh --open` → `dist/Refshot.app`. If the keychain has
  a self-signed code-signing certificate called "Refshot Dev", the script signs with it and
  Screen Recording, Accessibility and Keychain approval survive rebuilds. Otherwise it signs
  ad hoc and macOS may forget those permissions after each build.
- Check the design without taking a real capture: `swift run Refshot --render-previews previews`
  draws every surface to PNG in light and dark. Yellow boxes there are AppKit controls that
  ImageRenderer can't draw, not bugs.

## Test

- `swift test`
- `python3 -m unittest discover -s mcp` (the search server, on fixture records)

## Install

Nothing deploys; the app runs on the user's Mac. To install Refshot for someone, follow
INSTALL.md step by step. Register the MCP server at user scope from
the repo folder: `claude mcp add --scope user refshot -- /usr/bin/python3 "$PWD/mcp/refshot_mcp.py"`.
New sessions pick it up, running ones don't.

## Rules

- The Anthropic API key is in the Keychain (service `hu.matebalazs.refshot`). The user enters
  it in Settings; never read or print it. Use it only to classify shots. Private mode sends
  nothing.
- Permission resets (`tccutil reset ScreenCapture|Accessibility hu.matebalazs.refshot`)
  are privacy settings: give the user the command to run. Symptom of broken permissions:
  captures seem to work but `index.jsonl` gets no new lines.
- Library format: image + sidecar JSON + `index.jsonl` + Finder tags. The sidecar beats
  the index, and a later index line wins over an earlier one. Keep the app and the MCP
  server agreeing on this.
- Look: Claude-themed (ivory `#FAF9F5` / dark `#262624`, clay `#C96442`/`#D97757`, New York
  serif headings). The mark is our own camera aperture (`Aperture.swift`). Never use
  Anthropic's logo, a spark lookalike or other Anthropic brand assets.
- Personal, per-machine notes go in `CLAUDE.local.md`, which is gitignored.
