# Worktrees

Adby manages one Git worktree per feature branch. The folder name always
matches the branch, so the directory itself documents which requirement it
carries; starting the next requirement creates a fresh worktree instead of
re-checking out inside an existing one.

## Layout

Worktrees live under one managed root:

```
~/AdbyWorktrees/<repo>-<hash8>/<branch-slug>
```

- `<repo>-<hash8>`: repository folder name plus the last 8 hex digits of an
  FNV-1a 64 hash over the primary checkout's canonical path, keeping two
  same-named repositories apart.
- `<branch-slug>`: lowercased branch name; letters, digits, `-` and `_` are
  kept, every other character folds into a single `-`, edges are trimmed,
  empty becomes `worktree`, capped at 64 characters.

Set `ADBY_WORKTREES_ROOT` before launching Adby to relocate the root; the
shell helpers read the same variable.

Adby and the shell helpers compute identical paths, so a worktree created in
either place appears in both. The app refreshes its worktree list every few
seconds, so a folder created from the terminal shows up in the worktree
switcher without pressing Refresh.

## Shell helpers

`examples/adby-worktree.zsh` provides the workflow in the terminal. Source it
from `~/.zshrc`:

```zsh
source "$HOME/path/to/AndroidDebugWorkbench/examples/adby-worktree.zsh"
```

| Command | Purpose |
| --- | --- |
| `wtn <branch> [base]` | Create a worktree for a new branch: fetch with prune, pick the newest remote release branch as the base (falls back to `origin/HEAD`, then `HEAD`), copy ignored top-level local files (≤ 1 MB, the same list the app offers), then `cd` into it. |
| `wtc [name]` | `cd` into an existing worktree, matched by branch, folder or path. |
| `wtr [name]` | Remove a worktree. Refuses dirty checkouts and the main checkout; defaults to the current directory's worktree and steps back to the main checkout. |
| `wtl` | List worktrees. |

Example cycle for a requirement:

```zsh
wtn feature/business_B          # newest release base, fresh folder, cd in
# develop, build, test …
git push -u origin feature/business_B
wtr                             # done: clean folder removed, branch kept
```

## Branch policy

Removing a worktree never deletes its branch. A merged branch can still be
found in `git branch --list` and deleted deliberately, one at a time or in a
later cleanup pass. The same rule holds in the app's **Manage Worktrees…**
and in `wtr`.

## In the app

- **New Worktree** (default ⌘⇧N, customizable in Keyboard Shortcuts…) opens
  the creation sheet. It fetches remote refs in the background, preselects
  the newest remote release branch as the base, and remembers the last
  branch-name prefix (for example `feature/`) so the next sheet starts
  pre-filled.
- If the fetch fails (offline, no permission), the sheet still works from
  local refs and shows a warning with the fetch error.
- A repository without a configured remote fetches nothing and stays silent.

## Removing and pruning

- `wtr` and the app's Remove Worktree both refuse a worktree with local
  changes; commit or discard first.
- Records whose folders were deleted outside Git are cleaned by
  **Prune Worktrees…** (`git worktree prune`), which never touches
  checkouts or branches.
