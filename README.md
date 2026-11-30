<p align="center"><img src="assets/icon.png" width="128" alt="Insomniac icon"></p>

# Insomniac

Keeps a Windows PC from going to sleep while programs you choose are open. When they close, normal sleep comes back.

- Pick programs from a checklist; uncheck one to pause it without removing it
- Starts automatically at sign-in and runs hidden in the background
- Shows a tray icon by the clock only while it's keeping the PC awake; hover to see which program, double-click to open settings
- Lets you set the normal idle-sleep timer from the same window
- Plain PowerShell scripts, with no compiled code, nothing hidden and no admin rights needed

## Install

1. Download **Insomniac.zip** from the [latest release](../../releases/latest) and unzip it anywhere.
2. Double-click **Install.cmd**.

Windows may show *"Windows protected your PC"* because the scripts are downloaded and unsigned. Click **More info → Run anyway**.

Insomniac installs for the signed-in user only and adds an **Insomniac** icon to the desktop and Start menu.

**Requires:** Windows 10 (1809 or later) or Windows 11.

## Use

Open **Insomniac** from the desktop or Start menu.

| Control | What it does |
|---|---|
| Checkbox list | Checked programs keep the PC awake while open |
| Add open program… | Pick from apps that are open right now |
| Browse for .exe… | Add a program that isn't running |
| Remove | Delete the selected program from the list |
| Sleep after X min | Normal idle-sleep timer when plugged in (0 = never) |

Changes take effect within 30 seconds.

PowerShell and Command Prompt only count when they have a visible window (or are open in Windows Terminal), so hidden background scripts won't keep the PC awake.

## How it works

- `InsomniacWatcher.ps1` runs from a per-user scheduled task named **Insomniac** at sign-in. Every 30 seconds it checks whether any enabled program is running. If one is, it holds off sleep through the Windows [`SetThreadExecutionState`](https://learn.microsoft.com/windows/win32/api/winbase/nf-winbase-setthreadexecutionstate) API, the same mechanism video players use. You can see it in `powercfg /requests`.
- `Insomniac.ps1` is the settings window. Your list is saved in `%LOCALAPPDATA%\Insomniac\apps.json`.

## Uninstall

Double-click **Uninstall.cmd**, or run `%LOCALAPPDATA%\Insomniac\Uninstall.ps1`. This removes the task, the shortcuts and the program folder. Your sleep timer setting is left as it is.

## License

[MIT](LICENSE)
