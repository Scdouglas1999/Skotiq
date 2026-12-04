"""Start every session from an up-to-date main.

    python3 scripts/agent_start_check.py          # plain text, exit 1 when action is needed
    python3 scripts/agent_start_check.py --hook   # SessionStart hook JSON, always exit 0

Fetches origin/main (10 s budget; on failure the check runs against the last
fetched origin/main and says so), then judges the current directory's checkout:

a. main behind, nothing ahead, clean       fast-forwards it
b. main behind, dirty or ahead             warn: bring main up to date first
c. primary checkout not on main            warn: unless the user named the branch,
                                           do not build on it
d. linked worktree, nothing ahead, behind  finished or stale: start from origin/main
e. linked worktree, ahead and behind       informational: merge or rebase main first
f. up to date                              quiet in hook mode, one line in plain mode
"""

import json
import subprocess
import sys

FETCH_TIMEOUT = 10


def git(*args, timeout=30):
    """Stdout of `git args` in the current directory, or None on any failure."""
    try:
        out = subprocess.run(
            ["git", *args],
            capture_output=True,
            text=True,
            timeout=timeout,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if out.returncode != 0:
        return None
    return out.stdout.strip()


def fetch_origin_main():
    """True when `git fetch origin main` inside the time budget succeeds."""
    try:
        out = subprocess.run(
            ["git", "fetch", "--quiet", "origin", "main"],
            capture_output=True,
            timeout=FETCH_TIMEOUT,
        )
    except (OSError, subprocess.TimeoutExpired):
        return False
    return out.returncode == 0


def gather():
    """The facts the cases judge, or None when this is not a git checkout."""
    inside = git("rev-parse", "--is-inside-work-tree")
    if inside != "true":
        return None
    branch = git("rev-parse", "--abbrev-ref", "HEAD")
    git_dir = git("rev-parse", "--git-dir")
    common = git("rev-parse", "--git-common-dir")
    status = git("status", "--porcelain", "--untracked-files=no")
    counts = git("rev-list", "--left-right", "--count", "HEAD...origin/main")
    ahead = behind = None
    if counts:
        parts = counts.split()
        if len(parts) == 2:
            ahead, behind = int(parts[0]), int(parts[1])
    return {
        "branch": branch,  # "HEAD" when detached
        "detached": branch == "HEAD",
        "linked": git_dir is not None and common is not None and git_dir != common,
        "dirty": bool(status),
        "ahead": ahead,
        "behind": behind,
    }


def judge(facts):
    """(case, message) for the gathered facts; case "f" is the quiet up-to-date
    outcome. Case a fast-forwards main before wording its message."""
    branch = facts["branch"]
    ahead, behind = facts["ahead"], facts["behind"]
    label = "a detached HEAD" if facts["detached"] else f"`{branch}`"
    if ahead is None or behind is None:
        return "f", None

    if branch == "main" and not facts["linked"] and behind > 0:
        if ahead == 0 and not facts["dirty"]:
            if git("merge", "--ff-only", "origin/main") is not None:
                return "a", f"Fast-forwarded main by {behind} commits to origin/main."
            return "b", (
                "main is behind origin/main and could not be fast-forwarded. "
                "Bring main up to date before starting work on it."
            )
        bits = []
        if ahead > 0:
            bits.append(f"{ahead} ahead")
        if facts["dirty"]:
            bits.append("uncommitted changes")
        detail = f" ({', '.join(bits)})" if bits else ""
        return "b", (
            f"main is {behind} commits behind origin/main{detail}. "
            "Bring main up to date before starting work on it."
        )

    if branch == "main" and not facts["linked"]:
        return "f", None

    if not facts["linked"]:
        relation = (
            f"{behind} commits behind origin/main"
            if behind > 0
            else "not behind origin/main"
        )
        return "c", (
            f"The primary checkout is on {label}, {relation}. "
            f"Unless the user named {label}, do not build on it: the primary checkout "
            "stays on main and new work goes in a worktree from origin/main "
            "(`git worktree add .worktrees/<name> -b <name> origin/main`)."
        )

    if behind > 0 and ahead == 0:
        return "d", (
            f"{label} has nothing that is not already on main and is {behind} commits "
            "behind: it is finished or stale. Start from origin/main unless the user "
            "named this branch."
        )
    if behind > 0 and ahead > 0:
        return "e", (
            f"{label} is {behind} commits behind origin/main; merge or rebase main "
            "before building on it unless the user wants the branch as-is."
        )
    return "f", None


def main(argv):
    hook = "--hook" in argv
    try:
        note = None
        if not fetch_origin_main():
            note = (
                "Could not fetch origin/main within 10s; "
                "checking against the last fetched origin/main."
            )
        facts = gather()
        case, message = ("f", None) if facts is None else judge(facts)
        lines = [line for line in (note, message) if line]
        if hook:
            if lines:
                print(json.dumps({
                    "hookSpecificOutput": {
                        "hookEventName": "SessionStart",
                        "additionalContext": "\n".join(lines),
                    }
                }))
            return 0
        if not lines and facts is not None and facts["ahead"] is not None:
            label = "a detached HEAD" if facts["detached"] else f"`{facts['branch']}`"
            lines = [f"On {label}, up to date with origin/main."]
        for line in lines:
            print(line)
        return 1 if case in ("b", "c", "d") else 0
    except Exception as exc:  # never block a session, whatever went wrong
        if hook:
            return 0
        print(f"agent_start_check: {exc}")
        return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
