#!/bin/bash
# Live acceptance A–N for the drive layer (see docs/terminal-drive.md §7).
# Runs against an isolated HOME and a debug build, so a running Adby instance
# and its socket are never touched. Usage: ./drive-acceptance.sh
set -u
ROOT=/tmp/adby-accept
REPO=$(cd "$(dirname "$0")" && pwd)
BIN_SRC="$REPO/.build/debug/Adby"
# A distinct process name gives the acceptance app its own UserDefaults domain,
# so it can never overwrite the real app's project or layout.
BIN="$ROOT/AdbyAcceptance"
PASS=0; FAIL=0

say() { printf '%s\n' "$*"; }
ok() { PASS=$((PASS+1)); say "PASS  $*"; }
bad() { FAIL=$((FAIL+1)); say "FAIL  $*"; }
jget() { python3 -c "import json,sys;d=json.load(open('$1'));print($2)" 2>/dev/null; }

[ -x "$BIN_SRC" ] || { echo "missing $BIN_SRC"; exit 1; }
pkill -f "adby-accept/AdbyAcceptance" 2>/dev/null
sleep 0.5
rm -rf "$ROOT"; mkdir -p "$ROOT/home" "$ROOT/proj/app" "$ROOT/nogit" "$ROOT/vanished"
cp "$BIN_SRC" "$BIN"
# A bare binary finds its SwiftPM resource bundles next to the executable.
for resource in "$(dirname "$BIN_SRC")"/Adby_*.bundle; do
  [ -d "$resource" ] && cp -R "$resource" "$ROOT/"
done
export HOME="$ROOT/home"
export CFFIXED_USER_HOME="$ROOT/home"
unset XDG_CONFIG_HOME

git -C "$ROOT/proj" init -q
git -C "$ROOT/proj" -c user.email=a@b.c -c user.name=a commit --allow-empty -qm init
SOCK="$HOME/Library/Application Support/Adby/drive.v1.sock"
# The bare binary's UserDefaults domain is its process name, and a macOS user
# session shares one cfprefsd, so snapshot the real domains and fail loudly if
# anything leaks into them.
defaults export Adby "$ROOT/prefs-Adby.plist" 2>/dev/null || true
defaults export local.adby "$ROOT/prefs-local.adby.plist" 2>/dev/null || true

"$BIN" >"$ROOT/app.log" 2>&1 &
APP_PID=$!
for _ in $(seq 1 150); do [ -S "$SOCK" ] && break; sleep 0.1; done
[ -S "$SOCK" ] || { bad "server socket never appeared"; cat "$ROOT/app.log"; exit 1; }
say "app pid $APP_PID, socket ready"

# --- A: open on Changes -------------------------------------------------
out=$("$BIN" open "$ROOT/proj" --page changes --json 2>"$ROOT/err"); code=$?
printf '%s' "$out" >"$ROOT/a.json"
# Changes opens beside the terminal (split) when the window is wide enough,
# and as the exclusive diff otherwise; both mean the request was applied.
A_APPLIED=$(jget "$ROOT/a.json" "d['result']['pageApplied']")
if [ $code -eq 0 ] && { [ "$A_APPLIED" = changes ] || [ "$A_APPLIED" = split ]; }; then
  ok "A open --page changes (exit 0, pageApplied $A_APPLIED)"
else bad "A exit=$code out=$out err=$(cat "$ROOT/err")"; fi

# --- B: new tab, cwd, command ------------------------------------------
out=$("$BIN" open "$ROOT/proj" --tab new --cwd "$ROOT/proj/app" --command "sleep 120" --json 2>"$ROOT/err"); code=$?
printf '%s' "$out" >"$ROOT/b.json"
B_PID=$(jget "$ROOT/b.json" "d['result']['tab']['pid']")
if [ $code -eq 0 ] && [ "$(jget "$ROOT/b.json" "d['result']['tab']['state']")" = running ] && [ "$B_PID" != None ]; then
  ok "B new tab running (pid $B_PID)"
else bad "B exit=$code out=$out err=$(cat "$ROOT/err")"; fi

# --- C: same request id returns the first result ------------------------
"$BIN" open "$ROOT/proj" --tab new --command "sleep 60" --id c-retry --json >"$ROOT/c1.json" 2>/dev/null
C1_PID=$(jget "$ROOT/c1.json" "d['result']['tab']['pid']")
C1_TABS=$(jget "$ROOT/c1.json" "d['result']['openTabs']")
"$BIN" open "$ROOT/proj" --tab new --command "sleep 60" --id c-retry --json >"$ROOT/c2.json" 2>/dev/null
C2_PID=$(jget "$ROOT/c2.json" "d['result']['tab']['pid']")
C2_TABS=$(jget "$ROOT/c2.json" "d['result']['openTabs']")
if [ "$C1_PID" = "$C2_PID" ] && [ "$C1_TABS" = "$C2_TABS" ] && [ "$C1_PID" != None ]; then
  ok "C retry with same id is idempotent (pid $C1_PID, tabs $C1_TABS)"
else bad "C pid $C1_PID vs $C2_PID, tabs $C1_TABS vs $C2_TABS"; fi

# --- G: bad page --------------------------------------------------------
"$BIN" open "$ROOT/proj" --page sideways >/dev/null 2>&1; code=$?
[ $code -eq 3 ] && ok "G bad page exits 3" || bad "G exit=$code"

# --- E: missing path ----------------------------------------------------
"$BIN" open /nope-adby >/dev/null 2>&1; code=$?
out=$("$BIN" open "$ROOT/proj" --page changes --json 2>/dev/null)
if [ $code -eq 4 ] && printf '%s' "$out" | python3 -c "import json,sys;d=json.load(sys.stdin);sys.exit(0 if d['result']['project'].endswith('/proj') else 1)"; then
  ok "E missing path exits 4 and project is unchanged"
else bad "E exit=$code"; fi

# --- L: command exit status (before the limit is used up) ---------------
out=$("$BIN" open "$ROOT/proj" --tab new --command "sh -c 'exit 7'" --wait exit --json 2>"$ROOT/err"); code=$?
printf '%s' "$out" >"$ROOT/l.json"
if [ $code -eq 0 ] && [ "$(jget "$ROOT/l.json" "d['result']['commandExitCode']")" = 7 ] \
   && [ "$(jget "$ROOT/l.json" "d['result']['tab']['state']")" = exited ]; then
  ok "L --wait exit reports commandExitCode 7 and keeps the tab"
else bad "L exit=$code out=$out err=$(cat "$ROOT/err")"; fi
"$BIN" open "$ROOT/proj" --tab reuse --command "true" --wait exit >/dev/null 2>&1; code=$?
[ $code -eq 3 ] && ok "L --wait exit with --tab reuse is rejected (3)" || bad "L reuse exit=$code"

# --- M: inspect without waiting for capture -----------------------------
out=$("$BIN" open "$ROOT/proj" --page inspect --json 2>"$ROOT/err"); code=$?
printf '%s' "$out" >"$ROOT/m.json"
if [ $code -eq 0 ] && [ "$(jget "$ROOT/m.json" "d['result']['pageApplied']")" = inspect ]; then
  ok "M inspect page opens without waiting for capture"
else bad "M exit=$code out=$out err=$(cat "$ROOT/err")"; fi
out=$("$BIN" open "$ROOT/proj" --page inspect --wait capture --json 2>"$ROOT/err"); code=$?
printf '%s' "$out" >"$ROOT/m2.json"
if [ $code -eq 0 ] && [ "$(jget "$ROOT/m2.json" "'capture' in d['result']")" = True ]; then
  ok "M --wait capture reports capture.ok=$(jget "$ROOT/m2.json" "d['result']['capture']['ok']")"
else bad "M capture exit=$code out=$out err=$(cat "$ROOT/err")"; fi

# --- routes: logcat and mirror -----------------------------------------
out=$("$BIN" open "$ROOT/proj" --page logcat --json 2>"$ROOT/err"); code=$?
printf '%s' "$out" >"$ROOT/logcat.json"
if [ $code -eq 0 ] && [ "$(jget "$ROOT/logcat.json" "d['result']['pageApplied']")" = logcat ]; then
  ok "route logcat opens"
else bad "route logcat exit=$code out=$out err=$(cat "$ROOT/err")"; fi
out=$("$BIN" open "$ROOT/proj" --page mirror --json 2>"$ROOT/err"); code=$?
printf '%s' "$out" >"$ROOT/mirror.json"
if [ $code -eq 0 ] && [ "$(jget "$ROOT/mirror.json" "d['result']['pageApplied']")" = mirror ]; then
  ok "route mirror opens"
else bad "route mirror exit=$code out=$out err=$(cat "$ROOT/err")"; fi

# --- symlinked executable (the documented install step) -----------------
mkdir -p "$ROOT/bin"
ln -sf "$BIN" "$ROOT/bin/adby"
"$ROOT/bin/adby" version >/dev/null 2>&1; code=$?
out=$("$ROOT/bin/adby" open "$ROOT/proj" --page changes --json 2>"$ROOT/err")
if [ $code -eq 0 ] && printf '%s' "$out" | grep -q '"ok":true'; then
  ok "symlinked adby works"
else bad "symlink exit=$code out=$out err=$(cat "$ROOT/err")"; fi

# --- F: terminal limit --------------------------------------------------
tabs=$("$BIN" open "$ROOT/proj" --json 2>/dev/null | python3 -c "import json,sys;print(json.load(sys.stdin)['result']['openTabs'])")
while [ "$tabs" -lt 4 ]; do
  "$BIN" open "$ROOT/proj" --tab new --json >/dev/null 2>&1
  tabs=$("$BIN" open "$ROOT/proj" --json 2>/dev/null | python3 -c "import json,sys;print(json.load(sys.stdin)['result']['openTabs'])")
done
"$BIN" open "$ROOT/proj" --tab new >/dev/null 2>&1; code=$?
[ $code -eq 8 ] && ok "F terminal limit exits 8 at $tabs tabs" || bad "F exit=$code with $tabs tabs"

# --- H: non-Git project -------------------------------------------------
out=$("$BIN" open "$ROOT/nogit" --json 2>/dev/null); code=$?
printf '%s' "$out" >"$ROOT/h.json"
if [ $code -eq 0 ] && [ "$(jget "$ROOT/h.json" "d['result']['warning']")" = needsGit ] \
   && [ "$(jget "$ROOT/h.json" "d['result']['terminals']")" = False ]; then
  ok "H non-Git read-only open succeeds with warning needsGit"
else bad "H exit=$code out=$out"; fi
"$BIN" open "$ROOT/nogit" --tab new >/dev/null 2>&1; code=$?
[ $code -eq 4 ] && ok "H non-Git tab request exits 4" || bad "H tab exit=$code"

# --- N: dead alias ------------------------------------------------------
"$BIN" bind dead "$ROOT/vanished" >/dev/null 2>&1 || bad "N bind failed"
rm -rf "$ROOT/vanished"
"$BIN" open dead >/dev/null 2>&1; code=$?
LIST=$("$BIN" list --json 2>/dev/null)
if [ $code -eq 4 ] && printf '%s' "$LIST" | python3 -c "import json,sys;d=json.load(sys.stdin);e=[a for a in d['aliases'] if a['alias']=='dead'][0];sys.exit(0 if e['exists'] is False else 1)"; then
  ok "N dead alias exits 4 and list shows exists=false"
else bad "N exit=$code list=$LIST"; fi
"$BIN" unbind dead >/dev/null 2>&1

# --- D: CLI launches the app -------------------------------------------
kill "$APP_PID" 2>/dev/null
for _ in $(seq 1 100); do [ ! -S "$SOCK" ] && break; sleep 0.1; done
"$BIN" open "$ROOT/proj" --page changes --json >"$ROOT/d.json" 2>"$ROOT/err"; code=$?
D_APPLIED=$(jget "$ROOT/d.json" "d['result']['pageApplied']")
if [ $code -eq 0 ] && { [ "$D_APPLIED" = changes ] || [ "$D_APPLIED" = split ]; }; then
  ok "D CLI launched the app and applied the request (pageApplied $D_APPLIED)"
else bad "D exit=$code out=$(cat "$ROOT/d.json") err=$(cat "$ROOT/err")"; fi

# --- I/J: seam ----------------------------------------------------------
cd "$REPO"
if ! rg -q "SwiftTerm|LocalProcess" Sources --glob '!EmbeddedTerminal.swift' --glob '!HookProcess.swift'; then
  ok "I kernel symbols stay inside the seam"
else bad "I kernel symbols leaked"; fi
if ! rg -q "LocalProcessTerminalView|SwiftTerm|LocalProcess" Sources/Adby/Drive*.swift Sources/Adby/TerminalBackend.swift Sources/AdbyCore/Drive*.swift; then
  ok "J drive sources never name a concrete terminal view"
else bad "J drive sources reference the kernel"; fi

pkill -f "adby-accept/AdbyAcceptance" 2>/dev/null
defaults delete AdbyAcceptance >/dev/null 2>&1

# --- K: the real preferences were not touched --------------------------
if defaults read Adby 2>/dev/null | grep -q "adby-accept"; then
  bad "real Adby preferences were touched"
  if [ -s "$ROOT/prefs-Adby.plist" ]; then
    bad "snapshot kept at $ROOT/prefs-Adby.plist (import it after quitting Adby)"
  fi
else
  ok "K real Adby preferences untouched"
fi

say ""
say "RESULT: $PASS passed, $FAIL failed"
[ $FAIL -eq 0 ]
