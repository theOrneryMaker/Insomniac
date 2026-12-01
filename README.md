<p align="center"><img src="assets/icon.png" width="128" alt="Insomniac icon"></p>

# Insomniac

Keeps a Windows PC from going to sleep while programs you choose are open. When they close, normal sleep comes back.

- Finds your installed programs automatically; just tick the ones that should keep the PC awake
- Starts automatically at sign-in and runs hidden in the background
- Shows a tray icon by the clock: coloured while it's keeping the PC awake (hover to see which program), grey otherwise
- Right-click the tray icon to open settings, pause for an hour, or quit
- Optionally keeps the screen on too, per program
- Optionally stays awake during set daily hours or while a big download is running, and for a few minutes after any of these end
- Lets you set the normal idle-sleep timer (plugged in and on battery) from the same window
- Plain PowerShell scripts, with no compiled code, nothing hidden and no admin rights needed

## Install

1. Download **Insomniac.zip** from the [latest release](../../releases/latest) and unzip it anywhere.
2. Double-click **Install.cmd**.

To set up a PC with its program list in one step (for example when installing for a customer), run from a command prompt in the unzipped folder:

```
Install.cmd -Quiet -Apps obs64,steam,vlc
```

`-Apps` takes program file names (`.exe` optional). On a new install they replace the starter list; on an existing install they're added to it. `-Quiet` skips the pop-ups.

Windows may show *"Windows protected your PC"* because the scripts are downloaded and unsigned. Click **More info → Run anyway**.

Insomniac installs for the signed-in user only and adds an **Insomniac** icon to the desktop and Start menu.

**Requires:** Windows 10 (1809 or later) or Windows 11.

## Use

Open **Insomniac** from the desktop or Start menu.

| Control | What it does |
|---|---|
| Program list | Filled automatically from the Start menu each time the window opens, so newly installed programs appear on their own |
| Keep awake ☑ | While that program is open, the PC won't go to sleep |
| Screen on ☑ | Keeps the display on too (handy for videos, presentations or watching progress). Ticking it also ticks Keep awake |
| Search box | Filters the list by program or file name |
| Find open programs | Highlights everything running right now and moves it to the top, adding any the scan missed (such as portable or Store apps) |
| Browse for .exe… | Add a program that isn't in the list and isn't running |
| Remove (or the Delete key) | Takes a program out of the list, after asking first. The scan won't add it back; Browse or Find open programs will |
| For X min after a program closes… | Keeps the PC awake a little longer after the last reason ends (default 5 min) |
| Every day between … and … | Stays awake during those hours; can cross midnight (e.g. 22:00–06:00) |
| While downloading faster than 1 MB/s | Stays awake while the PC is receiving data at that speed (measured every 30 seconds) |
| Sleep after X min | Normal idle-sleep timer, plugged in and on battery (0 = never). Laptops show both; desktops show one |

### Tray menu

| Item | What it does |
|---|---|
| Open Insomniac | Opens the settings window (or double-click the icon) |
| Pause for 1 hour | Lets the PC sleep normally for an hour, then goes back to watching. **Resume now** ends it early (also in the settings window) |
| Quit | Stops Insomniac and keeps it off, even after a restart. Turn it back on with **Turn on** in the settings window |

Changes to the list take effect within a few seconds. Opening Insomniac again while it's already open brings the existing window to the front.

PowerShell and Command Prompt only count when they have a visible window (or are open in Windows Terminal), so hidden background scripts won't keep the PC awake.

## How it works

- `InsomniacWatcher.ps1` runs from a per-user scheduled task named **Insomniac** at sign-in. Every 30 seconds it checks whether any enabled program is running. If one is, it holds off sleep through the Windows [`SetThreadExecutionState`](https://learn.microsoft.com/windows/win32/api/winbase/nf-winbase-setthreadexecutionstate) API, the same mechanism video players use. You can see it in `powercfg /requests`.
- If the watcher stops unexpectedly, the task starts it again within 5 minutes.
- `Insomniac.ps1` is the settings window. Your list is saved in `%LOCALAPPDATA%\Insomniac\apps.json` and the other options in `settings.json`.
- The watcher writes a short log to `%LOCALAPPDATA%\Insomniac\watcher.log`: when it starts, when it starts or stops keeping the PC awake, and any errors. Check this first when troubleshooting.

## Uninstall

Double-click **Uninstall.cmd**, or run `%LOCALAPPDATA%\Insomniac\Uninstall.ps1`. This removes the task, the shortcuts and the program folder. Your sleep timer setting is left as it is.

## License

[MIT](LICENSE)
