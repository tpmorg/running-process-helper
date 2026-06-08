# Localhost TUI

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
