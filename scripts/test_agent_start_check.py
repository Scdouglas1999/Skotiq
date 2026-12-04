"""agent_start_check.py judged against temp git repos with a bare origin.

Run as the other script tests run: `python3 -m pytest scripts/test_agent_start_check.py`
or `python3 -m unittest` from scripts/. Each test builds a bare "origin" and a
clone in a temp dir; the clone's main can be left behind by pushing more
commits from a second clone.
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

SCRIPT = Path(__file__).resolve().parent / "agent_start_check.py"

ENV = {
    **os.environ,
    "GIT_AUTHOR_NAME": "Test",
    "GIT_AUTHOR_EMAIL": "test@example.com",
    "GIT_COMMITTER_NAME": "Test",
    "GIT_COMMITTER_EMAIL": "test@example.com",
}


def git(repo, *args, check=True):
    out = subprocess.run(
        ["git", *args], cwd=repo, capture_output=True, text=True, env=ENV
    )
    if check and out.returncode != 0:
        raise AssertionError(f"git {' '.join(args)} in {repo}: {out.stderr}")
    return out


def commit_file(repo, name, text):
    (Path(repo) / name).write_text(text)
    git(repo, "add", name)
    git(repo, "commit", "-m", f"commit {name}")


def run_check(repo, *args):
    return subprocess.run(
        [sys.executable, str(SCRIPT), *args],
        cwd=repo, capture_output=True, text=True, env=ENV, timeout=60,
    )


class RepoPair:
    """A bare origin with main seeded, plus two clones: `seed` pushes extra
    commits to leave `clone` behind, `clone` is where the check runs."""

    def __init__(self, test):
        self.root = Path(tempfile.mkdtemp())
        test.addCleanup(shutil.rmtree, self.root, True)
        self.origin = self.root / "origin.git"
        git(self.root, "init", "--bare", "--initial-branch=main", str(self.origin))
        self.seed = self.root / "seed"
        git(self.root, "clone", str(self.origin), str(self.seed))
        commit_file(self.seed, "one.txt", "1\n")
        git(self.seed, "push", "-u", "origin", "main")
        self.clone = self.root / "clone"
        git(self.root, "clone", str(self.origin), str(self.clone))

    def advance_origin(self, n=2):
        for i in range(n):
            commit_file(self.seed, f"advance{i}.txt", f"{i}\n")
        git(self.seed, "push", "origin", "main", "--quiet")

    def head(self, repo):
        return git(repo, "rev-parse", "HEAD").stdout.strip()


class PlainCasesTest(unittest.TestCase):
    def test_a_fast_forwards_a_clean_main_that_is_only_behind(self):
        pair = RepoPair(self)
        pair.advance_origin(2)
        before = pair.head(pair.clone)
        out = run_check(pair.clone)
        self.assertEqual(out.returncode, 0, out.stderr + out.stdout)
        self.assertIn("Fast-forwarded main by 2 commits to origin/main.", out.stdout)
        self.assertNotEqual(pair.head(pair.clone), before)
        self.assertEqual(
            pair.head(pair.clone),
            git(pair.clone, "rev-parse", "origin/main").stdout.strip(),
        )

    def test_b_does_not_touch_a_dirty_main(self):
        pair = RepoPair(self)
        pair.advance_origin(2)
        before = pair.head(pair.clone)
        tracked = Path(pair.clone) / "one.txt"
        tracked.write_text("dirty\n")
        out = run_check(pair.clone)
        self.assertEqual(out.returncode, 1)
        self.assertIn("behind origin/main", out.stdout)
        self.assertEqual(pair.head(pair.clone), before)
        self.assertEqual(tracked.read_text(), "dirty\n")

    def test_b_warns_when_main_is_ahead_and_behind(self):
        pair = RepoPair(self)
        pair.advance_origin(2)
        commit_file(pair.clone, "local.txt", "mine\n")
        out = run_check(pair.clone)
        self.assertEqual(out.returncode, 1)
        self.assertIn("1 ahead", out.stdout)

    def test_c_primary_checkout_on_another_branch_exits_1(self):
        pair = RepoPair(self)
        git(pair.clone, "checkout", "-b", "feature-x", "--quiet")
        out = run_check(pair.clone)
        self.assertEqual(out.returncode, 1)
        self.assertIn("The primary checkout is on `feature-x`", out.stdout)
        self.assertIn("git worktree add", out.stdout)

    def test_d_linked_worktree_with_nothing_ahead_is_finished_or_stale(self):
        pair = RepoPair(self)
        wt = pair.root / "wt-done"
        git(pair.clone, "worktree", "add", str(wt), "-b", "done-branch", "--quiet")
        pair.advance_origin(2)
        out = run_check(wt)
        self.assertEqual(out.returncode, 1)
        self.assertIn("finished or stale", out.stdout)

    def test_e_linked_worktree_ahead_and_behind_is_informational(self):
        pair = RepoPair(self)
        wt = pair.root / "wt-wip"
        git(pair.clone, "worktree", "add", str(wt), "-b", "wip-branch", "--quiet")
        commit_file(wt, "wip.txt", "wip\n")
        pair.advance_origin(2)
        out = run_check(wt)
        self.assertEqual(out.returncode, 0)
        self.assertIn("merge or rebase main", out.stdout)

    def test_f_up_to_date_main_prints_one_line_and_exits_0(self):
        pair = RepoPair(self)
        out = run_check(pair.clone)
        self.assertEqual(out.returncode, 0, out.stderr + out.stdout)
        self.assertIn("up to date with origin/main", out.stdout)


class HookModeTest(unittest.TestCase):
    def test_hook_mode_emits_valid_json_and_exits_0(self):
        pair = RepoPair(self)
        git(pair.clone, "checkout", "-b", "feature-x", "--quiet")
        out = run_check(pair.clone, "--hook")
        self.assertEqual(out.returncode, 0, out.stderr)
        payload = json.loads(out.stdout)
        context = payload["hookSpecificOutput"]["additionalContext"]
        self.assertEqual(payload["hookSpecificOutput"]["hookEventName"], "SessionStart")
        self.assertIn("The primary checkout is on `feature-x`", context)

    def test_hook_mode_prints_nothing_when_up_to_date(self):
        pair = RepoPair(self)
        out = run_check(pair.clone, "--hook")
        self.assertEqual(out.returncode, 0)
        self.assertEqual(out.stdout.strip(), "")

    def test_hook_mode_exits_0_with_no_origin_remote(self):
        root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, root, True)
        repo = root / "lone"
        git(root, "init", "--initial-branch=main", str(repo))
        commit_file(repo, "one.txt", "1\n")
        out = run_check(repo, "--hook")
        self.assertEqual(out.returncode, 0, out.stderr)
        if out.stdout.strip():
            json.loads(out.stdout)  # still valid JSON when it does speak

    def test_hook_mode_exits_0_outside_a_git_repo(self):
        root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, root, True)
        out = run_check(root, "--hook")
        self.assertEqual(out.returncode, 0)


if __name__ == "__main__":
    unittest.main()
