# Installing Refshot: a guide for AI agents

You are a coding agent (Claude Code or similar) helping someone install Refshot on their Mac
from this folder. Follow the steps in order. Run the commands yourself; the steps marked
**Human** need the person to click something, so tell them exactly what to do and wait.

## Rules

- **Never handle the Anthropic API key.** Don't ask for it, read it, print it, put it in a
  command, file or environment variable, or store it with `security`. The person pastes it
  into Refshot's own Settings window, which saves it in their Keychain. If they paste it into
  the chat anyway, tell them to revoke it at console.anthropic.com and make a new one.
- **Privacy permissions and Keychain dialogs belong to the person.** You may open the right
  System Settings pane for them. Never run `tccutil`, edit the TCC database, or use `sudo`.
- **Don't create certificates or change Keychain trust settings.** The optional signing
  certificate in step 8 is a Human step.
- **Ask before changing their Claude Code config** (step 7).
- Refshot has no package dependencies, so the build downloads nothing.

## 1. Check the Mac

```bash
uname -s && sw_vers -productVersion && swift --version
```

- `uname -s` must say `Darwin`. Refshot is macOS-only; on Windows or Linux, stop and say so.
- macOS must be 15 or later.
- Swift must be 6.3 or later. If `swift` is missing, run `xcode-select --install`
  (**Human**: click Install in the dialog, then wait for it to finish). If Swift is older,
  the person updates Xcode or the Command Line Tools in System Settings → General → Software
  Update.

## 2. Get the code

If you aren't already in the Refshot folder:

```bash
git clone https://github.com/matebalazs234-lab/refshot.git && cd refshot
```

## 3. Build

```bash
./scripts/build-app.sh
```

It ends with `Built dist/Refshot.app (signed with: ad hoc)`. The script quits any running
Refshot first.

## 4. Install and open

```bash
ditto dist/Refshot.app /Applications/Refshot.app && open /Applications/Refshot.app
```

If `/Applications` isn't writable, use `~/Applications` instead (create it first). Don't use
`sudo`. Refshot has no Dock icon: it appears in the menu bar as viewfinder corners around a
camera aperture.

## 5. Permissions (Human)

On first launch macOS asks for **Screen Recording**. Tell the person to:
1. Click **Open System Settings** in the dialog and switch on **Refshot**.
2. Choose **Quit & Reopen** if macOS offers it. Otherwise reopen it with
   `open /Applications/Refshot.app`.

For pasting into Claude, Refshot also needs **Accessibility**. Tell them to open Refshot's
menu-bar icon → gear (Settings) → Permissions → **Allow…** next to Accessibility, then switch
on Refshot. Without it, shots are copied and they press ⌘V themselves.

If they can't find the toggles, open the panes for them:

```bash
open "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
```

Settings → Permissions → **Check again** confirms both.

## 6. Settings (Human)

In Refshot's Settings, have them:
- **Paste an Anthropic API key** into the Classification field and click **Save**. The key
  classifies Library and Both shots (about $0.0005 a shot). It's optional: without it the
  Claude and Private modes still work.
- **Choose where to paste.** "Claude app" needs the Claude desktop app
  (`ls /Applications/Claude.app` tells you; it's at claude.ai/download). Otherwise pick
  "The app you were in".
- Optionally switch on **Open Refshot at login**, choose another library folder (the default
  is `~/References`), or change the shortcut (default ⌃⌥S).

Then check the setup works: ask them to press ⌃⌥S, drag over part of the screen, and press
Esc when the "What do you like about it?" bubble appears. Then:

```bash
tail -n 1 ~/References/index.jsonl
```

There should be a new line with today's date. If they took the shot but no line appears,
Screen Recording isn't granted: go back to step 5. Use their own library folder if they
changed it.

## 7. Optional: let Claude Code search the library

Ask first. If they agree and use Claude Code, run this from the Refshot folder:

```bash
claude mcp add --scope user refshot -- /usr/bin/python3 "$PWD/mcp/refshot_mcp.py"
```

It stores this folder's absolute path, so tell them not to move or delete the folder.
Check it with:

```bash
python3 mcp/refshot_mcp.py overview && claude mcp get refshot
```

New Claude Code sessions get the `refshot` tools; sessions already running don't.

## 8. Optional: keep permissions across rebuilds (Human)

The app is signed ad hoc, so after every rebuild macOS may forget Screen Recording and
Accessibility, and the Keychain may ask again for the key. That's fine for one install. If
they'll rebuild often, they can create a self-signed code-signing certificate called
**Refshot Dev** in Keychain Access (Keychain Access → Certificate Assistant → Create a
Certificate, type Code Signing). The build script uses it automatically when it exists.

## Updating

```bash
git pull && ./scripts/build-app.sh && ditto dist/Refshot.app /Applications/Refshot.app && open /Applications/Refshot.app
```

Without the Refshot Dev certificate, repeat step 5 if a permission switched off. If macOS
asks whether Refshot may use the "Refshot — Anthropic API key" Keychain item, the person
chooses **Always Allow**.

## Troubleshooting

- **Shots don't save** (no new line in `index.jsonl`): Screen Recording is off or stale. Have
  the person switch Refshot off and on again in System Settings, then reopen Refshot. If that
  fails, give them this command to run themselves:
  `tccutil reset ScreenCapture hu.matebalazs.refshot`.
- **Nothing is pasted**: Accessibility is off, or the Claude app isn't installed (see step 6).
- **The shortcut does nothing**: another app may own ⌃⌥S. Change it in Settings → Capture.
- **macOS asks again later about screen access**: recent macOS versions sometimes re-confirm
  screen-recording apps. The person chooses Allow.

## Uninstalling

First the person clicks **Remove** next to the API key in Settings, which deletes it from the
Keychain, then **Quit** in Refshot's menu. Then:

```bash
rm -rf /Applications/Refshot.app
claude mcp remove refshot --scope user   # only if step 7 was done
```

The library folder (`~/References`) stays; deleting it is their call.
