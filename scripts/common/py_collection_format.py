#!/usr/bin/env python3
"""Lint Python collection literals: one entry per line + alphabetized.

Rules:
  A. one-per-line — in a multiline set/list/dict/tuple display, no two
     entries may share a line.
     Escape: a `# fmt-ok: <why>` comment within the literal's lines.
  B. explode — a single-line set/list/dict display with >= 4 entries
     must be split one entry per line. Tuples are exempt (they are
     usually structural: coordinates, returns, `in (...)` checks).
     Escape: `# fmt-ok: <why>`.
  C. alphabetize — a set display whose elements are all string
     literals, or a dict display whose keys are all string literals,
     with >= 4 entries, must be sorted. Lists/tuples are exempt
     (element order is behavior).
     Escape: a `# order-ok: <why>` comment (e.g. precedence tables,
     category grouping).

Diff-awareness: with --diff head|cached, only literals whose line span
intersects added/changed lines are checked (whole file for untracked
files, or outside a git repo). Without --diff, whole files are checked.

Usage:
  py_collection_format.py [--diff head|cached] file.py [file2.py ...]

Exit codes: 0 clean, 1 violations (one "path:line: message" per line
on stdout), 2 usage error.
"""
from __future__ import annotations

import argparse
import ast
import subprocess
import sys

EXPLODE_MIN_ENTRIES = 4  # rule B: single-line displays with fewer stay inline
ORDER_MIN_ENTRIES = 4    # rule C: smaller string collections may stay unsorted

_DISPLAY_NAMES = {
    ast.Dict: "dict",
    ast.List: "list",
    ast.Set: "set",
    ast.Tuple: "tuple",
}


def _changed_lines(path: str, mode: str) -> set[int] | None:
    """Added/changed line numbers for `path`, or None for 'all lines'."""
    git_dir = ["git", "-C", "."]
    tracked = subprocess.run(
        [*git_dir, "ls-files", "--error-unmatch", path],
        capture_output=True,
        text=True,
    )
    if tracked.returncode != 0:
        return None  # untracked or not a git repo: treat every line as new
    args = ["diff", "-U0"]
    if mode == "cached":
        args.append("--cached")
    else:
        args.append("HEAD")
    diff = subprocess.run(
        [*git_dir, *args, "--", path], capture_output=True, text=True
    )
    if diff.returncode != 0:
        return None
    lines: set[int] = set()
    for raw in diff.stdout.splitlines():
        if not raw.startswith("@@"):
            continue
        # @@ -a,b +c,d @@ — take the post-image range c..c+d-1
        plus = raw.split("+", 1)[1].split(" ", 1)[0]
        start, _, count = plus.partition(",")
        n = int(count) if count else 1
        lines.update(range(int(start), int(start) + n))
    return lines


def _entries(node: ast.AST) -> list[ast.AST]:
    """Entry-start nodes of a display (dict entries start at key or, for
    `**spread`, at the value)."""
    if isinstance(node, ast.Dict):
        return [k if k is not None else v for k, v in zip(node.keys, node.values)]
    return list(node.elts)


def _has_escape(src_lines: list[str], node: ast.AST, tag: str) -> bool:
    for i in range(node.lineno, node.end_lineno + 1):
        if tag in src_lines[i - 1]:
            return True
    return False


def _string_values(node: ast.AST) -> list[str] | None:
    """The sortable strings of a set (elements) or dict (keys), else None."""
    if isinstance(node, ast.Set):
        items = node.elts
    elif isinstance(node, ast.Dict):
        if any(k is None for k in node.keys):  # dict has a **spread entry
            return None
        items = node.keys
    else:
        return None
    if not all(isinstance(i, ast.Constant) and isinstance(i.value, str) for i in items):
        return None
    return [i.value for i in items]


def lint_source(source: str, path: str, changed: set[int] | None) -> list[str]:
    try:
        tree = ast.parse(source)
    except SyntaxError:
        return []  # syntax checking is another hook's job
    src_lines = source.splitlines()
    violations = []
    for node in ast.walk(tree):
        kind = _DISPLAY_NAMES.get(type(node))
        if kind is None:
            continue
        entries = _entries(node)
        if len(entries) < 2:
            continue
        if changed is not None and not any(
            line in changed for line in range(node.lineno, node.end_lineno + 1)
        ):
            continue
        multiline = node.end_lineno > node.lineno

        if not _has_escape(src_lines, node, "fmt-ok"):
            if multiline:
                shared = [
                    e2.lineno
                    for e1, e2 in zip(entries, entries[1:])
                    if e2.lineno <= e1.end_lineno
                ]
                if shared:
                    violations.append(
                        f"{path}:{node.lineno}: multiline {kind} literal: one "
                        f"entry per line (entries share line {shared[0]}; "
                        f"'# fmt-ok: <why>' if grouping is deliberate)"
                    )
            elif kind != "tuple" and len(entries) >= EXPLODE_MIN_ENTRIES:
                violations.append(
                    f"{path}:{node.lineno}: single-line {kind} literal with "
                    f"{len(entries)} entries: split one entry per line "
                    f"('# fmt-ok: <why>' to keep inline)"
                )

        values = _string_values(node)
        if (
            values is not None
            and len(values) >= ORDER_MIN_ENTRIES
            and values != sorted(values)
            and not _has_escape(src_lines, node, "order-ok")
        ):
            bad = next(
                (a, b) for a, b in zip(values, values[1:]) if a > b
            )
            what = "keys" if kind == "dict" else "entries"
            violations.append(
                f"{path}:{node.lineno}: {kind} literal: {what} not "
                f"alphabetized ({bad[0]!r} before {bad[1]!r}; "
                f"'# order-ok: <why>' if order is deliberate)"
            )
    return violations


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--diff", choices=["head", "cached"], default=None)
    parser.add_argument("files", nargs="+")
    args = parser.parse_args()

    all_violations = []
    for path in args.files:
        if not path.endswith(".py"):
            continue
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                source = f.read()
        except OSError as e:
            print(f"{path}: unreadable ({e})", file=sys.stderr)
            return 2
        changed = _changed_lines(path, args.diff) if args.diff else None
        all_violations.extend(lint_source(source, path, changed))

    for v in all_violations:
        print(v)
    return 1 if all_violations else 0


if __name__ == "__main__":
    sys.exit(main())
