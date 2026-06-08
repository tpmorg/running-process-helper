#!/usr/bin/env python3
"""Small TUI for finding and stopping local TCP listeners."""

from __future__ import annotations

import curses
import os
import re
import signal
import subprocess
import time
from dataclasses import dataclass


PORT_RE = re.compile(r":(\d+)(?:\s|\)|$)")


@dataclass(frozen=True)
class Listener:
    pid: int
    command: str
    port: int | None
    bind: str
    cwd: str
    args: str


def run(command: list[str]) -> str:
    try:
        return subprocess.check_output(command, text=True, stderr=subprocess.DEVNULL)
    except (FileNotFoundError, PermissionError, subprocess.CalledProcessError):
        return ""


def parse_lsof(output: str) -> list[tuple[int, str, str]]:
    rows: list[tuple[int, str, str]] = []
    pid: int | None = None
    command = ""

    for line in output.splitlines():
        if not line:
            continue

        tag, value = line[0], line[1:]
        if tag == "p":
            try:
                pid = int(value)
            except ValueError:
                pid = None
            command = ""
        elif tag == "c":
            command = value
        elif tag == "n" and pid is not None:
            rows.append((pid, command, value))

    return rows


def extract_port(bind: str) -> int | None:
    match = PORT_RE.search(bind)
    if not match:
        return None
    return int(match.group(1))


def process_args(pid: int) -> str:
    args = run(["ps", "-p", str(pid), "-o", "args="]).strip()
    return args.replace("\n", " ")


def process_cwd(pid: int) -> str:
    proc_cwd = f"/proc/{pid}/cwd"
    if os.path.exists(proc_cwd):
        try:
            return os.readlink(proc_cwd)
        except OSError:
            pass

    output = run(["lsof", "-a", "-p", str(pid), "-d", "cwd", "-Fn"])
    for line in output.splitlines():
        if line.startswith("n"):
            return line[1:]
    return "unknown"


def discover_listeners() -> list[Listener]:
    output = run(["lsof", "-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcn"])
    listeners_by_key: dict[tuple[int, str], Listener] = {}
    args_cache: dict[int, str] = {}
    cwd_cache: dict[int, str] = {}

    for pid, command, bind in parse_lsof(output):
        if pid not in args_cache:
            args_cache[pid] = process_args(pid)
        if pid not in cwd_cache:
            cwd_cache[pid] = process_cwd(pid)

        listener = Listener(
            pid=pid,
            command=command or "unknown",
            port=extract_port(bind),
            bind=bind,
            cwd=cwd_cache[pid],
            args=args_cache[pid],
        )
        listeners_by_key[(pid, bind)] = listener

    return sorted(
        listeners_by_key.values(),
        key=lambda item: (item.port is None, item.port or 0, item.command.lower(), item.pid),
    )


def trim(value: str, width: int) -> str:
    if width <= 0:
        return ""
    if len(value) <= width:
        return value
    if width <= 1:
        return "."
    return value[: width - 1] + "."


def safe_addstr(stdscr: curses.window, y: int, x: int, value: str, attrs: int = 0) -> None:
    height, width = stdscr.getmaxyx()
    if y < 0 or y >= height or x < 0 or x >= width:
        return

    # Some curses implementations error when writing into the bottom-right cell.
    writable_width = width - x
    if y == height - 1:
        writable_width -= 1
    if writable_width <= 0:
        return

    try:
        if attrs:
            stdscr.addstr(y, x, trim(value, writable_width), attrs)
        else:
            stdscr.addstr(y, x, trim(value, writable_width))
    except curses.error:
        pass


def color_pair(number: int) -> int:
    try:
        return curses.color_pair(number)
    except curses.error:
        return 0


def init_colors() -> None:
    if not curses.has_colors():
        return

    try:
        curses.use_default_colors()
    except curses.error:
        pass

    for number, foreground, background in (
        (1, curses.COLOR_BLACK, curses.COLOR_CYAN),
        (2, curses.COLOR_CYAN, -1),
        (3, curses.COLOR_YELLOW, -1),
    ):
        try:
            curses.init_pair(number, foreground, background)
        except curses.error:
            pass


def draw_status(stdscr: curses.window, message: str, color: int) -> None:
    height, width = stdscr.getmaxyx()
    stdscr.attron(color_pair(color))
    safe_addstr(stdscr, height - 1, 0, message.ljust(width - 1))
    stdscr.attroff(color_pair(color))


def confirm(stdscr: curses.window, prompt: str) -> bool:
    draw_status(stdscr, f"{prompt} Press y to confirm, any other key to cancel.", 3)
    key = stdscr.getch()
    return key in (ord("y"), ord("Y"))


def stop_listener(listener: Listener, sig: signal.Signals) -> str:
    try:
        os.kill(listener.pid, sig)
    except ProcessLookupError:
        return f"Process {listener.pid} is already gone."
    except PermissionError:
        return f"Permission denied stopping PID {listener.pid}."
    return f"Sent {sig.name} to PID {listener.pid}."


def listener_matches(listener: Listener, query: str) -> bool:
    if not query:
        return True

    haystack = " ".join(
        (
            str(listener.pid),
            str(listener.port or ""),
            listener.command,
            listener.bind,
            listener.cwd,
            listener.args,
        )
    ).lower()
    return query.lower() in haystack


def filter_listeners(listeners: list[Listener], query: str) -> list[Listener]:
    return [listener for listener in listeners if listener_matches(listener, query)]


def find_listener(listeners: list[Listener], value: str) -> int | None:
    value = value.strip()
    if not value:
        return None

    if value.isdigit():
        number = int(value)
        for index, listener in enumerate(listeners):
            if listener.port == number or listener.pid == number:
                return index

    lowered = value.lower()
    for index, listener in enumerate(listeners):
        if listener_matches(listener, lowered):
            return index
    return None


def prompt_input(stdscr: curses.window, prompt: str) -> str | None:
    height, width = stdscr.getmaxyx()
    draw_status(stdscr, prompt, 3)
    try:
        curses.curs_set(1)
    except curses.error:
        pass
    curses.echo()
    try:
        raw = stdscr.getstr(height - 1, min(len(prompt), max(0, width - 2)), max(1, width - len(prompt) - 2))
    except curses.error:
        raw = b""
    finally:
        curses.noecho()
        try:
            curses.curs_set(0)
        except curses.error:
            pass

    if not raw:
        return None
    return raw.decode(errors="replace").strip()


def selected_listener(listeners: list[Listener], selected: int) -> Listener | None:
    if not listeners:
        return None
    return listeners[min(selected, len(listeners) - 1)]


def draw_table(
    stdscr: curses.window,
    listeners: list[Listener],
    total_count: int,
    selected: int,
    offset: int,
    message: str,
    query: str,
) -> None:
    stdscr.erase()
    height, width = stdscr.getmaxyx()

    title = "Localhost TUI"
    help_text = "up/down move  / filter  g jump  s stop  K force  r refresh  q quit"
    stdscr.attron(curses.A_BOLD)
    safe_addstr(stdscr, 0, 0, title)
    stdscr.attroff(curses.A_BOLD)
    safe_addstr(stdscr, 0, max(0, width - len(help_text)), help_text)

    count_text = f"{len(listeners)}/{total_count} shown"
    if query:
        count_text += f"  filter: {query}"
    safe_addstr(stdscr, 1, 0, count_text)

    header = f"{'PORT':<7} {'PID':<7} {'CMD':<16} {'BIND':<28} CWD"
    stdscr.attron(color_pair(2) | curses.A_BOLD)
    safe_addstr(stdscr, 2, 0, header.ljust(width))
    stdscr.attroff(color_pair(2) | curses.A_BOLD)

    visible_height = max(0, height - 8)
    if not listeners:
        safe_addstr(stdscr, 4, 0, "No matching listening TCP processes found.")
    else:
        for screen_row, listener in enumerate(listeners[offset : offset + visible_height], start=3):
            row_index = offset + screen_row - 3
            port = str(listener.port) if listener.port is not None else "-"
            row = (
                f"{port:<7} {listener.pid:<7} "
                f"{trim(listener.command, 15):<16} "
                f"{trim(listener.bind, 27):<28} "
                f"{listener.cwd}"
            )
            if row_index == selected:
                stdscr.attron(color_pair(1) | curses.A_BOLD)
                safe_addstr(stdscr, screen_row, 0, row.ljust(width))
                stdscr.attroff(color_pair(1) | curses.A_BOLD)
            else:
                safe_addstr(stdscr, screen_row, 0, row)

    detail = selected_listener(listeners, selected)
    if detail:
        detail_top = height - 4
        stdscr.attron(color_pair(2))
        safe_addstr(stdscr, detail_top, 0, "Selected process".ljust(width))
        stdscr.attroff(color_pair(2))
        safe_addstr(stdscr, detail_top + 1, 0, detail.args or detail.command)
        safe_addstr(stdscr, detail_top + 2, 0, detail.cwd)

    draw_status(stdscr, message, 3 if message else 2)
    stdscr.refresh()


def app(stdscr: curses.window) -> None:
    try:
        curses.curs_set(0)
    except curses.error:
        pass
    init_colors()

    selected = 0
    offset = 0
    query = ""
    message = "Scanning local TCP listeners..."
    all_listeners = discover_listeners()
    listeners = filter_listeners(all_listeners, query)
    message = f"Found {len(all_listeners)} listener(s)."

    while True:
        height, _ = stdscr.getmaxyx()
        visible_height = max(1, height - 8)
        selected = min(selected, max(0, len(listeners) - 1))
        if selected < offset:
            offset = selected
        elif selected >= offset + visible_height:
            offset = selected - visible_height + 1

        draw_table(stdscr, listeners, len(all_listeners), selected, offset, message, query)
        key = stdscr.getch()

        if key in (ord("q"), 27):
            break
        if key in (curses.KEY_UP, ord("k") - 96):
            selected = max(0, selected - 1)
        elif key in (curses.KEY_DOWN, ord("j") - 96):
            selected = min(max(0, len(listeners) - 1), selected + 1)
        elif key in (ord("r"), curses.KEY_RESIZE):
            all_listeners = discover_listeners()
            listeners = filter_listeners(all_listeners, query)
            message = f"Refreshed at {time.strftime('%H:%M:%S')}. Found {len(all_listeners)} listener(s)."
        elif key == ord("/"):
            value = prompt_input(stdscr, "Filter: ")
            if value is not None:
                query = value
                selected = 0
                offset = 0
                listeners = filter_listeners(all_listeners, query)
                message = f"Showing {len(listeners)} of {len(all_listeners)} listener(s)."
        elif key == ord("c"):
            query = ""
            selected = 0
            offset = 0
            listeners = filter_listeners(all_listeners, query)
            message = "Filter cleared."
        elif key == ord("g"):
            value = prompt_input(stdscr, "Jump to port/PID/text: ")
            index = find_listener(listeners, value or "")
            if index is None:
                message = f"No match for {value!r}."
            else:
                selected = index
                message = f"Selected {value}."
        elif key == ord("s") and listeners:
            listener = listeners[selected]
            if confirm(stdscr, f"Stop {listener.command} on {listener.bind} (PID {listener.pid})?"):
                message = stop_listener(listener, signal.SIGTERM)
                time.sleep(0.3)
                all_listeners = discover_listeners()
                listeners = filter_listeners(all_listeners, query)
            else:
                message = "Canceled."
        elif key == ord("p") and listeners:
            value = prompt_input(stdscr, "Stop port/PID/text: ")
            index = find_listener(listeners, value or "")
            if index is None:
                message = f"No match for {value!r}."
            else:
                listener = listeners[index]
                if confirm(stdscr, f"Stop {listener.command} on {listener.bind} (PID {listener.pid})?"):
                    message = stop_listener(listener, signal.SIGTERM)
                    time.sleep(0.3)
                    all_listeners = discover_listeners()
                    listeners = filter_listeners(all_listeners, query)
                    selected = min(index, max(0, len(listeners) - 1))
                else:
                    message = "Canceled."
        elif key == ord("K") and listeners:
            listener = listeners[selected]
            if confirm(stdscr, f"Force stop {listener.command} on {listener.bind} (PID {listener.pid})?"):
                message = stop_listener(listener, signal.SIGKILL)
                time.sleep(0.3)
                all_listeners = discover_listeners()
                listeners = filter_listeners(all_listeners, query)
            else:
                message = "Canceled."


def main() -> None:
    if not run(["which", "lsof"]).strip():
        raise SystemExit("localhost_tui.py requires lsof, but it was not found on PATH.")
    curses.wrapper(app)


if __name__ == "__main__":
    main()
