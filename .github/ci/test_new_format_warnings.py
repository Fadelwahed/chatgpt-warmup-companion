#!/usr/bin/env python3
"""Tries new-format-warnings.py on small made-up changes. A pretend "docker" warns about every line with "bad" in it."""
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest

HERE = Path(os.environ.get("CHECKS", Path(__file__).resolve().parent))
FILE = "ui/Sources/A.swift"


PRETEND = """#!/usr/bin/env python3
import pathlib, sys
if sys.argv[1] == "pull":
    sys.exit()
folder = pathlib.Path(sys.argv[sys.argv.index("-v") + 1].split(":")[0])
for path in sorted((folder / "ui").rglob("*.swift")):
    for n, line in enumerate(path.read_text().splitlines(), 1):
        if "bad" in line:
            print(f"/src/{path.relative_to(folder)}:{n}:1: warning: [Rule] bad line", file=sys.stderr)
"""


class Changes(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.repo = Path(temporary.name).resolve() / "repo"
        self.repo.mkdir()
        docker = self.repo.parent / "docker"
        docker.write_text(PRETEND)
        docker.chmod(0o755)
        self.addCleanup(os.environ.__setitem__, "PATH", os.environ["PATH"])
        os.environ["PATH"] = f"{self.repo.parent}:{os.environ['PATH']}"
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(self.repo)
        self.git("init", "-q")
        for name in ("ui/Tests/T.swift", "ui/Package.swift", "ui/.swift-format", "ui/Sources/B.swift"):
            self.write(name, "one\ntwo\nthree\n")
        self.write(FILE, "one\nbad old\nthree\n  bad too\nfive\n")
        self.save()

    def write(self, name, text):
        path = self.repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def git(self, *words):
        subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid", *words], check=True, capture_output=True)

    def save(self):
        self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "-m", "x")

    def check(self, old="HEAD^1"):
        """What the script prints about new warnings, after this change was saved."""
        self.save()
        done = subprocess.run([sys.executable, "-B", str(HERE / "new-format-warnings.py"), old], capture_output=True, text=True)
        lines = [line.rsplit(": ", 1)[0] for line in done.stdout.splitlines()[1:] if line]
        self.assertEqual((done.returncode, done.stderr), (int(bool(lines)), ""))
        return lines

    def test_old_warnings_on_lines_that_only_moved(self):
        self.write(FILE, "zero\n-- a line that looks like a diff\n++ b/x\none\nbad old\n  bad too\nfive\nsix\n")
        self.assertEqual(self.check(), [])

    def test_a_corrected_warning_does_not_pay_for_a_new_one(self):
        self.write(FILE, "one\ngood\nthree\n  bad too\nfive\n")
        self.write("ui/Sources/B.swift", "one\ntwo\nthree\nbad old\n")
        self.assertEqual(self.check(), ["ui/Sources/B.swift:4"])

    def test_a_changed_line_loses_its_permission(self):
        self.write(FILE, "one\n    bad old\nthree\n  bad too\nfive\n")
        self.assertEqual(self.check(), [f"{FILE}:2"])

    def test_a_renamed_file_keeps_its_old_warnings(self):
        self.git("mv", FILE, "ui/Sources/C d.swift")
        self.assertEqual(self.check(), [])

    def test_a_file_that_was_renamed_and_edited(self):
        self.git("mv", FILE, "ui/Sources/C.swift")
        self.write("ui/Sources/C.swift", "zero\none\nbad old\nthree\n    bad too\nfive\n")
        self.assertEqual(self.check(), ["ui/Sources/C.swift:5"])

    def test_a_file_that_was_renamed_and_mostly_rewritten(self):
        self.write(FILE, "bad old\n" + "".join(f"line {n}\n" for n in range(40)))
        self.save()
        self.git("mv", FILE, "ui/Sources/C.swift")
        self.write("ui/Sources/C.swift", "bad old\n" + "".join(f"other {n * 7}\n" for n in range(40)))
        self.assertEqual(self.check(), ["ui/Sources/C.swift:1"])  # Git sees a new file. The safe side, and a known limit.

    def test_files_that_are_no_text(self):
        picture = self.repo / "ui/Sources/Resources/icon.png"
        picture.parent.mkdir()
        for step in (b"\x89PNG\r\n\xff\xfe\n@@ -1 +1 @@\n", b"\x89PNG\xff\n--- a/x\n", None):
            with self.subTest(step=step):
                picture.write_bytes(step) if step else picture.unlink()
                self.write("ui/Sources/B.swift", f"bad {step}\n")
                self.assertEqual(self.check(), ["ui/Sources/B.swift:1"])

    def test_a_carriage_return_inside_a_line(self):
        self.write("ui/Tests/T.swift", "bad old\n")
        self.save()
        (self.repo / "ui/Sources/B.swift").write_bytes(b"one\r@@ -1 +1 @@\ntwo\nthree\n")
        self.write("ui/Tests/T.swift", "  bad old\n")
        self.assertEqual(self.check(), ["ui/Tests/T.swift:1"])

    def test_attributes_hide_nothing(self):
        self.write(".gitattributes", f"{FILE} -diff export-ignore\n")
        self.save()
        self.write(FILE, "one\n    bad old\nthree\n  bad too\nfive\n")
        self.assertEqual(self.check(), [f"{FILE}:2"])

    def refused(self, words):
        self.save()
        done = subprocess.run([sys.executable, "-B", str(HERE / "new-format-warnings.py"), "HEAD^1"], capture_output=True, text=True)
        self.assertEqual((done.returncode, done.stdout), (1, ""))
        self.assertIn(words, done.stderr)

    def test_a_name_that_git_writes_in_another_way(self):
        for name in ('A"B', "A\\B", "A\tB"):
            with self.subTest(name=name):
                self.write(f"ui/Sources/{name}.swift", "bad\n")
                self.refused("This name cannot be compared")
                self.git("reset", "-q", "--hard", "HEAD^1")
        self.write("ui/Sources/فضل é.swift", "bad old\n")
        self.save()
        self.write("ui/Sources/فضل é.swift", "  bad old\n")
        self.assertEqual(self.check(), ["ui/Sources/فضل é.swift:1"])

    def test_a_new_file(self):
        self.write("ui/Sources/New.swift", "bad old\n")
        self.assertEqual(self.check(), ["ui/Sources/New.swift:1"])

    def test_an_earlier_commit_of_a_push(self):
        self.write("ui/Sources/B.swift", "bad\n")
        self.save()
        self.write("ui/Tests/T.swift", "other\n")
        self.assertEqual(self.check("HEAD~2"), ["ui/Sources/B.swift:1"])

    def test_links_are_refused(self):
        (self.repo / "ui/Sources/L.swift").symlink_to("/etc/passwd")
        self.refused("Links are not allowed among the Swift files.\n")

    def test_what_is_refused_today_can_be_removed(self):
        outside = self.repo.parent / "outside"
        outside.write_text("mine\n")
        self.write('ui/Sources/A"B.swift', "bad old\n")
        (self.repo / "ui/Sources/L.swift").symlink_to(outside)
        config = self.repo / "ui/.swift-format"
        config.unlink()
        config.symlink_to(outside)
        self.save()
        (self.repo / "ui/Sources/L.swift").unlink()
        config.unlink()
        config.write_text("new\n")
        self.git("mv", 'ui/Sources/A"B.swift', "ui/Sources/AB.swift")
        self.assertEqual(self.check(), ["ui/Sources/AB.swift:1"])  # Its old warning gives no permission.
        self.assertEqual(outside.read_text(), "mine\n")


class Output(unittest.TestCase):
    def test_lines_of_the_formatter(self):
        read = runpy.run_path(str(HERE / "new-format-warnings.py"))["read"]
        self.assertEqual(read("/src/ui/Sources/A b.swift:12:3: warning: [LineLength] line is too long\n"),
                         [("ui/Sources/A b.swift", 12, "[LineLength] line is too long")])
        self.assertEqual(read("\n"), [])
        for line in ("ui/A.swift:12:3: warning: [X] y", "/src/ui/A.swift: warning: y", "error: no such file",
                     "/src/ui/A.swift:12:3: error: [X] y",
                     "Warning: unexpected", "warning [Rule] bad line"):
            with self.subTest(line=line), self.assertRaisesRegex(SystemExit, "unknown form"):
                read(line)


if __name__ == "__main__":
    unittest.main()
