#!/usr/bin/env bash
# Regression tests for claude-pace statusline
# Usage: bash test.sh
# shellcheck disable=SC2016  # regex literals like '\$1\.23' intentionally use single quotes
set -euo pipefail

PASS=0 FAIL=0
strip_ansi() { perl -pe 's/\e\[[0-9;]*m//g'; }
TEST_TMP=$(mktemp -d)
# shellcheck disable=SC2329  # invoked indirectly via trap
cleanup_test_artifacts() {
  rm -rf "$TEST_TMP"
}
trap cleanup_test_artifacts EXIT

OUTPUT=""

output_line() {
  local line_num="$1"
  printf '%s\n' "$OUTPUT" | sed -n "${line_num}p"
}

assert_line_match() {
  local name="$1" line_num="$2" pattern="$3" expect_match="$4" actual matched
  actual=$(output_line "$line_num")
  if [[ "$actual" =~ $pattern ]]; then
    matched=1
  else
    matched=0
  fi
  if [[ "$matched" == "$expect_match" ]]; then
    PASS=$((PASS + 1))
    echo "  PASS: $name"
  else
    FAIL=$((FAIL + 1))
    echo "  FAIL: $name"
    if [[ "$expect_match" == "1" ]]; then
      echo "    expected pattern: $pattern"
      echo "    actual:           $actual"
    else
      echo "    unexpected pattern: $pattern"
      echo "    actual:             $actual"
    fi
  fi
}

assert_line() {
  assert_line_match "$1" "$2" "$3" 1
}

assert_line_not() {
  assert_line_match "$1" "$2" "$3" 0
}

# Pipe alignment check: | must be at same column on both lines
assert_aligned() {
  local name="$1"
  local col1 col2 l1 l2
  l1=$(output_line 1)
  l2=$(output_line 2)
  col1=${l1%%|*} col2=${l2%%|*}
  col1=${#col1} col2=${#col2}
  if [[ "$col1" == "$col2" ]]; then
    PASS=$((PASS + 1))
    echo "  PASS: $name (col $col1)"
  else
    FAIL=$((FAIL + 1))
    echo "  FAIL: $name (L1=$col1 L2=$col2)"
  fi
}

assert_missing_path() {
  local name="$1" path="$2"
  if [[ ! -e "$path" ]]; then
    PASS=$((PASS + 1))
    echo "  PASS: $name"
  else
    FAIL=$((FAIL + 1))
    echo "  FAIL: $name"
    echo "    path exists: $path"
  fi
}

assert_line_count() {
  local name="$1" expected="$2" actual
  actual=$(printf '%s\n' "$OUTPUT" | wc -l | tr -d ' ')
  if [[ "$actual" == "$expected" ]]; then
    PASS=$((PASS + 1))
    echo "  PASS: $name"
  else
    FAIL=$((FAIL + 1))
    echo "  FAIL: $name"
    echo "    expected line count: $expected"
    echo "    actual line count:   $actual"
  fi
}

NOW=$(date +%s)
# Auto-compact tracking keys off this env var; clear it so the host shell's
# value can't leak into the baseline tests (Test 29 sets it explicitly).
unset CLAUDE_CODE_AUTO_COMPACT_WINDOW CLAUDE_CONFIG_DIR
REPO_NAME=$(basename "$PWD")
CURRENT_BRANCH=$(git branch --show-current)
run() { echo "$1" | bash claude-pace.sh 2>/dev/null | strip_ansi; }
invoke_with_env() {
  local home_dir="$1" runtime_dir="$2" input="$3"
  env HOME="$home_dir" XDG_RUNTIME_DIR="$runtime_dir" USER=tester PATH="$PATH" \
    bash claude-pace.sh 2>/dev/null <<<"$input"
}
run_with_env() {
  invoke_with_env "$1" "$2" "$3" | strip_ansi
}
run_side_effect_with_env() {
  invoke_with_env "$1" "$2" "$3" >/dev/null
}

_hash_dir() { printf '%s' "$1" | { shasum 2>/dev/null || sha1sum; } | cut -c1-16; }
git_cache_path_for_dir() {
  local dir="$1"
  printf '/tmp/claude-sl-git-%s\n' "$(_hash_dir "$dir")"
}

run_without_safe_cache_root() {
  local input="$1"
  env HOME="/dev/null" XDG_RUNTIME_DIR="" USER=tester PATH="$PATH" \
    bash claude-pace.sh 2>/dev/null <<<"$input"
}

init_test_repo() {
  local repo_dir="$1"
  mkdir -p "$repo_dir"
  git -C "$repo_dir" init -b main >/dev/null 2>&1
  git -C "$repo_dir" config user.name tester
  git -C "$repo_dir" config user.email tester@example.com
  printf 'ok\n' >"$repo_dir/readme.txt"
  git -C "$repo_dir" add readme.txt
  git -C "$repo_dir" commit -m init >/dev/null 2>&1
}

# ── Test 1: MODEL_SHORT strips "(1M context)" → "(1M)" ──
echo "Test 1: MODEL_SHORT"
OUTPUT=$(run '{"model":{"display_name":"Opus 4.6 (1M context)"},"workspace":{"project_dir":"'"$PWD"'"},"context_window":{"used_percentage":16,"context_window_size":1000000},"rate_limits":{"five_hour":{"used_percentage":17,"resets_at":'$((NOW + 2580))'},"seven_day":{"used_percentage":21,"resets_at":'$((NOW + 345600))'}}}')
assert_line "model shows (1M) not (1M context)" 1 'Opus 4\.6 \(1M\)'
assert_line "no brackets around model" 1 '^Opus'

# ── Test 2: Model without context in name gets (CL) appended ──
echo "Test 2: MODEL_SHORT append"
OUTPUT=$(run '{"model":{"display_name":"Sonnet 4.6"},"workspace":{"project_dir":"'"$PWD"'"},"context_window":{"used_percentage":50,"context_window_size":200000},"rate_limits":{"five_hour":{"used_percentage":57,"resets_at":'$((NOW + 7200))'},"seven_day":{"used_percentage":35,"resets_at":'$((NOW + 432000))'}}}')
assert_line "appends (200K)" 1 'Sonnet 4\.6 \(200K\)'

# ── Test 3: CTX=0 should NOT append "(0K)" ──
echo "Test 3: CTX=0 guard"
OUTPUT=$(run '{"model":{"display_name":"Opus 4.6"},"workspace":{"project_dir":"'"$PWD"'"},"context_window":{"used_percentage":0,"context_window_size":0}}')
assert_line "no (0K) in model" 1 '^Opus 4\.6 [^(]'

# ── Test 4: Branch in parentheses ──
echo "Test 4: branch format"
OUTPUT=$(run '{"model":{"display_name":"Opus 4.6 (1M context)"},"workspace":{"project_dir":"'"$PWD"'"},"context_window":{"used_percentage":16,"context_window_size":1000000},"rate_limits":{"five_hour":{"used_percentage":17,"resets_at":'$((NOW + 2580))'},"seven_day":{"used_percentage":21,"resets_at":'$((NOW + 345600))'}}}')
if [[ -n "$CURRENT_BRANCH" ]]; then
  assert_line "branch in parens ($CURRENT_BRANCH)" 1 "\\($CURRENT_BRANCH\\)"
else
  assert_line "no branch suffix in detached HEAD" 1 "\\|  $REPO_NAME$"
fi
assert_line "project name only" 1 "$REPO_NAME"

# ── Test 5: Pipe alignment ──
echo "Test 5: pipe alignment"
assert_aligned "| aligned between lines"

# ── Test 6: Line 2 format - single pipe, no colons, no parens on countdown ──
echo "Test 6: line 2 format"
assert_line "single pipe on L2" 2 '^[^|]+\|[^|]*$'
assert_line "no colon after 5h" 2 '5h [0-9]'
assert_line "no colon after 7d" 2 '7d [0-9]'
assert_line "no parens on countdown" 2 '[0-9]+[dhm][^)]'
assert_line "no 'of' before context size" 2 '^[^ ]+ [0-9]+% [0-9]+[MK] '

# ── Test 7: Different model alignment ──
echo "Test 7: Sonnet alignment"
OUTPUT=$(run '{"model":{"display_name":"Sonnet 4.6"},"workspace":{"project_dir":"'"$PWD"'"},"context_window":{"used_percentage":50,"context_window_size":200000},"rate_limits":{"five_hour":{"used_percentage":57,"resets_at":'$((NOW + 7200))'},"seven_day":{"used_percentage":35,"resets_at":'$((NOW + 432000))'}}}')
assert_aligned "| aligned for Sonnet"

# ── Test 8: 100% context alignment ──
echo "Test 8: 100% context alignment"
OUTPUT=$(run '{"model":{"display_name":"Opus 4.6 (1M context)"},"workspace":{"project_dir":"'"$PWD"'"},"context_window":{"used_percentage":100,"context_window_size":1000000},"rate_limits":{"five_hour":{"used_percentage":92,"resets_at":'$((NOW + 600))'},"seven_day":{"used_percentage":79,"resets_at":'$((NOW + 172800))'}}}')
assert_aligned "| aligned at 100%"

# ── Test 9: Worktree path ──
echo "Test 9: worktree"
OUTPUT=$(run '{"model":{"display_name":"Opus 4.6 (1M context)"},"workspace":{"project_dir":"'"$PWD"'/.claude/worktrees/fix-auth"},"context_window":{"used_percentage":20,"context_window_size":1000000},"rate_limits":{"five_hour":{"used_percentage":30,"resets_at":'$((NOW + 12000))'},"seven_day":{"used_percentage":15,"resets_at":'$((NOW + 500000))'}}}')
assert_line "worktree shows repo name" 1 "$REPO_NAME"

# ── Test 10: Long model name truncation ──
echo "Test 10: long model truncation"
OUTPUT=$(run '{"model":{"display_name":"claude-3-opus-20240229-extended"},"workspace":{"project_dir":"'"$PWD"'"},"context_window":{"used_percentage":25,"context_window_size":200000},"rate_limits":{"five_hour":{"used_percentage":20,"resets_at":'$((NOW + 14000))'},"seven_day":{"used_percentage":10,"resets_at":'$((NOW + 500000))'}}}')
assert_aligned "| aligned for long model"

# ── Test 11: Pace delta arrows (small values must show after threshold removal) ──
echo "Test 11: pace delta"
# 5h window=300min, resets_at=NOW+150min → expected=50%.
# used=51 → d=+1 (⇡1%, minimum positive boundary)
OUTPUT=$(run '{"model":{"display_name":"Opus 4.6 (1M context)"},"workspace":{"project_dir":"'"$PWD"'"},"context_window":{"used_percentage":20,"context_window_size":1000000},"rate_limits":{"five_hour":{"used_percentage":51,"resets_at":'$((NOW + 9000))'},"seven_day":{"used_percentage":50,"resets_at":'$((NOW + 302400))'}}}')
assert_line "⇡1% shown for min overspend" 2 '5h 51% ⇡1%'
# used=49 → d=-1 (⇣1%, minimum negative boundary)
OUTPUT=$(run '{"model":{"display_name":"Opus 4.6 (1M context)"},"workspace":{"project_dir":"'"$PWD"'"},"context_window":{"used_percentage":20,"context_window_size":1000000},"rate_limits":{"five_hour":{"used_percentage":49,"resets_at":'$((NOW + 9000))'},"seven_day":{"used_percentage":50,"resets_at":'$((NOW + 302400))'}}}')
assert_line "⇣1% shown for min surplus" 2 '5h 49% ⇣1%'
# used=50 → d=0 (no arrow on 5h). 7d also d=0 so no arrow anywhere.
# 7d window=10080min, resets_at=NOW+302400s=5040min → expected=(10080-5040)*100/10080=50
OUTPUT=$(run '{"model":{"display_name":"Opus 4.6 (1M context)"},"workspace":{"project_dir":"'"$PWD"'"},"context_window":{"used_percentage":20,"context_window_size":1000000},"rate_limits":{"five_hour":{"used_percentage":50,"resets_at":'$((NOW + 9000))'},"seven_day":{"used_percentage":50,"resets_at":'$((NOW + 302400))'}}}')
assert_line "no arrow at d=0" 2 '5h 50% [0-9]'

# ── Test 12: Branch cache must not inject newlines into output ──
echo "Test 12: branch cache newline injection"
INJECT_HOME="$TEST_TMP/inject-home"
INJECT_RUNTIME="$TEST_TMP/inject-runtime"
INJECT_DIR="$TEST_TMP/non-git-escape"
INJECT_CACHE_ROOT="$INJECT_RUNTIME/claude-pace"
mkdir -p "$INJECT_HOME" "$INJECT_RUNTIME" "$INJECT_DIR" "$INJECT_CACHE_ROOT"
GC="$INJECT_CACHE_ROOT/claude-sl-git-$(_hash_dir "$INJECT_DIR")"
printf 'feature\\nPWN|0|0|0\n' >"$GC"
OUTPUT=$(run_with_env "$INJECT_HOME" "$INJECT_RUNTIME" '{"model":{"display_name":"Opus 4.6"},"workspace":{"project_dir":"'"$INJECT_DIR"'"},"context_window":{"used_percentage":20,"context_window_size":200000},"rate_limits":{"five_hour":{"used_percentage":30,"resets_at":'"$((NOW + 12000))"'},"seven_day":{"used_percentage":15,"resets_at":'"$((NOW + 500000))"'}}}')
assert_line_count "branch cache keeps output to two lines" 2

# ── Test 13: Git cache arithmetic payload must not execute ──
echo "Test 13: git cache arithmetic injection"
INJECT_GIT_HOME="$TEST_TMP/non-git-arith-home"
INJECT_GIT_RUNTIME="$TEST_TMP/non-git-arith-runtime"
INJECT_GIT_DIR="$TEST_TMP/non-git-arith"
INJECT_GIT_CACHE_ROOT="$INJECT_GIT_RUNTIME/claude-pace"
mkdir -p "$INJECT_GIT_HOME" "$INJECT_GIT_RUNTIME" "$INJECT_GIT_DIR" "$INJECT_GIT_CACHE_ROOT"
GC="$INJECT_GIT_CACHE_ROOT/claude-sl-git-$(_hash_dir "$INJECT_GIT_DIR")"
GIT_MARKER="$TEST_TMP/git-arith-marker"
FC_PAYLOAD="a[\$(printf git >$GIT_MARKER)]"
printf 'main|%s|0|0\n' "$FC_PAYLOAD" >"$GC"
run_side_effect_with_env "$INJECT_GIT_HOME" "$INJECT_GIT_RUNTIME" '{"model":{"display_name":"Opus 4.6"},"workspace":{"project_dir":"'"$INJECT_GIT_DIR"'"},"context_window":{"used_percentage":20,"context_window_size":200000},"rate_limits":{"five_hour":{"used_percentage":30,"resets_at":'"$((NOW + 12000))"'},"seven_day":{"used_percentage":15,"resets_at":'"$((NOW + 500000))"'}}}'
assert_missing_path "git cache arithmetic payload is not executed" "$GIT_MARKER"

# ── Test 14: Shared /tmp git cache must be ignored when using a private cache root ──
echo "Test 14: private cache root ignores shared tmp git cache"
PRIVATE_HOME="$TEST_TMP/private-home"
PRIVATE_RUNTIME="$TEST_TMP/private-runtime"
PRIVATE_REPO="$TEST_TMP/private-repo"
mkdir -p "$PRIVATE_HOME" "$PRIVATE_RUNTIME"
init_test_repo "$PRIVATE_REPO"
GC=$(git_cache_path_for_dir "$PRIVATE_REPO")
printf 'evil|0|0|0\n' >"$GC"
OUTPUT=$(run_with_env "$PRIVATE_HOME" "$PRIVATE_RUNTIME" '{"model":{"display_name":"Opus 4.6"},"workspace":{"project_dir":"'"$PRIVATE_REPO"'"},"context_window":{"used_percentage":20,"context_window_size":200000},"rate_limits":{"five_hour":{"used_percentage":30,"resets_at":'"$((NOW + 12000))"'},"seven_day":{"used_percentage":15,"resets_at":'"$((NOW + 500000))"'}}}')
if [[ "$OUTPUT" =~ \(main\) ]] && [[ ! "$OUTPUT" =~ \(evil\) ]]; then
  PASS=$((PASS + 1))
  echo "  PASS: private cache root ignores poisoned shared tmp cache"
else
  FAIL=$((FAIL + 1))
  echo "  FAIL: private cache root ignores poisoned shared tmp cache"
  echo "    actual line: $(printf '%s\n' "$OUTPUT" | sed -n '1p')"
fi

# ── Test 15: Cache format must preserve branch names that contain | ──
echo "Test 15: branch names containing pipes survive cache round-trip"
PIPE_HOME="$TEST_TMP/pipe-home"
PIPE_RUNTIME="$TEST_TMP/pipe-runtime"
PIPE_REPO="$TEST_TMP/pipe-repo"
mkdir -p "$PIPE_HOME" "$PIPE_RUNTIME"
init_test_repo "$PIPE_REPO"
git -C "$PIPE_REPO" checkout -b 'feat|pipe' >/dev/null 2>&1
OUTPUT=$(run_with_env "$PIPE_HOME" "$PIPE_RUNTIME" '{"model":{"display_name":"Opus 4.6"},"workspace":{"project_dir":"'"$PIPE_REPO"'"},"context_window":{"used_percentage":20,"context_window_size":200000},"rate_limits":{"five_hour":{"used_percentage":30,"resets_at":'"$((NOW + 12000))"'},"seven_day":{"used_percentage":15,"resets_at":'"$((NOW + 500000))"'}}}')
if [[ "$OUTPUT" =~ \(feat\|pipe\) ]]; then
  PASS=$((PASS + 1))
  echo "  PASS: cache preserves branch names containing pipes"
else
  FAIL=$((FAIL + 1))
  echo "  FAIL: cache preserves branch names containing pipes"
  echo "    actual line: $(printf '%s\n' "$OUTPUT" | sed -n '1p')"
fi

# ── Test 16: Git fallback write must not follow symlinks ──
echo "Test 16: git fallback does not clobber symlink targets"
SYMLINK_HOME="$TEST_TMP/symlink-home"
SYMLINK_RUNTIME="$TEST_TMP/symlink-runtime"
SYMLINK_PROJECT="$TEST_TMP/symlink-project"
SYMLINK_CACHE_ROOT="$SYMLINK_RUNTIME/claude-pace"
SYMLINK_TARGET="$TEST_TMP/git-fallback-target"
mkdir -p "$SYMLINK_HOME" "$SYMLINK_RUNTIME" "$SYMLINK_PROJECT" "$SYMLINK_CACHE_ROOT"
GC="$SYMLINK_CACHE_ROOT/claude-sl-git-$(_hash_dir "$SYMLINK_PROJECT")"
ln -s "$SYMLINK_TARGET" "$GC"
run_side_effect_with_env "$SYMLINK_HOME" "$SYMLINK_RUNTIME" '{"model":{"display_name":"Opus 4.6"},"workspace":{"project_dir":"'"$SYMLINK_PROJECT"'"},"context_window":{"used_percentage":20,"context_window_size":200000},"rate_limits":{"five_hour":{"used_percentage":30,"resets_at":'"$((NOW + 12000))"'},"seven_day":{"used_percentage":15,"resets_at":'"$((NOW + 500000))"'}}}'
assert_missing_path "git fallback leaves symlink target untouched" "$SYMLINK_TARGET"

# ── Test 17: Hash cache key prevents old-style path collisions ──
echo "Test 17: hash cache key collision resistance"
COLL_HOME="$TEST_TMP/coll-home"
COLL_RUNTIME="$TEST_TMP/coll-runtime"
COLL_CACHE_ROOT="$COLL_RUNTIME/claude-pace"
mkdir -p "$COLL_HOME" "$COLL_RUNTIME" "$COLL_CACHE_ROOT"
# These two dirs would collide under the old ${DIR//[^a-zA-Z0-9]/_} scheme
DIR_A="$TEST_TMP/coll-a/b"
DIR_B="$TEST_TMP/coll-a-b"
mkdir -p "$DIR_A" "$DIR_B"
HASH_A=$(_hash_dir "$DIR_A")
HASH_B=$(_hash_dir "$DIR_B")
if [[ "$HASH_A" != "$HASH_B" ]]; then
  PASS=$((PASS + 1))
  echo "  PASS: different dirs produce different cache keys"
else
  FAIL=$((FAIL + 1))
  echo "  FAIL: different dirs produce different cache keys"
  echo "    dir_a=$DIR_A hash=$HASH_A"
  echo "    dir_b=$DIR_B hash=$HASH_B"
fi

# ── Test 18: No rate_limits shows placeholders + session cost (no network, no cache) ──
# Behavior contract since v0.9.0: when stdin omits rate_limits, claude-pace must
# show "5h --" / "7d --" and may show session cost. It must NOT call any HTTP
# fallback, and it must NOT consult a quota cache file. See
# docs/decisions/2026-05-20-quota-cache-removal.md.
echo "Test 18: no rate_limits shows placeholders + cost, no network"
NO_RL_BIN="$TEST_TMP/no-rate-limits-bin"
NO_RL_MARKER="$TEST_TMP/no-rate-limits-marker"
mkdir -p "$NO_RL_BIN"
cat >"$NO_RL_BIN/curl" <<EOF
#!/usr/bin/env bash
printf 'called\n' >"$NO_RL_MARKER"
printf 'not-json\n'
EOF
chmod +x "$NO_RL_BIN/curl"
OUTPUT=$(env HOME="/dev/null" XDG_RUNTIME_DIR="" USER=tester PATH="$NO_RL_BIN:$PATH" \
  CLAUDE_CODE_OAUTH_TOKEN=fake-token \
  bash claude-pace.sh 2>/dev/null <<<"$(
    cat <<JSON
{"model":{"display_name":"Opus 4.6"},"workspace":{"project_dir":"$PWD"},"context_window":{"used_percentage":20,"context_window_size":200000},"cost":{"total_cost_usd":1.23}}
JSON
  )" | strip_ansi)
assert_missing_path "curl not invoked when rate_limits missing" "$NO_RL_MARKER"
assert_line "5h shows -- when rate_limits missing" 2 '5h --'
assert_line "7d shows -- when rate_limits missing" 2 '7d --'
# shellcheck disable=SC2016  # single quotes intentional: regex pattern, not expansion
assert_line "session cost shown when rate_limits missing" 2 '\$1\.23'

# ── Test 19: Orphan quota cache file from previous versions is ignored ──
# v0.8.x left ~/.cache/claude-pace/claude-sl-quota* files on user machines.
# v0.9.0 must not read them — output must look identical to a fresh install.
echo "Test 19: orphan quota cache file is ignored"
ORPHAN_HOME="$TEST_TMP/orphan-home"
ORPHAN_RUNTIME="$TEST_TMP/orphan-runtime"
ORPHAN_CACHE_ROOT="$ORPHAN_RUNTIME/claude-pace"
mkdir -p "$ORPHAN_HOME" "$ORPHAN_RUNTIME" "$ORPHAN_CACHE_ROOT"
# Plant a plausible-looking legacy v0.8.x quota record (still-future resets).
printf '77|66|9999999999|9999999999\n' >"$ORPHAN_CACHE_ROOT/claude-sl-quota"
OUTPUT=$(run_with_env "$ORPHAN_HOME" "$ORPHAN_RUNTIME" '{"model":{"display_name":"Opus 4.6"},"workspace":{"project_dir":"'"$PWD"'"},"context_window":{"used_percentage":20,"context_window_size":200000},"cost":{"total_cost_usd":1.23}}')
assert_line "orphan cache ignored: 5h --" 2 '5h --'
assert_line "orphan cache ignored: 7d --" 2 '7d --'
assert_line "orphan cache does not suppress session cost" 2 '\$1\.23'
# The file is also not rewritten or removed — orphan, but harmless.
if [[ -f "$ORPHAN_CACHE_ROOT/claude-sl-quota" ]]; then
  PASS=$((PASS + 1))
  echo "  PASS: orphan cache file left untouched"
else
  FAIL=$((FAIL + 1))
  echo "  FAIL: orphan cache file left untouched"
fi

# ── Test 20: Empty stdin stays Claude ──
echo "Test 20: empty stdin still returns Claude"
OUTPUT=$(printf '' | bash claude-pace.sh 2>/dev/null | strip_ansi)
assert_line_count "empty stdin stays single line" 1
assert_line "empty stdin prints Claude" 1 '^Claude$'

# ── Test 21: No safe cache root still renders placeholder usage path ──
echo "Test 21: no safe cache root still renders placeholders"
OUTPUT=$(run_without_safe_cache_root "$(
  cat <<JSON
{"model":{"display_name":"Opus 4.6"},"workspace":{"project_dir":"$PWD"},"context_window":{"used_percentage":20,"context_window_size":200000},"cost":{"total_cost_usd":1.23}}
JSON
)" | strip_ansi)
assert_line "no safe cache root keeps 5h --" 2 '5h --'
assert_line "no safe cache root keeps 7d --" 2 '7d --'
assert_line "no safe cache root keeps session cost" 2 '\$1\.23'

# ── Test 22: Explicit null rate_limits still shows placeholders + cost ──
echo "Test 22: explicit null rate_limits shows placeholders"
NULL_HOME="$TEST_TMP/null-home"
NULL_RUNTIME="$TEST_TMP/null-runtime"
mkdir -p "$NULL_HOME" "$NULL_RUNTIME"
OUTPUT=$(run_with_env "$NULL_HOME" "$NULL_RUNTIME" '{"model":{"display_name":"Opus 4.6"},"workspace":{"project_dir":"'"$PWD"'"},"context_window":{"used_percentage":20,"context_window_size":200000},"cost":{"total_cost_usd":1.23},"rate_limits":null}')
assert_line "null rate_limits shows 5h --" 2 '5h --'
assert_line "null rate_limits shows 7d --" 2 '7d --'
assert_line "null rate_limits shows session cost" 2 '\$1\.23'

# ── Test 23: Empty-object rate_limits treated as partial live (placeholders, no cost) ──
# rate_limits:{} means CC sent the field but with no contents — handled as partial
# live data, not as "rate_limits absent". Cost stays suppressed because HAS_RL=1.
echo "Test 23: empty-object rate_limits treated as partial live"
OUTPUT=$(run_with_env "$NULL_HOME" "$NULL_RUNTIME" '{"model":{"display_name":"Opus 4.6"},"workspace":{"project_dir":"'"$PWD"'"},"context_window":{"used_percentage":20,"context_window_size":200000},"cost":{"total_cost_usd":1.23},"rate_limits":{}}')
assert_line "empty-object rate_limits shows 5h --" 2 '5h --'
assert_line "empty-object rate_limits shows 7d --" 2 '7d --'
assert_line_not "empty-object rate_limits suppresses session cost" 2 '\$1\.23'

# ── Test 24: Partial live (only seven_day) renders 5h -- and live 7d ──
echo "Test 24: partial live (only seven_day) renders 5h -- and live 7d"
PARTIAL_HOME="$TEST_TMP/partial-home"
PARTIAL_RUNTIME="$TEST_TMP/partial-runtime"
mkdir -p "$PARTIAL_HOME" "$PARTIAL_RUNTIME"
OUTPUT=$(run_with_env "$PARTIAL_HOME" "$PARTIAL_RUNTIME" '{"model":{"display_name":"Opus 4.6"},"workspace":{"project_dir":"'"$PWD"'"},"context_window":{"used_percentage":20,"context_window_size":200000},"cost":{"total_cost_usd":1.23},"rate_limits":{"seven_day":{"used_percentage":18,"resets_at":'"$((NOW + 400000))"'}}}')
assert_line "partial live missing five_hour renders 5h --" 2 '5h --'
assert_line "partial live keeps live seven_day" 2 '7d 18%'
assert_line_not "live rate_limits suppresses session cost" 2 '\$1\.23'

# ── Test 25: Effort level words for all five levels ──
echo "Test 25: effort level words"
EFFORT_HOME="$TEST_TMP/effort-home"
EFFORT_RUNTIME="$TEST_TMP/effort-runtime"
mkdir -p "$EFFORT_HOME/.claude" "$EFFORT_RUNTIME"
effort_input() {
  printf '{"model":{"display_name":"Opus 4.6"},"workspace":{"project_dir":"%s"},"context_window":{"used_percentage":20,"context_window_size":200000},"rate_limits":{"five_hour":{"used_percentage":30,"resets_at":%d},"seven_day":{"used_percentage":15,"resets_at":%d}}}' \
    "$PWD" "$((NOW + 12000))" "$((NOW + 500000))"
}
for level in low medium high xhigh max; do
  printf '{"effortLevel":"%s"}\n' "$level" >"$EFFORT_HOME/.claude/settings.json"
  OUTPUT=$(run_with_env "$EFFORT_HOME" "$EFFORT_RUNTIME" "$(effort_input)")
  assert_line "effort $level shows word" 1 " $level "
  assert_aligned "| aligned for effort $level"
done
rm -f "$EFFORT_HOME/.claude/settings.json"
OUTPUT=$(run_with_env "$EFFORT_HOME" "$EFFORT_RUNTIME" "$(effort_input)")
assert_line "absent settings.json falls back to medium word" 1 ' medium '

# ── Test 26: Effort level from stdin (CC ≥ 2.1.119) ──
echo "Test 26: effort level from stdin"
STDIN_EFFORT_HOME="$TEST_TMP/stdin-effort-home"
STDIN_EFFORT_RUNTIME="$TEST_TMP/stdin-effort-runtime"
mkdir -p "$STDIN_EFFORT_HOME/.claude" "$STDIN_EFFORT_RUNTIME"
effort_stdin_input() {
  local level="$1"
  printf '{"model":{"display_name":"Opus 4.6"},"workspace":{"project_dir":"%s"},"context_window":{"used_percentage":20,"context_window_size":200000},"effort":{"level":"%s"},"rate_limits":{"five_hour":{"used_percentage":30,"resets_at":%d},"seven_day":{"used_percentage":15,"resets_at":%d}}}' \
    "$PWD" "$level" "$((NOW + 12000))" "$((NOW + 500000))"
}
for level in low medium high xhigh max; do
  OUTPUT=$(run_with_env "$STDIN_EFFORT_HOME" "$STDIN_EFFORT_RUNTIME" "$(effort_stdin_input "$level")")
  assert_line "stdin effort $level shows word" 1 " $level "
  assert_aligned "| aligned for stdin effort $level"
done

# ── Test 27: Stdin effort.level overrides settings.json effortLevel ──
echo "Test 27: stdin effort overrides settings.json"
printf '{"effortLevel":"low"}\n' >"$STDIN_EFFORT_HOME/.claude/settings.json"
OUTPUT=$(run_with_env "$STDIN_EFFORT_HOME" "$STDIN_EFFORT_RUNTIME" "$(effort_stdin_input "max")")
assert_line "stdin effort.level wins over settings.json" 1 ' max '
assert_aligned "| aligned with stdin override"
rm -f "$STDIN_EFFORT_HOME/.claude/settings.json"

# ── Test 28: Truncation budget (28) fits longest word without ellipsis ──
# "Sonnet 4.6 (200K) medium" = 24 chars; budget=28 keeps it whole, budget=22 would clip to "Sonnet 4.6 (20… medium".
echo "Test 28: truncation budget fits longest word"
OUTPUT=$(run '{"model":{"display_name":"Sonnet 4.6"},"workspace":{"project_dir":"'"$PWD"'"},"context_window":{"used_percentage":20,"context_window_size":200000},"effort":{"level":"medium"},"rate_limits":{"five_hour":{"used_percentage":30,"resets_at":'$((NOW + 12000))'},"seven_day":{"used_percentage":15,"resets_at":'$((NOW + 500000))'}}}')
assert_line "Sonnet 4.6 (200K) medium fits without ellipsis" 1 'Sonnet 4\.6 \(200K\) medium'
assert_line_not "no ellipsis on medium with mid-length model" 1 '…'

# ── Test 29: Auto-compact window tracks usage against the compaction threshold ──
# Since CC 2.1.117 the stdin context_window_size is the model's FULL window (1M),
# so used_percentage measures against it. When CLAUDE_CODE_AUTO_COMPACT_WINDOW caps
# the effective context, the bar must measure distance to that cap instead. (issue #15)
echo "Test 29: auto-compact window"
ACW_HOME="$TEST_TMP/acw-home"
ACW_RUNTIME="$TEST_TMP/acw-runtime"
mkdir -p "$ACW_HOME" "$ACW_RUNTIME"
run_acw() { # $1=auto-compact window, $2=input
  env HOME="$ACW_HOME" XDG_RUNTIME_DIR="$ACW_RUNTIME" USER=tester PATH="$PATH" \
    CLAUDE_CODE_AUTO_COMPACT_WINDOW="$1" bash claude-pace.sh 2>/dev/null <<<"$2" | strip_ansi
}
acw_input() { # $1 = ',"total_input_tokens":N' fragment (or '' to omit)
  printf '{"model":{"display_name":"Opus 4.7 (1M context)"},"workspace":{"project_dir":"%s"},"context_window":{"used_percentage":6,"context_window_size":1000000%s},"rate_limits":{"five_hour":{"used_percentage":30,"resets_at":%d},"seven_day":{"used_percentage":15,"resets_at":%d}}}' \
    "$PWD" "$1" "$((NOW + 12000))" "$((NOW + 500000))"
}

# (a) env set + token data → bar measured against 400K and relabeled
OUTPUT=$(run_acw 400000 "$(acw_input ',"total_input_tokens":61829')")
assert_line "auto-compact recomputes bar against 400K" 2 '15% 400K'
assert_line "model line keeps full-window (1M) label" 1 'Opus 4\.7 \(1M\)'
assert_aligned "| aligned with auto-compact relabel"

# (b) env unset → full-window behavior unchanged
OUTPUT=$(run_with_env "$ACW_HOME" "$ACW_RUNTIME" "$(acw_input ',"total_input_tokens":61829')")
assert_line "no auto-compact env keeps full-window bar" 2 '6% 1M'

# (c) token data missing (old CC omits the field) → fall back to full window even with env set
OUTPUT=$(run_acw 400000 "$(acw_input '')")
assert_line "missing total_input_tokens falls back to full window" 2 '6% 1M'
assert_line_not "missing total_input_tokens never relabels to compact window" 2 '400K'

# (d) usage over the threshold caps at 100%
OUTPUT=$(run_acw 400000 "$(acw_input ',"total_input_tokens":500000')")
assert_line "over-threshold usage caps at 100%" 2 '100% 400K'

# (e) compact window larger than the real window clamps to the real window
OUTPUT=$(run_acw 2000000 "$(acw_input ',"total_input_tokens":61829')")
assert_line "compact window clamped to real window" 2 '6% 1M'

# (f) token data present but zero (fresh-session first frame: CC sends the key
#     with value 0, distinct from old CC omitting it) → measure against the cap
#     from the start instead of flashing the full window. (issue #15 follow-up)
OUTPUT=$(run_acw 400000 "$(acw_input ',"total_input_tokens":0')")
assert_line "zero total_input_tokens still measures against compact window" 2 '0% 400K'
assert_line "zero-token first frame keeps full-window (1M) model label" 1 'Opus 4\.7 \(1M\)'

# (g) settings autoCompactWindow (CC 2.1.311+): per-model entry matched against
#     model.id across [1m]/dated/Bedrock spellings, beats top-level; env beats both
acw_id_input() { # $1 = model.id
  printf '{"model":{"id":"%s","display_name":"Opus 4.7 (1M context)"},"workspace":{"project_dir":"%s"},"context_window":{"used_percentage":6,"context_window_size":1000000,"total_input_tokens":61829}}' "$1" "$PWD"
}
mkdir -p "$ACW_HOME/.claude"
echo '{"autoCompactWindow":800000,"modelSettings":{"claude-opus-4-7":{"autoCompactWindow":500000}}}' >"$ACW_HOME/.claude/settings.json"
OUTPUT=$(run_with_env "$ACW_HOME" "$ACW_RUNTIME" "$(acw_id_input 'claude-opus-4-7[1m]')")
assert_line "per-model settings window matches [1m] id" 2 '12% 500K'
assert_line "settings window keeps full-window (1M) model label" 1 'Opus 4\.7 \(1M\)'
OUTPUT=$(run_with_env "$ACW_HOME" "$ACW_RUNTIME" "$(acw_id_input 'us.anthropic.claude-opus-4-7-20260101-v1:0')")
assert_line "per-model settings window matches Bedrock id" 2 '12% 500K'
OUTPUT=$(run_with_env "$ACW_HOME" "$ACW_RUNTIME" "$(acw_id_input 'claude-sonnet-4-6')")
assert_line "other model falls back to top-level settings window" 2 '7% 800K'
OUTPUT=$(run_acw 400000 "$(acw_id_input 'claude-opus-4-7')")
assert_line "env window beats settings window" 2 '15% 400K'
echo '{"autoCompactWindow":800000,"modelSettings":{"claude-opus-4-7":{"autoCompactWindow":"auto"}}}' >"$ACW_HOME/.claude/settings.json"
OUTPUT=$(run_with_env "$ACW_HOME" "$ACW_RUNTIME" "$(acw_id_input 'claude-opus-4-7')")
assert_line "per-model \"auto\" overrides top-level; full-window percentage keeps 1M" 2 '6% 1M'

# (h) "auto"/unset: window inferred from used_percentage (CC 2.1.336+)
auto_input() { # $1 = total_input_tokens, $2 = used_percentage
  printf '{"model":{"id":"claude-opus-4-7","display_name":"Opus 4.7"},"workspace":{"project_dir":"%s"},"context_window":{"used_percentage":%s,"context_window_size":1000000,"total_input_tokens":%s}}' "$PWD" "$2" "$1"
}
OUTPUT=$(run_with_env "$ACW_HOME" "$ACW_RUNTIME" "$(auto_input 27962 7)")
assert_line "auto labels the 400K default" 2 '7% 400K'
assert_line "model line shows full window when display_name has none" 1 'Opus 4\.7 \(1M\)'
rm -f "$ACW_HOME/.claude/settings.json"
OUTPUT=$(run_with_env "$ACW_HOME" "$ACW_RUNTIME" "$(auto_input 27962 7)")
assert_line "unset labels the 400K default" 2 '7% 400K'
OUTPUT=$(run_with_env "$ACW_HOME" "$ACW_RUNTIME" "$(auto_input 0 null)")
assert_line "unset first frame starts at 400K" 2 '0% 400K'
OUTPUT=$(run_with_env "$ACW_HOME" "$ACW_RUNTIME" "$(auto_input 450000 45)")
assert_line "session resumed past 400K keeps 1M" 2 '45% 1M'
OUTPUT=$(run_with_env "$ACW_HOME" "$ACW_RUNTIME" "$(auto_input 410000 100)")
assert_line "overshooting the 400K window keeps its label" 2 '100% 400K'
OUTPUT=$(run_with_env "$ACW_HOME" "$ACW_RUNTIME" "$(auto_input 300000 50)")
assert_line "window known only to CC is derived" 2 '50% 600K'

# (i) CLAUDE_CONFIG_DIR replaces ~/.claude, in the script and the npx installer
#     https://github.com/Astro-Han/claude-pace/issues/21
CFG_DIR="$TEST_TMP/it's a config"
mkdir -p "$CFG_DIR"
echo '{"autoCompactWindow":800000}' >"$ACW_HOME/.claude/settings.json"
echo '{"autoCompactWindow":500000,"effortLevel":"low"}' >"$CFG_DIR/settings.json"
OUTPUT=$(CLAUDE_CONFIG_DIR="$CFG_DIR" run_with_env "$ACW_HOME" "$ACW_RUNTIME" "$(acw_id_input 'claude-opus-4-7')")
assert_line "CLAUDE_CONFIG_DIR settings supply the window" 2 '12% 500K'
assert_line "CLAUDE_CONFIG_DIR settings supply effort" 1 ' low'
rm -f "$ACW_HOME/.claude/settings.json"
if command -v node >/dev/null; then
  NPX_DIR="$TEST_TMP/npx" NPX_HOME="$TEST_TMP/npx-home"
  mkdir -p "$NPX_DIR" "$NPX_HOME"
  cp npm/cli.js claude-pace.sh "$NPX_DIR/"
  HOME="$NPX_HOME" CLAUDE_CONFIG_DIR="$CFG_DIR" node "$NPX_DIR/cli.js" >/dev/null
  OUTPUT=$(sh -c "$(jq -r .statusLine.command "$CFG_DIR/settings.json")" </dev/null; ls -A "$NPX_HOME")
  assert_line "npx writes a runnable command for CLAUDE_CONFIG_DIR" 1 '^Claude$'
  assert_line_not "npx leaves the default dir alone" 2 '.'
  HOME="$NPX_HOME" node "$NPX_DIR/cli.js" >/dev/null
  OUTPUT=$(jq -r .statusLine.command "$NPX_HOME/.claude/settings.json")
  assert_line "npx default command is unchanged" 1 '^~/\.claude/statusline\.sh$'
fi

# ── Test 30: Cache writes leave no temp files behind ──
# Through v0.9.2 records went through mktemp + mv. Claude Code cancels the status
# line script whenever a refresh arrives mid-run, so any cancellation between the
# write and the mv stranded a uniquely named temp file permanently — one reporter
# accumulated 3008 of them against 45 real records. Writes go straight to the
# final path now, so the cache root must never hold anything else.
echo "Test 30: cache writes leave no temp files"
TMPF_HOME="$TEST_TMP/tmpfile-home"
TMPF_RUNTIME="$TEST_TMP/tmpfile-runtime"
TMPF_REPO="$TEST_TMP/tmpfile-repo"
TMPF_CACHE_ROOT="$TMPF_RUNTIME/claude-pace"
mkdir -p "$TMPF_HOME" "$TMPF_RUNTIME"
init_test_repo "$TMPF_REPO"
TMPF_INPUT='{"model":{"display_name":"Opus 4.6"},"workspace":{"project_dir":"'"$TMPF_REPO"'"},"context_window":{"used_percentage":20,"context_window_size":200000},"rate_limits":{"five_hour":{"used_percentage":30,"resets_at":'"$((NOW + 12000))"'},"seven_day":{"used_percentage":15,"resets_at":'"$((NOW + 500000))"'}}}'
TMPF_RECORD="$TMPF_CACHE_ROOT/claude-sl-git-$(_hash_dir "$TMPF_REPO")"
for _ in 1 2 3; do
  run_side_effect_with_env "$TMPF_HOME" "$TMPF_RUNTIME" "$TMPF_INPUT"
  # Expire the record so the next run takes the write path again rather than
  # the 5s cache hit, which would make the leftover check vacuous.
  [[ -f "$TMPF_RECORD" ]] && touch -t 200001010000 "$TMPF_RECORD"
done
# Non-vacuous guard: caching must actually have been enabled for this test to mean
# anything. A disabled cache root would leave the directory empty and pass silently.
if [[ -f "$TMPF_RECORD" ]]; then
  PASS=$((PASS + 1))
  echo "  PASS: cache record is written to its final path"
else
  FAIL=$((FAIL + 1))
  echo "  FAIL: cache record is written to its final path"
  echo "    missing: $TMPF_RECORD"
fi
TMPF_LEFTOVERS=$(find "$TMPF_CACHE_ROOT" -mindepth 1 ! -name 'claude-sl-git-*' 2>/dev/null)
if [[ -z "$TMPF_LEFTOVERS" ]]; then
  PASS=$((PASS + 1))
  echo "  PASS: repeated writes leave no temp files in the cache root"
else
  FAIL=$((FAIL + 1))
  echo "  FAIL: repeated writes leave no temp files in the cache root"
  echo "    leftovers: $(printf '%s' "$TMPF_LEFTOVERS" | tr '\n' ' ')"
fi
# The leftover check above cannot catch a regression on its own: a temp-file
# scheme also cleans up after itself whenever the run completes. What made the
# orphans unbounded was the write ever touching a second path at all, so assert
# the invariant directly — no mktemp, no mv. Stubs shim the real binaries and
# record that they were reached.
TMPF_STUB_BIN="$TEST_TMP/tmpfile-stubbin"
TMPF_SPAWN_LOG="$TEST_TMP/tmpfile-spawns"
mkdir -p "$TMPF_STUB_BIN"
for _cmd in mktemp mv; do
  _real=$(command -v "$_cmd")
  cat >"$TMPF_STUB_BIN/$_cmd" <<STUB
#!/usr/bin/env bash
printf '%s\n' "$_cmd" >>"$TMPF_SPAWN_LOG"
exec "$_real" "\$@"
STUB
  chmod +x "$TMPF_STUB_BIN/$_cmd"
done
: >"$TMPF_SPAWN_LOG"
rm -f "$TMPF_RECORD"
env HOME="$TMPF_HOME" XDG_RUNTIME_DIR="$TMPF_RUNTIME" USER=tester \
  PATH="$TMPF_STUB_BIN:$PATH" bash claude-pace.sh >/dev/null 2>&1 <<<"$TMPF_INPUT"
TMPF_SPAWNS=$(sort -u "$TMPF_SPAWN_LOG" | tr '\n' ' ' | sed 's/ $//')
if [[ -z "$TMPF_SPAWNS" ]]; then
  PASS=$((PASS + 1))
  echo "  PASS: cache write spawns no mktemp/mv"
else
  FAIL=$((FAIL + 1))
  echo "  FAIL: cache write spawns no mktemp/mv"
  echo "    spawned: $TMPF_SPAWNS"
fi

# ── Test 31: Windows backslash paths ──
echo "Test 31: windows paths"
OUTPUT=$(jq -n --arg d 'C:\Users\alice\projects\my-app' '{model:{display_name:"Opus"},workspace:{project_dir:$d}}' | bash claude-pace.sh 2>/dev/null | strip_ansi)
assert_line "windows path shows project name" 1 '\| +my-app$'
OUTPUT=$(jq -n --arg d 'C:\Users\alice\projects\my-app\.claude\worktrees\fix-auth' '{model:{display_name:"Opus"},workspace:{project_dir:$d}}' | bash claude-pace.sh 2>/dev/null | strip_ansi)
assert_line "windows worktree shows repo/worktree" 1 '\| +my-app/fix-auth$'

# ── Summary ──
echo ""
echo "Results: $PASS passed, $FAIL failed"
exit $FAIL
