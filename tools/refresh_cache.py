#!/usr/bin/env python3
"""Regenerate disco-tracker/.cache/codebase_index.md from src/**/*.lua."""

from __future__ import annotations

import datetime
import re
from collections import defaultdict
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parent.parent
SRC_DIR = REPO_ROOT / "src"
OUT_FILE = REPO_ROOT / ".cache" / "codebase_index.md"

RE_REQUIRE = re.compile(r'require\s*\(\s*["\']([^"\']+)["\']\s*\)')
RE_EXPORT_FN = re.compile(r'^\s*function\s+([A-Za-z_][A-Za-z0-9_]*)\.([A-Za-z_][A-Za-z0-9_]*)\s*\(')
RE_REG_HOOK = re.compile(r'RegisterHook\s*\(([^,\)]+)')
RE_LOOP_TIMER = re.compile(r'\b(LoopAsync|LoopInGameThreadWithDelay|StartGameThreadLoop)\s*\(([^,\n]+)')
RE_KEYBIND = re.compile(r'RegisterKeyBind\s*\(\s*(Key\.[A-Za-z0-9_]+)\s*,')
RE_HOT_LOOKUP = re.compile(
    r'\b(FindAllOf|FindFirstOf|StaticFindObject|UEHelpers\.GetPlayerController|UEHelpers\.GetWorld|UEHelpers\.GetGameInstance)\s*\('
)
RE_IO_OPEN = re.compile(r'io\.open\s*\([^,\)]+,\s*["\']([^"\']+)["\']\)')
RE_BOUNDARY = re.compile(r'\b(ToFText|FText|Conv_StringToText|IsInViewport|SetVisibility)\s*[:(]')


def strip_lua_comment(line: str) -> str:
    """Return line slice preceding any single-line Lua comment (--)."""
    in_quote: str | None = None
    escaped = False
    for i, ch in enumerate(line):
        if escaped:
            escaped = False
        elif in_quote:
            if ch == "\\":
                escaped = True
            elif ch == in_quote:
                in_quote = None
        else:
            if ch in ('"', "'"):
                in_quote = ch
            elif ch == "-" and i + 1 < len(line) and line[i + 1] == "-":
                return line[:i]
    return line


def compress_ranges(lines: list[int]) -> str:
    """Collapse consecutive line numbers into compact ranges (e.g. 18-24,95)."""
    if not lines:
        return ""
    s = sorted(set(lines))
    out: list[str] = []
    start = prev = s[0]
    for n in s[1:]:
        if n == prev + 1:
            prev = n
        else:
            out.append(f"{start}-{prev}" if start != prev else str(start))
            start = prev = n
    out.append(f"{start}-{prev}" if start != prev else str(start))
    return ",".join(out)


def group_calls(items: list[tuple[str, int, str]]) -> str:
    """Group (basename, line, tag) tuples by file, then tag, into compact strings."""
    by_file: dict[str, dict[str, list[int]]] = defaultdict(lambda: defaultdict(list))
    for base, lineno, tag in items:
        by_file[base][tag].append(lineno)
    parts: list[str] = []
    for base, tags in by_file.items():
        tag_str = ", ".join(f"{tag}:{compress_ranges(ls)}" for tag, ls in tags.items())
        parts.append(f"`{base}`[{tag_str}]")
    return "; ".join(parts)


def scan_lua_file(path: Path) -> dict:
    """Extract exports, deps, hooks, timers, keybinds, lookups, I/O, and UI boundaries."""
    rel = path.relative_to(SRC_DIR).as_posix()
    base = path.name
    lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    reqs: list[str] = []
    exports: list[str] = []
    hooks: list[str] = []
    timers: list[str] = []
    keybinds: list[str] = []
    lookups: list[tuple[str, int, str]] = []
    io_calls: list[tuple[str, int, str]] = []
    boundaries: list[tuple[str, int, str]] = []

    in_block = False
    for lineno, line in enumerate(lines, 1):
        stripped = line.strip()
        if in_block:
            if "]]" in stripped:
                in_block = False
            continue
        if stripped.startswith("--[["):
            if "]]" not in stripped[4:]:
                in_block = True
            continue
        code = strip_lua_comment(line)
        if not code.strip():
            continue

        for m in RE_REQUIRE.finditer(code):
            dep = m.group(1).rsplit(".", 1)[-1]
            if dep not in reqs:
                reqs.append(dep)

        if m := RE_EXPORT_FN.match(code):
            exports.append(f"{m.group(2)}:{lineno}")

        if m := RE_REG_HOOK.search(code):
            target = m.group(1).strip().replace("GAME_PATHS.", "").replace(' .. "', "")
            hooks.append(f"`{base}:{lineno}` {target}")

        if m := RE_LOOP_TIMER.search(code):
            if not code.lstrip().startswith("local function"):
                timers.append(f"`{base}:{lineno}` {m.group(1)}({m.group(2).strip()})")

        if m := RE_KEYBIND.search(code):
            snippet = " ".join(lines[lineno - 1 : min(len(lines), lineno + 6)])
            gt = "GT" if "ExecuteInGameThread" in snippet else "OFF-GT"
            keybinds.append(f"{m.group(1)}({gt}:{lineno})")

        for m in RE_HOT_LOOKUP.finditer(code):
            lookups.append((base, lineno, m.group(1).replace("UEHelpers.", "UEH.")))

        if m := RE_IO_OPEN.search(code):
            io_calls.append((base, lineno, m.group(1)))

        for m in RE_BOUNDARY.finditer(code):
            if m.group(1) == "SetVisibility" and "function M.SetVisibility" in code:
                continue
            boundaries.append((base, lineno, m.group(1)))

    return {
        "rel": rel,
        "lines": len(lines),
        "bytes": path.stat().st_size,
        "reqs": reqs,
        "exports": exports,
        "hooks": hooks,
        "timers": timers,
        "keybinds": keybinds,
        "lookups": lookups,
        "io_calls": io_calls,
        "boundaries": boundaries,
    }


def main() -> None:
    lua_files = sorted(SRC_DIR.rglob("*.lua"))
    records = [scan_lua_file(p) for p in lua_files]

    total_bytes = sum(r["bytes"] for r in records)
    total_lines = sum(r["lines"] for r in records)
    now_utc = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d %H:%M UTC")

    out: list[str] = [
        "# Marquee Codebase Index (Auto-Generated)",
        "",
        f"Updated: {now_utc} | {len(records)} `.lua` files | {total_lines:,}L / {total_bytes:,}B (~{total_bytes // 4:,} tok) | Refresh: `python disco-tracker/tools/refresh_cache.py`",
        "",
        "## 1. Module Inventory (`disco-tracker/src/`)",
        "",
        "| Module | L | Deps | Exports (`fn:Line`) |",
        "|---|---:|---|---|",
    ]

    for r in records:
        deps = ",".join(r["reqs"]) or "-"
        exps = ",".join(r["exports"]) or "-"
        out.append(f"|`{r['rel']}`|{r['lines']}|{deps}|{exps}|")

    all_hooks = [x for r in records for x in r["hooks"]]
    all_timers = [x for r in records for x in r["timers"]]
    all_keys = [x for r in records for x in r["keybinds"]]
    all_lookups = [x for r in records for x in r["lookups"]]
    all_io = [x for r in records for x in r["io_calls"]]
    all_bound = [x for r in records for x in r["boundaries"]]

    out.extend([
        "",
        "## 2. Architecture",
        "- `_G.__SessionAggAccuracy` (`main.lua:31-52`): score/combo/sync/move-scores/stars/song-meta/PB/HUD/hook flags.",
        "- State machine: `PRE_GAME(1)`->`IN_GAME(2)`->`RESULTS(3)` (`IsHubWorld` badge vs `IsNonGameplayWorld` gate).",
        "- Lyrics: `resolver`->`store`->`lrc`->`engine`->`lyrics_hud`. `deploy.ps1` syncs `src/*` (`log.lua opens=-3` block-check FP).",
        "",
        "## 3. Extracted Hooks, Timers, Keybinds & Hot-Path Calls",
        "- **Hooks**: " + (", ".join(all_hooks) or "none"),
        "- **Timers**: " + (", ".join(all_timers) or "none"),
        "- **Keybinds (`main.lua`)**: " + (", ".join(all_keys) or "none"),
        "- **Lookups**: " + (group_calls(all_lookups) or "none"),
        "- **Disk I/O**: " + (group_calls(all_io) or "none"),
        "- **UI Boundaries**: " + (group_calls(all_bound) or "none"),
        "",
    ])

    OUT_FILE.parent.mkdir(parents=True, exist_ok=True)
    OUT_FILE.write_text("\n".join(out), encoding="utf-8")
    print(f"Wrote {OUT_FILE} ({OUT_FILE.stat().st_size} bytes, {len(records)} modules)")


if __name__ == "__main__":
    main()
