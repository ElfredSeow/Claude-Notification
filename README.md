# Claude Code Desktop Notifications (Windows)

Get a **Windows desktop notification when Claude Code finishes responding**, with
a **preview of the reply** — and **click the notification to jump straight back
to the window** the session is running in (your terminal or VS Code).

![status](https://img.shields.io/badge/platform-Windows%2010%20%2F%2011-blue)

---

## What you get

- 🔔 A native toast notification the moment Claude finishes a turn.
- 📝 A preview of Claude's last reply (first ~220 characters) in the toast body.
- 🏷️ The project folder name as a subtitle, so you can tell sessions apart.
- 🖱️ **Click the toast → the exact window that ran the session comes to the front**
  (restored from minimized if needed).

It works by installing three Claude Code hooks and a per-user URL protocol. No
admin rights required.

---

## Install

### Option A — one-click installer (recommended)

1. Download **`Install-ClaudeNotify.exe`** from the
   [latest release](../../releases/latest).
2. Double-click it. That's it.
3. In Claude Code, open `/hooks` once (or restart Claude Code) so it loads the
   new hooks.

### Option B — from source (no exe)

```powershell
git clone https://github.com/ElfredSeow/Claude-Notification.git
cd Claude-Notification
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

Then open `/hooks` in Claude Code (or restart it).

---

## Uninstall / revert

Runs a clean revert — removes the hooks, deletes the deployed scripts, and
unregisters the protocol. Anything unrelated in your `settings.json` is left
untouched.

- **Installer exe:** download and run **`Uninstall-ClaudeNotify.exe`**, **or**
- **From source:** `powershell -ExecutionPolicy Bypass -File .\uninstall.ps1`

Want your `settings.json` restored *exactly* as it was before the first install?

```powershell
powershell -ExecutionPolicy Bypass -File .\uninstall.ps1 -RestoreBackup
```

(The first install saves a copy at
`~\.claude\hooks\claude-notify\settings.backup.json`.)

---

## What it changes on your machine

Everything lives under your Claude config root (`%USERPROFILE%\.claude`):

| Location | Purpose |
|---|---|
| `~\.claude\hooks\claude-notify\notify.ps1` | Stop hook — builds the toast |
| `~\.claude\hooks\claude-notify\capture-window.ps1` | UserPromptSubmit hook — remembers the window |
| `~\.claude\hooks\claude-notify\focus.ps1` | Protocol handler — focuses the window on click |
| `~\.claude\hooks\claude-notify\state\` | Per-session window handles (auto-pruned) |
| `~\.claude\hooks\claude-notify\settings.backup.json` | Backup of your original settings |
| `~\.claude\settings.json` | Adds `Stop` + `UserPromptSubmit` hooks |
| `HKCU\Software\Classes\claudecodefocus` | The `claudecodefocus:` click protocol |

---

## How click-to-focus works

Focusing "the right window" is the tricky part, solved in three pieces:

1. **Remember the window.** On every prompt you submit, the `UserPromptSubmit`
   hook records the foreground window handle (HWND), keyed by session id. When
   you hit Enter, the window you're typing in *is* the foreground window — so
   this reliably captures your terminal or VS Code window across Windows
   Terminal, conhost, and the VS Code extension.

2. **Make the toast clickable.** The `Stop` hook builds a toast whose click
   action is `claudecodefocus:<HWND>` (a protocol-activated toast). The
   `claudecodefocus:` scheme is registered once (per-user, in `HKCU`) to point
   at `focus.ps1`.

3. **Focus on click.** Clicking the toast launches `focus.ps1 <HWND>`, which
   restores the window if minimized and brings it to the foreground using the
   standard `AttachThreadInput` + `SetForegroundWindow` sequence.

---

## Building the installers yourself

Requires only Windows (uses the built-in .NET Framework C# compiler, `csc.exe` —
no SDK, no third-party modules):

```powershell
powershell -ExecutionPolicy Bypass -File .\build\build.ps1
# -> dist\Install-ClaudeNotify.exe
# -> dist\Uninstall-ClaudeNotify.exe
```

Each `.exe` is a tiny C# launcher that embeds the matching `.ps1` as a base64
payload, so it is fully self-contained — nothing else needs to be shipped
alongside it.

---

## Troubleshooting

- **No notification appears.** Open `/hooks` in Claude Code once (this reloads
  the config) or restart Claude Code. Also check Windows **Settings → System →
  Notifications** is on and Focus Assist / Do Not Disturb is off.
- **Notification shows but clicking does nothing.** The window is only captured
  starting from your *next* prompt after installing. Submit one prompt, then the
  following completion's toast will be clickable. If the original window was
  closed, there's nothing to focus.
- **Preview is generic ("Claude has finished responding").** That turn ended
  without a text reply (e.g. it stopped on a tool call).

---

## Requirements

- Windows 10 / 11
- Claude Code
- Windows PowerShell 5.1 (ships with Windows) — used to run the hooks

---

## License

See [LICENSE](LICENSE).
