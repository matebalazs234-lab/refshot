# Refshot for Windows: plan

Status: proposal, 2026-10-28. Nothing is built yet.

**Goal:** a public, signed Windows version of Refshot that installs without admin rights,
updates itself and keeps the library in exactly the Mac app's format. The MCP search
server should work on both platforms.

**Decisions so far:**
- Built with **Tauri 2**: a Rust core for the system parts, with the screens in HTML and CSS.
- Public release from the start.
- Tested on a real Windows PC.

The Mac app stays as it is. Replacing it with the Tauri app is not part of this plan.

## What carries over and what doesn't

| Mac app | Windows version |
|---|---|
| Menu-bar icon and panel | System-tray icon; the panel opens next to it |
| ⌃⌥S shortcut (Carbon hot key) | Global shortcut (`RegisterHotKey`, via Tauri's global-shortcut plugin). **Not Ctrl+Alt+…**: on Hungarian and many other European layouts Ctrl+Alt is AltGr, so Ctrl+Alt+S types "đ". Also not Win+Shift+S (Snipping Tool). The person picks one on first run. The default gets chosen in M3, after testing on Hungarian and US layouts |
| ScreenCaptureKit, with a permission prompt | Screen capture of every monitor (`xcap` crate). Windows asks for no permission |
| Accessibility presses ⌘V in Claude | Image on the clipboard, Claude's window brought forward, Ctrl+V sent with `SendInput`. No permission needed. Never presses Enter |
| Keychain | Windows Credential Manager (`keyring` crate) |
| Library: image + sidecar JSON + `index.jsonl` + Finder tags | The same, minus Finder tags, which Windows has no equivalent for |
| New York serif headings | Not available on Windows. Bundle an open-licence serif, after checking it has ő and ű (U+0151, U+0171) |
| Aperture mark (`Aperture.swift`) | The same drawing as an SVG |
| Video clips (ScreenCaptureKit + AVFoundation) | Later: `windows-capture` crate, whose Graphics Capture API has a built-in MP4 encoder |

## v1 scope

**In v1:**
1. **Tray icon and menu panel:** recent shots, mode chips (Claude, Library, Both, Private),
   Open library, Settings, Quit.
2. **Capture:** the shortcut freezes every monitor, the person drags a region, keys 1–4
   switch mode and Esc cancels. Must handle several monitors with different scaling
   (100 %, 125 %, 150 %).
3. **Paste** into the Claude desktop app, or into the app the person was in. If Windows
   won't bring the window forward, fall back to "Copied, press Ctrl+V".
4. **Save** to `%USERPROFILE%\References` or a chosen folder, in the Mac format byte for
   byte (see "Library format rules" below).
5. **Classify** with Claude Haiku 5.5 using the person's own key. Colours are measured
   locally. Private mode sends nothing.
6. **The "What do you like about it?" bubble**, because it is what makes classification
   good.
7. **Library window:** masonry grid, search, type and colour filters, a detail panel (copy
   hex, send to Claude, open, show in Explorer, re-describe) and delete to the Recycle Bin
   with Undo.
8. **Settings:** API key (saved only to Credential Manager), paste target, library folder,
   shortcut, open at login, bubble on/off.
9. **First run:** pick the shortcut, add a key or skip it, take a test shot.
10. **Install, update, uninstall:**
    - a per-user NSIS installer (no admin), signed;
    - automatic updates through Tauri's updater, with updates signed by a separate key and
      served from GitHub Releases;
    - uninstalling leaves the library alone.
11. **MCP server on Windows:**
    - it finds the library folder in the Windows app's settings file instead of the Mac
      preferences;
    - it makes previews with built-in Windows PowerShell instead of `sips`;
    - it adds no new dependencies.

**Later (v1.1 and on):** video clips with contact sheets, the full-size viewer (lightbox),
a Microsoft Store listing, a winget package (Windows' command-line installer) and an Arm64
build.

**Not planned:** Linux, and replacing the Mac app.

## Library format rules (high risk)

A library must open in either app, including one synced between a Mac and a PC. Before any
Windows code is written, these rules get pinned down in `shared/library-format.md` and a
shared sample library:

- `file` and `video` paths are relative and always use `/`, never `\`.
- `index.jsonl` lines end in `\n`, never `\r\n`. A later line wins over an earlier one, and
  the sidecar beats the index.
- Ids and file names use the Mac pattern: `YYYY-MM/YYYY-MM-DD_HHMMSS_slug.png`, in local
  time, with ASCII slugs.
- JSON field names, date format and optional fields match `RefRecord` exactly. A new field
  is added to the spec and both apps together, never to one app alone, because the Mac app
  drops fields it doesn't know when it rewrites a sidecar.
- The classification prompt and the list of types live in one shared file that both apps
  read, so they can't drift apart.

The Swift tests, the Rust tests and the MCP tests all read the same sample library in
`shared/fixtures/` and must agree on it.

## Repo layout

```
refshot/
  Sources/ Tests/ Package.swift scripts/   Mac app (unchanged, except reading the shared prompt)
  mcp/                                     search server, made cross-platform
  shared/
    library-format.md                      the format spec, the source of truth
    classifier/prompt.md, types.json       read by both apps
    fixtures/library/                      sample library for every test suite
  windows/                                 the Tauri app
    src/                                   screens: panel, overlay toolbar, bubble, toast, library, settings
    src-tauri/src/                         Rust: tray, shortcut, capture, paste, credentials,
                                           library, classifier, colours, settings
    src-tauri/tauri.conf.json
    TESTING.md                             manual test checklist for the PC
  .github/workflows/windows.yml            build and test on every push; signed release on a tag
  INSTALL.md                               gains a Windows section
  docs/windows-plan.md                     this plan
```

## How we build and test

**On the Mac:** a Tauri app also runs on macOS, so the library code, the classifier and
every screen are built and tested on the Mac first. The screens can be previewed on
localhost in a browser. `cargo test` covers the library format, the requests to the API
and colour measurement.

**On the Windows PC:** this is where the Windows-only parts get built and checked: tray,
shortcut, capture, paste, Credential Manager and start at login.

One-time setup on the PC:
- Git;
- Rust;
- Visual Studio Build Tools with "Desktop development with C++";
- Node.js LTS;
- Python 3.9+ for the MCP server;
- Claude Code (the desktop app's Code tab or the CLI).

A Claude Code session on the PC builds and runs the app there, and the person at the PC
does the clicking. The alternative is driving the PC over SSH from the Mac, but the clicks
still have to happen at the PC.

**In CI:** GitHub Actions (GitHub's build servers) runs the Rust and MCP tests on Windows
and builds the installer on every push. A version tag builds, signs and publishes a
release.

**Manual checklist** (`windows/TESTING.md`), run before every release on the PC:
1. Fresh install as a normal (non-admin) user.
2. First run.
3. Shortcut, including on a Hungarian keyboard.
4. A capture on each monitor, at different scaling.
5. Paste into Claude.
6. Save and classify.
7. Private mode with the network off.
8. Library search, delete and Undo.
9. Open at login after a reboot.
10. Update from the previous version.
11. Uninstall keeps the library.
12. What SmartScreen shows on a fresh download.

## Signing (decision needed)

Without a signature, Windows shows "Windows protected your PC" and the person has to click
More info → Run anyway. Options:

| Option | Cost | Publisher shown | Catch |
|---|---|---|---|
| **SignPath Foundation** (free signing for open-source projects) | Free | SignPath Foundation | Needs an OSI licence (MIT is fine) and fully automated GitHub builds. The software must already be released and must publish a code-signing policy. Approval takes days. |
| **Azure Artifact Signing** as an organization | $9.99 / month | The organization | Individuals qualify only in the USA and Canada. EU organizations qualify. Needs a paid Azure subscription. |
| **OV certificate** from a certificate authority | about $150–300 / year | Your name | The key must sit on a hardware token or in a cloud HSM (a secure key store), which makes CI signing fiddlier. |

Even a signed app can get a SmartScreen warning until it builds download reputation.

**Recommendation:** SignPath. Ship one unsigned beta release to qualify, then sign every
release after that.

The **Microsoft Store** is a separate, free route for later:
- individual developer accounts are free, and verification uses an ID and a selfie;
- if we submit an MSIX package, Microsoft signs it;
- a plain MSI or EXE would still need our own certificate.

## Milestones

| | Work | Where | Model |
|---|---|---|---|
| M0 | PC toolchain, `windows/` skeleton, CI building an unsigned installer | PC + CI | Opus (CI and secrets setup) |
| M1 | `shared/` format spec, fixtures and prompt; Rust library and classifier modules; tests on Mac and CI | Mac | Opus or Fable, with a careful review (data format and API key) |
| M2 | Screens: panel, overlay toolbar, bubble, toast, library, settings, first run | Mac (localhost preview) | Sonnet, with a build check and a top-model review |
| M3 | Windows layer: tray, shortcut, capture, paste, Credential Manager, open at login | PC | Opus (fiddly Win32 behaviour) |
| M4 | Installer, updater, MCP on Windows, `INSTALL.md` Windows section, unsigned beta | PC + CI | Opus (updater key and release pipeline) |
| M5 | Signing, `TESTING.md` pass, one full review, public v1 | CI + PC | Opus or Fable for the pre-launch review |

**Rough size:** 2–4 working sessions. For comparison, the whole Mac app (about 7,400 lines
including the MCP server) was built in about a day. Windows v1 is smaller, because it has no
video, and the Mac app already settles every design and wording question. What it adds:
- a second machine to test on;
- a release pipeline (installer and updates) that the Mac app never needed.

Expect most of the extra time to go on fixes found while testing on the PC.

## Costs

| Item | Cost |
|---|---|
| Code signing | Free (SignPath), $120 a year (Azure, as an organization), or $150–300 a year (OV certificate) |
| GitHub Actions | Free on standard runners once the repo is public. While it's private, Windows builds use up the free monthly minutes faster than Linux builds |
| Microsoft Store (later) | Free for individual developers |
| Windows PC | Already available |
| API calls while testing | About $0.0005 a shot, so negligible |
| Claude usage while building it | The only real cost, once signing is free or skipped. Expect about the same as the Mac build, plus the testing rounds on the PC |

## Risks

- **Windows blocks apps from stealing focus.** Bringing Claude's window forward may fail
  sometimes, so the "Copied, press Ctrl+V" fallback must always work.
- **Pasting into an app running as administrator is blocked** (UIPI, Windows' rule that
  normal apps can't send input to admin apps). Show a clear message when that happens.
- **Mixed-scaling monitors** are the classic source of off-by-some-pixels crops. Test them
  in M3.
- **The Claude desktop app may change.** Find it by its process, not its window title, and
  keep the "app you were in" target as a backup.
- **Library format drift** would split libraries between the platforms. The shared
  fixtures and spec exist to prevent it.

## Sources checked on 2026-10-28

- Tauri 2 Windows code signing: https://v2.tauri.app/distribute/sign/windows/
- Azure Artifact Signing eligibility: https://learn.microsoft.com/en-us/azure/artifact-signing/quickstart
- Microsoft code-signing options and Store re-signing: https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/code-signing-options
- Free Microsoft Store registration for individuals: https://blogs.windows.com/windowsdeveloper/2025/09/10/free-developer-registration-for-individual-developers-on-microsoft-store/
- SignPath Foundation conditions: https://signpath.org/terms
- `windows-capture` crate: https://docs.rs/windows-capture
