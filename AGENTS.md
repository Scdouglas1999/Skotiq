# AGENTS.md — Skotiq

Persistent working instructions for agents in this repo.

## Where work starts

The primary checkout (`~/Documents/Nightshade2`) stays on `main`. Run
`python3 scripts/agent_start_check.py` at the start of a task and follow what
it says.

New work goes on a branch in a worktree from up-to-date `origin/main`:

    git worktree add .worktrees/<name> -b <name> origin/main

Never switch the primary checkout off `main` to start work. Do not build on
`release/*` or any branch behind main unless the user names it; releases are
tags (`vX.Y.Z`). When the work is merged, delete its branch and remove its
worktree.

## Before changing code

Read `.claude/skills/skotiq-dev/SKILL.md` first (Claude agents load it as the `skotiq-dev`
skill). It says which file owns each kind of fact, gives a recipe for each common change, lists
the owner's product rules, and says which checks prove a change. `melos run audit:architecture`
checks the structural rules and names where a change goes when it fails.

## Before pushing for CI or a release

Read [the CI failure patterns](docs/agents/ci-failure-patterns.md). A CI run takes about 1h45m, and it lists the mistakes that have repeatedly failed one on GitHub after passing locally: slow-runner races, UTC and wall-clock tests, Windows paths, the unpinned Rust toolchain, and audit baselines left unsynced.

## Codebase navigation

This project keeps a knowledge graph at `graphify-out/` (see also `CLAUDE.md`).
Use the graph for architecture and relationship questions when it is relevant
and current. Use targeted source reads and `rg` for exact symbols, literal
strings, and small edits; verify graph findings against source before changing code.

For broad "how do A and B relate" or "what calls/uses this" questions,
`graphify` can identify a useful starting set of files. Choose direct search
when the question is already narrow or the graph does not surface enough.

Commands (run from repo root; `graph.json` defaults to `graphify-out/graph.json`):

- `graphify query "<question>"` — BFS traversal for a question. Add `--budget N`
  to cap tokens, `--context <edge>` (e.g. `--context call`) to narrow.
- `graphify path "<A>" "<B>"` — shortest path / relationship between two nodes.
- `graphify explain "<concept>"` — focused plain-language explanation of a node + neighbors.
- `graphify affected "<X>"` — reverse traversal: what is impacted by X.
- Navigation: `graphify-out/wiki/index.md` for broad maps; `graphify-out/GRAPH_REPORT.md`
  only for full architecture review.

When the task includes graph maintenance, or changed relationships make a graph
you are actively using stale, refresh it with `graphify update .` (AST-only).
An absent or stale graph does not block ordinary source work. Do not rebuild
the graph for unrelated edits or documentation-only changes.

## PixInsight editing

For astronomical image editing in PixInsight, background/color troubleshooting, or edited-image delivery and AstroBin revisions, read [the PixInsight editing brief](docs/agents/pixinsight-editing.md). It links the accepted NGC 891 recipe, evaluation checks, and desktop execution guidance.
