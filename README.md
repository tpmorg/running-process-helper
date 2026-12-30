# Localhost

## macOS menu bar app

Build the app on macOS 13 or later with Xcode Command Line Tools installed:

```sh
sh build-app.sh
```

Open `Localhost.app` in Finder. Its terminal icon appears in the menu bar; click it
to search listening TCP ports, inspect process details, open or copy a localhost
address, and stop a process. The list refreshes while the menu is open. Stop sends
SIGTERM; Force stop sends SIGKILL. Both ask for confirmation and affect the entire
process, including any other ports it owns.

Enable **Launch at login** in the menu to start the app automatically. macOS may
ask you to approve it in System Settings > General > Login Items. Keep the app in
a stable location after enabling this setting; if you move it, disable and re-enable
the setting. The app uses an ad-hoc signature and may need to be opened via
right-click > Open the first time.

The list contains TCP listeners visible to your user, not every running process.
Stopping processes owned by another user may fail with a permission error.

## Terminal version

A small terminal UI for finding local TCP listeners and stopping the ones you no
longer want running.

## Run

```sh
python3 localhost_tui.py
```

## Controls

- `Up` / `Down`: move selection
- `/`: filter by port, PID, command, bind address, arguments, or working directory
- `c`: clear the active filter
- `g`: jump to a port, PID, or text match
- `r`: refresh
- `s`: send `SIGTERM` to the selected process
- `p`: type a port, PID, or text match and stop that process
- `K`: send `SIGKILL` to the selected process
- `q` / `Esc`: quit

The app uses `lsof` and `ps` to show the bound address, port, PID, command,
arguments, and working directory when the OS allows it.
