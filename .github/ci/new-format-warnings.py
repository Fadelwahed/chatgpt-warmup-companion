#!/usr/bin/env python3
"""Fail when a change adds swift-format warnings. An older warning stays allowed until its line changes.

    new-format-warnings.py OLD_COMMIT

It checks the older and the current files with the same settings, the current ones. A warning is an older one only if
its line was not changed and the older version of that same line already had it. So a warning that was corrected in
one place never pays for a new one in another.
"""
from collections import Counter
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

# Swift 6.4.4 on Linux, fixed by its sum. It gives the same warnings as Xcode's swift-format, without a Mac.
IMAGE = "swift:6.4.4-noble@sha256:bebbd782deedca01bba833c13bc9c59fdedfe021d6ef297d257e2ea316998a64"
CONFIG = "ui/.swift-format"
PATHS = ("ui/Sources", "ui/Tests", "ui/Package.swift")
WARNING = re.compile(r"/src/(.+?):(\d+):\d+: (?:warning|error): (.*)")
HUNK = re.compile(r"@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")


def git(*words, **options):
    return subprocess.run(["git", "-c", "core.quotePath=false", *words], check=True, capture_output=True, text=True, **options).stdout


def read(output):
    """Path, line and message of every warning. Any other words are never dropped, because they could be a warning too."""
    found = []
    for line in output.splitlines():
        warning = WARNING.fullmatch(line)
        if warning:
            found.append((warning[1], int(warning[2]), warning[3]))
        elif line.strip():
            sys.exit(f"This line of swift-format has an unknown form: {line}")
    return found


def warnings(folder):
    done = subprocess.run(
        ["docker", "run", "--rm", "--network", "none", "-v", f"{folder}:/src:ro", IMAGE,
         "swift-format", "lint", "--configuration", f"/src/{CONFIG}", "--recursive", *(f"/src/{path}" for path in PATHS)],
        capture_output=True, text=True)
    if done.returncode:
        lines = (done.stdout + done.stderr).splitlines()
        sys.exit("swift-format could not finish:\n" + "\n".join([x for x in lines if ": warning: " not in x][-20:]))
    return read(done.stdout + done.stderr)


def older_lines(diff):
    """For each file that changed: its older name, and a function from a line to its older number, or None if it changed."""
    files, old, hunks, text = {}, None, None, 0
    for line in diff.split("\n"):
        if text and line[:1] in ("+", "-"):  # The changed lines themselves, whatever they look like.
            text -= 1
        elif line.startswith("rename from "):
            old = line[12:]
        elif line.startswith("rename to "):  # Without changed lines, nothing more follows.
            files[line[10:]] = (old, [])
        elif line.startswith("--- "):
            old = line[4:].rstrip("\t").partition("/")[2]
        elif line.startswith("+++ "):
            hunks = []
            files[line[4:].rstrip("\t").partition("/")[2]] = (old, hunks)
        elif line.startswith("@@ "):
            start, count, new_start, new_count = (int(n) if n else 1 for n in HUNK.match(line).groups())
            # An empty side names the line before it.
            hunks.append((new_start + (new_count == 0), new_count, count))
            text = count + new_count

    def place(path, line):
        if path not in files:
            return path, line
        name, changes = files[path]
        shift = 0
        for start, added, removed in changes:
            if line < start:
                break
            if line < start + added:
                return None
            shift += removed - added
        return name, line + shift
    return place


def new_ones(before, current, place):
    allowed, added = Counter(before), []
    for path, line, message in current:
        older = place(path, line)
        if older and allowed[(*older, message)]:
            allowed[(*older, message)] -= 1
        else:
            added.append(f"{path}:{line}: {message}")
    return added


def main():
    here = Path.cwd()
    old = sys.argv[1]
    rows = git("ls-files", "-z", "--stage", "--", *PATHS, CONFIG) + git("ls-tree", "-r", "-z", old, "--", *PATHS)
    for row in rows.split("\0")[:-1]:
        about, name = row.split("\t", 1)
        if about.startswith("120000"):
            sys.exit("Links are not allowed among the Swift files.")
        if re.search(r'["\\\x00-\x1f\x7f]', name):  # Git writes such a name differently from swift-format.
            sys.exit(f"This name cannot be compared, please choose another one: {name!r}")
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp).resolve()
        # Not "git archive": an export-ignore in .gitattributes would leave files out.
        index = dict(os.environ, GIT_INDEX_FILE=f"{tmp}.index")
        try:
            git("read-tree", old, env=index)
            git("checkout-index", "--all", f"--prefix={folder}/", env=index)
        finally:
            Path(index["GIT_INDEX_FILE"]).unlink(missing_ok=True)
        (folder / CONFIG).write_bytes((here / CONFIG).read_bytes())
        folder.chmod(0o755)
        # By itself, so that its progress is not mixed with the warnings.
        if subprocess.run(["docker", "pull", "-q", IMAGE], stdout=subprocess.DEVNULL).returncode:
            sys.exit("The image with swift-format could not be loaded.")
        before = warnings(folder)
    current = warnings(here)
    # Every file as text, whatever .gitattributes says. Renamed files keep their older warnings. Names with "a/" and "b/" in front, whatever the settings say.
    place = older_lines(git("diff", "-U0", "-M", "--text", "--no-color", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/", old, "--", *PATHS))
    added = new_ones(before, current, place)
    print(f"{len(added)} new format warnings, {len(current) - len(added)} older ones.")
    print("\n".join(added))
    return bool(added)


if __name__ == "__main__":
    sys.exit(main())
