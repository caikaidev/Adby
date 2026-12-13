# Adby worktree helpers for zsh.
#
# Source once from ~/.zshrc:
#   source "$HOME/path/to/AndroidDebugWorkbench/examples/adby-worktree.zsh"
#
# Commands:
#   wtn <branch> [base]   New worktree: fetch, pick the newest remote release
#                         branch as the base, create under Adby's managed
#                         root, copy ignored local files, then cd into it.
#   wtc [name]            cd into an existing worktree (branch or folder name).
#   wtr [name]            Remove a worktree. Refuses dirty checkouts; the
#                         branch is always kept. Defaults to the cwd's worktree.
#   wtl                   List worktrees.
#
# Folders use the same managed root and naming rule as the Adby app, so
# worktrees created here show up in Adby's worktree switcher and vice versa.

_adby_managed_root() {
  print -r -- "${ADBY_WORKTREES_ROOT:-$HOME/AdbyWorktrees}"
}

# Symlink-resolved absolute path, like Adby's canonical(_:).
_adby_canon() {
  perl -MCwd=abs_path -e 'print abs_path($ARGV[0])' "$1" 2>/dev/null
}

# Main checkout root of the repository containing the cwd, symlinks resolved.
# Linked worktrees must resolve to the primary checkout so the proposed
# folder name matches what Adby would create for the same branch.
_adby_main_checkout() {
  emulate -L zsh
  local top common main
  top=$(git rev-parse --show-toplevel 2>/dev/null) || return 1
  common=$(git rev-parse --git-common-dir 2>/dev/null) || return 1
  [[ $common == /* ]] || common="$top/$common"
  main=${common%/.git}
  main=${main%/.git}
  [[ -n $main && -d $main ]] || return 1
  local canon=$(_adby_canon "$main")
  print -r -- "${canon:-$main}"
}

# Last 8 hex digits of FNV-1a 64 over the canonical path bytes; identical to
# Adby's GitWorktrees.stableHash, computed with core BigInt so no 64-bit
# multiplication precision is lost.
_adby_hash8() {
  perl -MMath::BigInt -e '
    my $h = Math::BigInt->from_hex("0xcbf29ce484222325");
    my $m = Math::BigInt->from_hex("0x100000001b3");
    my $mask = Math::BigInt->from_hex("0xFFFFFFFFFFFFFFFF");
    for my $b (unpack("C*", $ARGV[0])) { $h->bxor($b); $h->bmul($m); $h->band($mask); }
    my $hex = lc($h->to_hex);
    print substr($hex, -8), "\n";
  ' "$1"
}

# Lowercased slug keeping letters, digits, "-" and "_"; other characters fold
# into one "-", edges are trimmed, empty becomes "worktree"; capped at 64
# characters. Identical to Adby's GitWorktrees.branchSlug.
_adby_slug() {
  perl -Mutf8 -CSD -e '
    use feature qw(fc);
    my $out = "";
    for my $ch (split //, fc($ARGV[0])) {
        if ($ch =~ /[\p{L}\p{N}_-]/) { $out .= $ch }
        elsif ($out !~ /-$/) { $out .= "-" }
    }
    $out =~ s/^[-_]+//; $out =~ s/[-_]+$//;
    $out = "worktree" if $out eq "";
    print substr($out, 0, 64), "\n";
  ' "$1"
}

# <managed-root>/<repo>-<hash8>/<branch-slug>, the path Adby proposes.
_adby_proposed() {
  emulate -L zsh
  local main=$1 branch=$2
  local name=${main:t}
  print -r -- "$(_adby_managed_root)/$name-$(_adby_hash8 "$main")/$(_adby_slug "$branch")"
}

# Newest remote release branch: strict refs/remotes/<remote>/release/<version>
# first, then any remote branch whose name mentions release, both sorted with
# Git's version-aware refname order.
_adby_latest_release() {
  emulate -L zsh
  local main=$1 found
  found=$(git -C "$main" for-each-ref --sort=-version:refname \
    --format='%(refname:short)' 'refs/remotes/*/release/*' | head -n 1)
  [[ -n $found ]] || found=$(git -C "$main" for-each-ref --sort=-version:refname \
    --format='%(refname:short)' 'refs/remotes/*release*' | head -n 1)
  print -r -- "$found"
}

# Resolve a worktree by branch name, folder name or path. Prints the path.
_adby_find_worktree() {
  emulate -L zsh
  local main=$1 needle=$2
  if [[ -d $needle ]]; then
    local canon=$(_adby_canon "$needle")
    [[ -n $canon ]] && print -r -- "$canon" && return 0
  fi
  local list line wt_path="" branch=""
  list=$(git -C "$main" worktree list --porcelain) || return 1
  local -a matched=()
  for line in ${(f)list}; do
    if [[ $line == worktree\ * ]]; then
      (( ${#matched[@]} )) && break
      wt_path=${line#worktree }
      branch=""
      # Folder names work even for detached-HEAD worktrees without a branch.
      [[ ${wt_path:t} == "$needle" ]] && matched=("$wt_path")
    elif [[ $line == branch\ * ]]; then
      branch=${line#branch refs/heads/}
      [[ "$branch" == "$needle" ]] && matched=("$wt_path")
    fi
  done
  (( ${#matched[@]} )) || return 1
  print -r -- "$matched[1]"
}

# Copy ignored top-level regular files (<= 1 MB) from the main checkout, the
# same list Adby's New Worktree sheet offers. Never overwrites.
_adby_copy_ignored() {
  emulate -L zsh
  setopt null_glob
  local src=$1 dst=$2 entry name size
  for entry in "$src"/*(ND.); do
    name=${entry:t}
    [[ $name == .git ]] && continue
    [[ $name == .* && $name != .adby.json ]] && continue
    size=$(stat -f %z "$entry" 2>/dev/null) || size=$(stat -c %s "$entry" 2>/dev/null) || continue
    (( size <= 1048576 )) || continue
    git -C "$src" check-ignore -q -- "$name" 2>/dev/null || continue
    [[ -e "$dst/$name" ]] && continue
    cp "$entry" "$dst/$name" 2>/dev/null
  done
}

wtn() {
  emulate -L zsh
  if [[ $# -lt 1 || $1 == -h || $1 == --help ]]; then
    print "usage: wtn <branch> [base]"
    return 0
  fi
  local branch=$1
  local main
  main=$(_adby_main_checkout) || { print -u2 "wtn: not inside a Git repository"; return 1 }

  GIT_TERMINAL_PROMPT=0 git -C "$main" fetch --prune --quiet 2>/dev/null \
    || print -u2 "wtn: git fetch failed; using local refs only"

  local base=${2:-}
  if [[ -z $base ]]; then
    base=$(_adby_latest_release "$main")
    [[ -n $base ]] || base=$(git -C "$main" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null)
    [[ -n $base ]] || base=HEAD
  fi

  # --branch prints the normalized name to stdout; only the exit code matters.
  git -C "$main" check-ref-format --branch "$branch" >/dev/null 2>&1 \
    || { print -u2 "wtn: invalid branch name: $branch"; return 1 }
  git -C "$main" show-ref --verify --quiet "refs/heads/$branch" \
    && { print -u2 "wtn: branch already exists: $branch"; return 1 }
  git -C "$main" rev-parse --verify --quiet "${base}^{commit}" >/dev/null \
    || { print -u2 "wtn: base not found: $base"; return 1 }

  local dest
  dest=$(_adby_proposed "$main" "$branch")
  [[ ! -e $dest ]] || { print -u2 "wtn: folder already exists: $dest"; return 1 }

  mkdir -p -- "${dest:h}" || return 1
  git -C "$main" worktree add -b "$branch" "$dest" "$base" || return 1
  _adby_copy_ignored "$main" "$dest"

  print "worktree ready"
  print "  branch: $branch"
  print "  base:   $base"
  print "  path:   $dest"
  cd -- "$dest"
}

wtc() {
  emulate -L zsh
  local main
  main=$(_adby_main_checkout) || { print -u2 "wtc: not inside a Git repository"; return 1 }
  local target=${1:-}
  if [[ -z $target ]]; then
    target=$(git rev-parse --show-toplevel 2>/dev/null)
    [[ -n $target ]] || { print -u2 "wtc: nothing to switch to"; return 1 }
  fi
  local wt_path
  wt_path=$(_adby_find_worktree "$main" "$target") \
    || { print -u2 "wtc: no worktree matches: $target"; return 1 }
  cd -- "$wt_path"
}

wtr() {
  emulate -L zsh
  if [[ $1 == -h || $1 == --help ]]; then
    print "usage: wtr [branch|folder|path]   (defaults to the cwd's worktree)"
    return 0
  fi
  local main
  main=$(_adby_main_checkout) || { print -u2 "wtr: not inside a Git repository"; return 1 }
  local needle=${1:-$(git rev-parse --show-toplevel 2>/dev/null)}
  [[ -n $needle ]] || { print -u2 "wtr: nothing to remove"; return 1 }
  local wt_path
  wt_path=$(_adby_find_worktree "$main" "$needle") \
    || { print -u2 "wtr: no worktree matches: $needle"; return 1 }
  local canon=$(_adby_canon "$wt_path"); wt_path=${canon:-$wt_path}
  [[ $wt_path != "$main" ]] || { print -u2 "wtr: the main checkout cannot be removed"; return 1 }
  local root canon_root
  root=$(_adby_managed_root)
  canon_root=$(_adby_canon "$root"); root=${canon_root:-$root}
  [[ $wt_path == "$root"/* ]] || { print -u2 "wtr: only worktrees under $root can be removed here"; return 1 }
  [[ -z "$(git -C "$wt_path" status --porcelain 2>/dev/null)" ]] \
    || { print -u2 "wtr: $wt_path has local changes; commit or discard them first"; return 1 }
  # Resolve the shell's directory before the remove; the comparison needs the
  # same symlink-free form as wt_path (/tmp vs /private/tmp on macOS).
  local cwd_norm=$(_adby_canon "$PWD"); [[ -z $cwd_norm ]] && cwd_norm=$PWD
  git -C "$main" worktree remove "$wt_path" || return 1
  # Removing the folder under the shell's feet would leave a dead cwd.
  if [[ $cwd_norm == "$wt_path" || $cwd_norm == "$wt_path"/* ]]; then
    cd -- "$main"
  fi
  print "removed $wt_path"
  print "the branch is kept; delete it yourself once it is merged"
}

wtl() {
  emulate -L zsh
  local main
  main=$(_adby_main_checkout) || { print -u2 "wtl: not inside a Git repository"; return 1 }
  git -C "$main" worktree list
}
