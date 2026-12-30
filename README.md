# Localhost

A macOS menu bar utility for finding local TCP listeners and stopping processes
that are no longer needed. A terminal interface is also included.

![Localhost menu bar showing listening services and quick actions](docs/menu-bar.png)

## macOS menu bar app

- See listening ports, project directories, process names, and PIDs at a glance.
- Search by port, project, process, address, or command; clear the search with the X.
- Open or copy a localhost address directly from a service row.
- Expand a row to inspect its bind address, working directory, and full command.
- Refresh manually or let the list refresh automatically while the menu is open.
- Stop a process gracefully, or use Force stop from its expanded details.
- Optionally launch the app automatically when you log in.

The header shows the listener count and time of the last successful refresh. Stop
actions require confirmation and report whether the process is still running.

### Build and run

Build the app on macOS 13 or later with Xcode Command Line Tools installed:

```sh
sh build-app.sh
```

Open `Localhost.app` in Finder, then click its terminal icon in the menu bar.
Stop sends SIGTERM; Force stop sends SIGKILL. Either action affects the entire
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

### Run

```sh
python3 localhost_tui.py
```

### Controls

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
