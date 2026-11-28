# Refshot

A Claude-themed menu-bar screenshot tool for macOS. Press **⌃⌥S** and drag over part of the screen. The shot is then pasted into Claude, filed in `~/References`, or both.

| Mode | What happens |
|---|---|
| Claude (1) | Pastes into the Claude message box. Nothing is saved. |
| Library (2) | Saves the shot, and Claude Haiku 5.5 classifies it by type, style and mood. |
| Both (3) | Pastes, saves and classifies. This is the default. |
| Private (4) | Saves on this Mac only. Nothing is sent anywhere. |

Refshot pastes but never sends. You add your message and send it yourself.

> Refshot is an unofficial, independent project. It isn't made, endorsed or supported by Anthropic. Claude and Anthropic are trademarks of Anthropic, PBC.

## Requirements

- macOS 15 or later.
- Swift 6.3 or later (Xcode or the Command Line Tools) to build it.
- The Claude desktop app, if you want shots pasted into Claude. Refshot can also paste into the app you were in.
- An Anthropic API key, for classifying Library and Both shots. The Claude and Private modes work without one.

Refshot runs on macOS only.

## Install with an AI agent

Open this folder in Claude Code (or another coding agent) and ask:

> Install Refshot by following INSTALL.md.

The agent checks your Mac, builds the app, installs it in Applications and walks you through the permissions. You paste your API key into Refshot's Settings yourself; the agent never sees it. [INSTALL.md](INSTALL.md) is also a readable step-by-step if you'd rather do it by hand.

## Build and run

```bash
./scripts/build-app.sh --open
```

The app is built to `dist/Refshot.app`. Open Settings from the gear in the menu panel to:
- add an Anthropic API key (stored in your Keychain);
- choose where shots are pasted;
- grant permissions.

**Permissions:**
- **Screen Recording** lets Refshot take the screenshot.
- **Accessibility** lets it press ⌘V in Claude for you, and lets smart selection see how a page is laid out. Without it, the shot is copied and you paste it yourself.

The app has an ad-hoc signature, so macOS may forget these permissions after each rebuild. If that happens, switch Refshot off and on again in System Settings. To stop this, create a self-signed code-signing certificate called "Refshot Dev" in Keychain Access (Certificate Assistant → Create a Certificate). The build script uses it whenever it finds one.

## Smart selection

When you press the shortcut, Refshot outlines what's under the pointer: the photo or video of a post on X, a tile in a component library, a card or an image.
- **Click**, or press Return, to take the outlined area.
- **Tab** makes the outline bigger: a post's photo or video, then the whole post, then the column, then the window. After the window it starts again from the smallest. **Shift-Tab** goes back. Scrolling up and down does the same.
- With nothing outlined, Tab switches the mode (Claude, Library, Both, Private), as do the keys 1–4.
- **Move the pointer** to outline something else.
- **Drag** to pick your own area, as before.
- **Esc**, or the shortcut again, cancels.

It works the same for video clips. Refshot reads the layout apps describe to macOS for screen readers, and it looks for card-coloured patches on screen when a page doesn't describe them. Nothing is sent anywhere. Chrome, Arc and apps like Claude or Slack only describe their pages once asked, so the first capture in one may outline less for a moment. Switch it off under Settings → Outline what's under the pointer.

## Video clips

1. Press your shortcut (F5).
2. Press **V**, or click **Video** in the pill at the top, then click the outlined area or drag over the area you want.
3. Recording starts right away. A dashed clay frame shows what's being recorded, and a small bar shows the timer, **Stop** and **✕** (cancel).
4. Press the shortcut again or click Stop to finish. Clips end by themselves after 30 seconds. No sound is recorded.

What happens next:
- The clip is saved as an `.mp4`, with a `.png` contact sheet next to it: six frames in a grid, with timestamps.
- Haiku classifies it from those six frames and describes the motion. It costs about $0.0008 a clip.
- Send to Claude and Copy hand over the `.mp4` itself, as if you'd copied it in Finder. If the
  video can't be found, the contact sheet goes instead.
- In the library, clips play silently when you hover over them, the detail panel loops the video, and the sidebar has a **Videos** filter.
- Claude sessions find clips like any other reference, and the search results include the `.mp4` path.

## What do you like about it?

After a Library, Both or Private capture, a small bubble appears next to the area you captured. Type what caught your eye, such as "the donut chart" or "the soft colors". You can also click focus chips: Overall vibe, Colors, Layout, Typography, One element.

- **↩** saves the note.
- **Esc** skips it.
- If you don't start typing, the bubble moves on by itself after 8 seconds.

Click **Discard** in the bubble to throw the shot away. Nothing is saved, pasted or sent.

Claude then builds the title, style, mood and tags around that part. The note is saved with the shot, shown in the library as **You liked**, can be edited there, and is searchable by Claude sessions. You can switch the bubble off in Settings.

## Shortcut

The default is ⌃⌥S. To change it, go to **Settings → Capture → Change** and press the new key.

- A key that doesn't type anything, such as F13, works on its own.
- Letters and numbers need ⌘, ⌃ or ⌥.

**F5 on a recent Mac:** the F5 key on the built-in keyboard is the mic (Dictation) key, and macOS keeps it for Dictation even when Dictation is off. When F5 is your shortcut, Refshot remaps the mic key to a plain F5 (with `hidutil`), so pressing it takes a shot. Quitting Refshot gives the key back to Dictation. To record F5, press the mic key in **Change**.

## Library window

You can open the library window in three ways:
- **Open library** in the menu panel;
- clicking a recent shot in the menu panel;
- clicking the card that appears after a capture.

**Left side:** search plus filters by type, color family, style word and source app. Filters combine.

**Middle:** every reference in a masonry layout that keeps each screenshot's shape.

**Full size:** double-click a card, or press **Space** with one selected, to see it filling the window. **← →** step through what's currently shown, and **Esc** or **Space** closes. Clips get a player you can scrub frame by frame.

**Right side:** click a card to see the image larger, Claude's note on what's worth borrowing, its style and mood, and the measured colors. Click a color to copy its hex. From there you can send the shot to Claude, open it, copy it or show it in Finder.

While the window is open, Refshot shows up in the Dock and in ⌘-Tab.

**Deleting a shot:** use the trash button in the detail panel, **Move to Trash** when you right-click a card or a recent shot, or the trash button on the card shown after a capture. The image and its note go to the macOS Trash, and the confirmation card has **Undo**. Anything already pasted into Claude stays there.

## Library layout

See `~/References/README.md`. In short:
- Images are stored as `YYYY-MM/date_time_title.png`.
- Each image has a `.json` note next to it with its colors and classification.
- `index.jsonl` holds every reference, one line each, for searching.
- The types are also set as Finder tags.

## Search from Claude Code

Any Claude Code session can search the library through the `refshot` MCP server. Ask in plain words, for example:
- "Use my references for pastel editorial illustration."
- "Find refs with this orange: #F26B1D."
- "Show me my dashboard references from this month."

Claude then has three tools:
- `search_references` matches your words against type, style, title, tags, mood, subject and note. You can narrow it by `types` or `color`, given as a hex or a word like "peach". Colors match by how close they look (CIEDE2000), not by exact hex.
- `get_reference` returns a reference's full details plus a small JPEG preview, so Claude can see the image itself.
- `library_overview` lists the types, style words and moods you've saved, which helps when a search finds nothing.

Private shots stay out of results unless you ask for them. The server only reads the library and never changes it. It follows the library folder chosen in Settings.

The server is the single file `mcp/refshot_mcp.py`, which runs on the system Python with nothing to install. To register it in your user-level Claude Code config, run this from the repo folder. New sessions pick it up; sessions already running don't.

```bash
claude mcp add --scope user refshot -- /usr/bin/python3 "$PWD/mcp/refshot_mcp.py"
```

The same file works as a command-line search:

```bash
python3 mcp/refshot_mcp.py search pastel editorial --type Illustration --color peach
```

## Development

```bash
swift test
```

```bash
swift run Refshot --render-previews previews
```

The second command draws every screen to PNG, in light and dark, so you can check the design without taking a real capture.

```bash
python3 -m unittest discover -s mcp
```

This tests the search server against a temporary library of fixture records.

## License

MIT. See [LICENSE](LICENSE).
