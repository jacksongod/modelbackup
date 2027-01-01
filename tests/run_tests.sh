#!/bin/bash
# Tests for mbak using a fake SMB share and synthetic model folders.
# Run: ./tests/run_tests.sh

set -u

REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(mktemp -d "${TMPDIR:-/tmp}/mbak-tests.XXXXXX")
TEST_HOME="$ROOT/home"
OMLX_MODELS="$TEST_HOME/.omlx/models"
MTPLX_MODELS="$TEST_HOME/.mtplx/models"
FAKE_SHARE="$ROOT/fake-share"
WORK="$ROOT/work"
RESTORE_TARGET="$ROOT/restored"

cleanup() {
  rm -rf "$ROOT"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

expect_contains() {
  case "$1" in
    *"$2"*) ;;
    *) fail "expected output to contain '$2', got: $1" ;;
  esac
}

expect_not_contains() {
  case "$1" in
    *"$2"*) fail "expected output NOT to contain '$2', got: $1" ;;
  esac
}

run_mbak() {
  (cd "$WORK" && MBAK_SKIP_MOUNT_CHECK=1 NO_COLOR=1 ./mbak "$@")
}

run_mbak_delete_y() {
  printf 'y\n' | (cd "$WORK" && MBAK_SKIP_MOUNT_CHECK=1 NO_COLOR=1 ./mbak delete "$1")
}

row_status() {
  # $1 = list output, $2 = row number -> prints the status column
  # Columns are: #  model  size  unit  status ... (size is two fields, e.g. "2.8 GB";
  # "needs sync" is itself two fields)
  printf '%s\n' "$1" | awk -v n="$2" '$1 == n {if ($5 == "needs") print $5 " " $6; else print $5; exit}'
}

assert_status() {
  local actual
  actual=$(row_status "$1" "$2")
  [ "$actual" = "$3" ] || fail "row $2 status: expected '$3', got '$actual'"
}

mkdir -p "$OMLX_MODELS/TestModel" "$MTPLX_MODELS/TestModelTwo" "$WORK"
cp "$REPO_ROOT/mbak" "$WORK/mbak"

cat > "$WORK/config" <<EOF
NAS_HOST=192.168.1.10
NAS_SHARE=myshare
NAS_USER=youruser
DEST_ROOT=$FAKE_SHARE
SRC_ROOTS="$OMLX_MODELS $MTPLX_MODELS"
VERIFY=meta
MIN_FREE_GB=0
RSYNC_TIMEOUT=10
MAX_TRIES=1
EXCLUDES=".cache .DS_Store ._*"
EOF

printf 'weights' > "$OMLX_MODELS/TestModel/model.safetensors"
printf '{"config": true}' > "$OMLX_MODELS/TestModel/config.json"
printf 'weights2' > "$MTPLX_MODELS/TestModelTwo/model.safetensors"
printf '{"config": true}' > "$MTPLX_MODELS/TestModelTwo/config.json"

# Discovery decoys: a stray weight file with no config, and a nested weights/
# folder inside a real model. Neither should become its own model.
mkdir -p "$OMLX_MODELS/Stray" "$OMLX_MODELS/TestModel/weights"
printf 'stray' > "$OMLX_MODELS/Stray/model.safetensors"
printf 'nested' > "$OMLX_MODELS/TestModel/weights/model.safetensors"

# 1. Offline list with no records yet: both models are new. The decoys
# (stray weight file, nested weights/) must not become extra models.
out=$(run_mbak --offline list) || fail "offline list failed"
[ "$(printf '%s\n' "$out" | grep -cE '^[0-9]+[[:space:]]')" = "2" ] || fail "expected 2 models, got: $out"
expect_not_contains "$out" "Stray"
assert_status "$out" 1 "new"
assert_status "$out" 2 "new"

# 2. Back up model 1; it should land on the fake share and record a fingerprint.
out=$(run_mbak backup 1) || fail "backup 1 failed: $out"
expect_contains "$out" "transferred"
expect_contains "$out" "verified"
[ -f "$FAKE_SHARE/.omlx/TestModel/model.safetensors" ] || fail "share copy missing after backup 1"
[ -n "$(find "$WORK/state/fp" -type f -print -quit)" ] || fail "no fingerprint written after backup 1"

# 3. Offline list now: model 1 is recorded, model 2 is still new.
out=$(run_mbak --offline list) || fail "offline list after backup failed"
assert_status "$out" 1 "recorded"
assert_status "$out" 2 "new"

# 4. Verify model 1 by its full key.
out=$(run_mbak verify .omlx/TestModel) || fail "verify .omlx/TestModel failed: $out"
expect_contains "$out" "matches the copy on the share"

# 4b. A stale file dropped on the share shows as an extra; --prune-extras removes it.
printf 'stale' > "$FAKE_SHARE/.omlx/TestModel/stale.bin"
out=$(run_mbak archived) || fail "archived with extra failed: $out"
expect_contains "$out" "(+1 extra on the share)"
out=$(run_mbak backup --prune-extras .omlx/TestModel) || fail "backup --prune-extras failed: $out"
expect_contains "$out" "pruned 1 extra file(s)"
[ ! -f "$FAKE_SHARE/.omlx/TestModel/stale.bin" ] || fail "stale file still on the share after --prune-extras"
[ -f "$FAKE_SHARE/.omlx/TestModel/model.safetensors" ] || fail "real model file lost during --prune-extras"

# 5. Delete refuses when there is no share copy yet.
out=$(run_mbak delete .mtplx/TestModelTwo) || fail "delete without backup failed: $out"
expect_contains "$out" "refusing: no backup of this model exists on the share"
[ -d "$MTPLX_MODELS/TestModelTwo" ] || fail "local model was deleted without a share copy"

# 6. auto backs up only the not-yet-backed-up model.
out=$(run_mbak auto) || fail "auto failed: $out"
expect_contains "$out" "TestModelTwo"
[ -f "$FAKE_SHARE/.mtplx/TestModelTwo/model.safetensors" ] || fail "share copy missing after auto"

out=$(run_mbak --offline list) || fail "offline list after auto failed"
assert_status "$out" 1 "recorded"
assert_status "$out" 2 "recorded"

# 7. Touching a local file changes its fingerprint: offline list says needs sync.
touch "$OMLX_MODELS/TestModel/model.safetensors"
out=$(run_mbak --offline list) || fail "offline list after touch failed"
assert_status "$out" 1 "needs sync"
assert_status "$out" 2 "recorded"

# 7b. keep holds a local copy against delete; unkeep releases it.
run_mbak keep .omlx/TestModel || fail "keep failed"
out=$(run_mbak_delete_y .omlx/TestModel) || fail "delete with keep failed: $out"
expect_contains "$out" "kept — on your keep list"
[ -d "$OMLX_MODELS/TestModel" ] || fail "kept model was deleted"
run_mbak unkeep .omlx/TestModel || fail "unkeep failed"

# 8. Delete model 1 with an explicit y; local dir goes, share copy stays.
out=$(run_mbak_delete_y .omlx/TestModel) || fail "delete .omlx/TestModel failed: $out"
expect_contains "$out" "deleted"
[ ! -d "$OMLX_MODELS/TestModel" ] || fail "local model still exists after delete"
[ -f "$FAKE_SHARE/.omlx/TestModel/model.safetensors" ] || fail "share copy missing after delete"

# 9. Restore model 1 by name into a temp target.
out=$(run_mbak restore .omlx/TestModel "$RESTORE_TARGET") || fail "restore failed: $out"
expect_contains "$out" "restored — files present at the right size"
[ -f "$RESTORE_TARGET/model.safetensors" ] || fail "restored model file missing"
[ "$(cat "$RESTORE_TARGET/model.safetensors")" = "weights" ] || fail "restored model content mismatch"

# 10. Unknown restore selector fails cleanly.
if out=$(run_mbak restore NoSuchModel "$RESTORE_TARGET"); then
  fail "restore NoSuchModel unexpectedly succeeded"
fi
expect_contains "$out" "no backup matches: NoSuchModel"

# 11. auto --delete-after backs up a brand-new model and removes its local copy.
mkdir -p "$OMLX_MODELS/TestModelThree"
printf 'weights3' > "$OMLX_MODELS/TestModelThree/model.safetensors"
printf '{"config": true}' > "$OMLX_MODELS/TestModelThree/config.json"
out=$(run_mbak auto --delete-after) || fail "auto --delete-after failed: $out"
expect_contains "$out" "TestModelThree"
[ -f "$FAKE_SHARE/.omlx/TestModelThree/model.safetensors" ] || fail "share copy missing after auto --delete-after"
[ ! -d "$OMLX_MODELS/TestModelThree" ] || fail "local model not deleted by auto --delete-after"

echo "all mbak tests passed"
