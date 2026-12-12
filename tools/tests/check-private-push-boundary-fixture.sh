#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HOOK="$ROOT/tools/git/hooks/pre-push"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/sc-private-push.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT
REAL_GIT="$(command -v git)"
export REAL_GIT
fail() { printf 'private_push_fixture:%s\n' "$1" >&2; exit 1; }
canonical_dir() {
  local path="$1"
  if command -v cygpath >/dev/null 2>&1; then
    path="$(cygpath -u "$path")" || return 1
  fi
  (cd "$path" && pwd -P)
}
normalized_path() {
  if command -v cygpath >/dev/null 2>&1; then
    cygpath -m "$1"
  else
    printf '%s\n' "$1"
  fi
}
verify_checkout_bytes() {
  local repository="$1" path="$2" expected actual
  expected="$(git -C "$repository" rev-parse "HEAD:$path")" || fail "missing-blob:$path"
  actual="$(git -C "$repository" hash-object --no-filters "$repository/$path")" ||
    fail "missing-checkout:$path"
  test "$actual" = "$expected" || fail "checkout-bytes:$path"
}

REF_LINE="refs/heads/codex/operator-fixture aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa refs/heads/codex/operator-fixture 0000000000000000000000000000000000000000"
if printf '%s\n' "$REF_LINE" | "$HOOK" origin https://github.com/heeh02/superconnect.git; then fail public-remote-accepted; fi
printf '%s\n' "$REF_LINE" | "$HOOK" private https://github.com/heeh02/superconnect-private.git
if printf '%s\n' "$REF_LINE" | "$HOOK" origin https://github.com/heeh02/superconnect-private.git; then fail wrong-remote-name-accepted; fi
if printf '%s\n' "refs/heads/main aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa refs/heads/main 0000000000000000000000000000000000000000" |
  "$HOOK" private https://github.com/heeh02/superconnect-private.git; then fail non-codex-branch-accepted; fi
if printf '%s\n' "refs/heads/codex/operator-fixture aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa refs/heads/codex/other 0000000000000000000000000000000000000000" |
  "$HOOK" private https://github.com/heeh02/superconnect-private.git; then fail renamed-branch-accepted; fi
if printf '%s\n' "refs/heads/codex/operator-fixture 0000000000000000000000000000000000000000 refs/heads/codex/operator-fixture aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" |
  "$HOOK" private https://github.com/heeh02/superconnect-private.git; then fail branch-deletion-accepted; fi

# Force checkout to the platform-native CRLF mode. The three extensionless
# executable entry points must remain byte-identical to their tracked blobs.
EOL_SOURCE="$TMP_ROOT/eol-source"
EOL_CHECKOUT="$TMP_ROOT/eol-checkout"
mkdir -p "$EOL_SOURCE/tools/git/hooks" "$EOL_SOURCE/tools/gates" "$EOL_SOURCE/android"
cp "$ROOT/.gitattributes" "$EOL_SOURCE/.gitattributes"
cp "$HOOK" "$EOL_SOURCE/tools/git/hooks/pre-push"
cp "$ROOT/tools/git/install-private-push-guard.sh" "$EOL_SOURCE/tools/git/"
cp "$ROOT/tools/git/push-private-review-branch.sh" "$EOL_SOURCE/tools/git/"
cp "$ROOT/tools/gates/run" "$EOL_SOURCE/tools/gates/run"
cp "$ROOT/android/gradlew" "$EOL_SOURCE/android/gradlew"
chmod 0755 "$EOL_SOURCE/tools/git/hooks/pre-push" "$EOL_SOURCE/tools/gates/run" \
  "$EOL_SOURCE/android/gradlew" "$EOL_SOURCE/tools/git/"*.sh
git -C "$EOL_SOURCE" init -q -b codex/eol-fixture
git -C "$EOL_SOURCE" config user.name 'Superconnect EOL Fixture'
git -C "$EOL_SOURCE" config user.email eol-fixture@example.invalid
git -C "$EOL_SOURCE" add .gitattributes android/gradlew tools/gates/run tools/git
git -C "$EOL_SOURCE" commit -q -m eol-fixture
git clone -q --no-checkout --config core.autocrlf=false --config core.eol=crlf \
  --branch codex/eol-fixture "$EOL_SOURCE" "$EOL_CHECKOUT"
test "$(git -C "$EOL_CHECKOUT" config --get core.autocrlf)" = false || fail checkout-autocrlf
test "$(git -C "$EOL_CHECKOUT" config --get core.eol)" = crlf || fail checkout-native-eol
git -C "$EOL_CHECKOUT" checkout -q codex/eol-fixture
for path in tools/git/hooks/pre-push tools/gates/run android/gradlew; do
  verify_checkout_bytes "$EOL_CHECKOUT" "$path"
done
git -C "$EOL_CHECKOUT" remote add private https://github.com/heeh02/superconnect-private.git
"$EOL_CHECKOUT/tools/git/install-private-push-guard.sh"
"$EOL_CHECKOUT/tools/git/install-private-push-guard.sh" --verify
if command -v cygpath >/dev/null 2>&1; then
  native_hooks="$(cygpath -m "$EOL_CHECKOUT/tools/git/hooks")"
  git -C "$EOL_CHECKOUT" config --local core.hooksPath "$native_hooks"
  configured_native_hooks="$(git -C "$EOL_CHECKOUT" config --get core.hooksPath)"
  case "$configured_native_hooks" in
    [A-Za-z]:/*) ;;
    *) fail "windows-native-hooks-path-not-observed:$configured_native_hooks" ;;
  esac
  "$EOL_CHECKOUT/tools/git/install-private-push-guard.sh" --verify
fi

FIXTURE_REPO="$TMP_ROOT/repository"
mkdir -p "$FIXTURE_REPO/tools/git/hooks"
FIXTURE_REPO="$(cd "$FIXTURE_REPO" && pwd)"
cp "$ROOT/.gitattributes" "$FIXTURE_REPO/.gitattributes"
cp "$HOOK" "$FIXTURE_REPO/tools/git/hooks/pre-push"
cp "$ROOT/tools/git/install-private-push-guard.sh" "$FIXTURE_REPO/tools/git/"
cp "$ROOT/tools/git/push-private-review-branch.sh" "$FIXTURE_REPO/tools/git/"
chmod 0755 "$FIXTURE_REPO/tools/git/hooks/pre-push" "$FIXTURE_REPO/tools/git/"*.sh
git -C "$FIXTURE_REPO" init -q -b codex/operator-fixture
git -C "$FIXTURE_REPO" config user.name 'Superconnect Fixture'
git -C "$FIXTURE_REPO" config user.email fixture@example.invalid
git -C "$FIXTURE_REPO" add .gitattributes tools
git -C "$FIXTURE_REPO" commit -q -m fixture
git -C "$FIXTURE_REPO" remote add private https://github.com/heeh02/superconnect-private.git
"$FIXTURE_REPO/tools/git/install-private-push-guard.sh"
test "$(canonical_dir "$(git -C "$FIXTURE_REPO" config --get core.hooksPath)")" = \
  "$(canonical_dir "$FIXTURE_REPO/tools/git/hooks")" || fail hooks-path
test "$(git -C "$FIXTURE_REPO" config --get remote.pushDefault)" = private || fail push-default
LINKED="$TMP_ROOT/linked"
SIBLING="$TMP_ROOT/sibling"
git -C "$FIXTURE_REPO" worktree add -q -b codex/linked-fixture "$LINKED"
git -C "$FIXTURE_REPO" worktree add -q -b codex/sibling-fixture "$SIBLING"
git -C "$FIXTURE_REPO" config remote.pushDefault preserved-default
git -C "$SIBLING" config branch.codex/sibling-fixture.remote preserved-remote
git -C "$SIBLING" config branch.codex/sibling-fixture.pushRemote preserved-push
git -C "$FIXTURE_REPO" config --local --list | sort >"$TMP_ROOT/config.before"
"$LINKED/tools/git/install-private-push-guard.sh"
"$LINKED/tools/git/install-private-push-guard.sh" --verify
git -C "$FIXTURE_REPO" config --local --list |
  grep -v '^branch.codex/linked-fixture\.' | sort >"$TMP_ROOT/config.after"
cmp "$TMP_ROOT/config.before" "$TMP_ROOT/config.after" || fail primary-or-sibling-config-changed
test "$(canonical_dir "$(git -C "$LINKED" config --get core.hooksPath)")" = \
  "$(canonical_dir "$FIXTURE_REPO/tools/git/hooks")" || fail shared-hook-replaced
test "$(git -C "$LINKED" config --get branch.codex/linked-fixture.pushRemote)" = private || fail linked-push-remote

# Keep real Git metadata and execute the real hook; substitute only remote I/O.
STUBS="$TMP_ROOT/stubs"
mkdir -p "$STUBS"
cat >"$STUBS/git" <<'EOF'
#!/bin/sh
set -eu
if test "${FIXTURE_COMMON_DIR_FAILURE:-0}" = 1; then
  case "$*" in
    *'rev-parse --git-common-dir') printf '%s\n' --git-common-dir; exit 0 ;;
  esac
fi
case "$1" in
  push)
    test "$2" = --porcelain && test "$3" = private
    local_ref="${4%%:*}"; remote_ref="${4#*:}"
    sha="$("$REAL_GIT" rev-parse "$local_ref")"
    hook="$("$REAL_GIT" config --get core.hooksPath)/pre-push"
    url="$("$REAL_GIT" remote get-url --push private)"
    printf '%s %s %s %s\n' "$local_ref" "$sha" "$remote_ref" 0000000000000000000000000000000000000000 |
      "$hook" private "$url"
    printf '%s\n' "$*" >>"$FIXTURE_PUSH_LOG" ;;
  ls-remote) printf '%s\t%s\n' "$("$REAL_GIT" rev-parse "$3")" "$3" ;;
  *) exec "$REAL_GIT" "$@" ;;
esac
EOF
cat >"$STUBS/gh" <<'EOF'
#!/bin/sh
set -eu
case "$*" in
  'repo view heeh02/superconnect-private --json visibility --jq .visibility') printf '%s\n' "$FIXTURE_VISIBILITY" ;;
  'api repos/heeh02/superconnect-private/actions/permissions --jq .enabled') printf '%s\n' "$FIXTURE_ACTIONS" ;;
  'run list --repo heeh02/superconnect-private --commit '*) printf '%s\n' "$FIXTURE_RUN_COUNT" ;;
  *) printf 'unexpected-gh:%s\n' "$*" >&2; exit 91 ;;
esac
EOF
chmod 0755 "$STUBS/git" "$STUBS/gh"
run_push_fixture() {
  "$REAL_GIT" -C "$LINKED" remote set-url private "$1"
  FIXTURE_VISIBILITY="${2:-PRIVATE}" FIXTURE_ACTIONS="${3:-false}" FIXTURE_RUN_COUNT="${4:-0}" \
    FIXTURE_COMMON_DIR_FAILURE="${FIXTURE_COMMON_DIR_FAILURE:-0}" \
    FIXTURE_PUSH_LOG="$TMP_ROOT/push.log" PATH="$STUBS:$PATH" "$LINKED/tools/git/push-private-review-branch.sh"
}
run_push_fixture https://github.com/heeh02/superconnect-private.git
test "$(wc -l <"$TMP_ROOT/push.log" | tr -d ' ')" = 1 || fail push-count
rm -f "$TMP_ROOT/push.log"
if run_push_fixture https://github.com/heeh02/superconnect.git; then fail public-push-wrapper-accepted; fi
if "$LINKED/tools/git/install-private-push-guard.sh"; then fail public-install-accepted; fi
if run_push_fixture https://github.com/heeh02/superconnect-private.git PRIVATE true 0; then fail actions-enabled-accepted; fi
if run_push_fixture https://github.com/heeh02/superconnect-private.git PUBLIC false 0; then fail public-repository-accepted; fi
if run_push_fixture https://github.com/heeh02/superconnect-private.git PRIVATE false 1; then fail remote-run-accepted; fi
test ! -e "$TMP_ROOT/push.log" || fail negative-push-executed

# Identical hook bytes from another repository must still be rejected.
FOREIGN="$TMP_ROOT/foreign"
mkdir -p "$FOREIGN/tools/git/hooks"
cp "$HOOK" "$FOREIGN/tools/git/hooks/pre-push"
git -C "$FOREIGN" init -q
git -C "$FOREIGN" add tools
git -C "$FOREIGN" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm hook
FOREIGN_HOOKS_PATH="$FOREIGN/tools/git/hooks"
if command -v cygpath >/dev/null 2>&1; then
  FOREIGN_HOOKS_PATH="$(cygpath -m "$FOREIGN_HOOKS_PATH")"
fi
git -C "$LINKED" config core.hooksPath "$FOREIGN_HOOKS_PATH"
git -C "$LINKED" config --local --list | sort >"$TMP_ROOT/foreign.before"
if "$LINKED/tools/git/install-private-push-guard.sh"; then fail foreign-hook-accepted; fi
if run_push_fixture https://github.com/heeh02/superconnect-private.git; then fail foreign-push-accepted; fi
git -C "$LINKED" config --local --list | sort >"$TMP_ROOT/foreign.after"
cmp "$TMP_ROOT/foreign.before" "$TMP_ROOT/foreign.after" || fail foreign-hook-config-overwritten
test ! -e "$TMP_ROOT/push.log" || fail foreign-push-executed
git -C "$LINKED" config core.hooksPath "$TMP_ROOT/unrecognized-hooks"
if "$LINKED/tools/git/install-private-push-guard.sh"; then fail unknown-hook-accepted; fi
unrecognized_hooks="$(git -C "$LINKED" config --get core.hooksPath)"
expected_unrecognized_hooks="$TMP_ROOT/unrecognized-hooks"
test "$(normalized_path "$unrecognized_hooks")" = \
  "$(normalized_path "$expected_unrecognized_hooks")" || fail unknown-hook-overwritten
git -C "$LINKED" config core.hooksPath "$FIXTURE_REPO/tools/git/hooks"
if FIXTURE_COMMON_DIR_FAILURE=1 run_push_fixture https://github.com/heeh02/superconnect-private.git; then
  fail unavailable-common-directory-accepted
fi
test ! -e "$TMP_ROOT/push.log" || fail unavailable-common-directory-push-executed
printf '\n# changed outside the reviewed hook\n' >>"$FIXTURE_REPO/tools/git/hooks/pre-push"
if "$LINKED/tools/git/install-private-push-guard.sh" --verify; then fail modified-shared-hook-accepted; fi
if run_push_fixture https://github.com/heeh02/superconnect-private.git; then fail modified-hook-push-accepted; fi
test ! -e "$TMP_ROOT/push.log" || fail modified-hook-push-executed
cp "$HOOK" "$FIXTURE_REPO/tools/git/hooks/pre-push"
for index_flag in assume-unchanged skip-worktree; do
  git -C "$FIXTURE_REPO" update-index "--$index_flag" tools/git/hooks/pre-push
  git -C "$LINKED" update-index "--$index_flag" tools/git/hooks/pre-push
  printf '#!/bin/sh\nexit 0\n' >"$FIXTURE_REPO/tools/git/hooks/pre-push"
  printf '#!/bin/sh\nexit 0\n' >"$LINKED/tools/git/hooks/pre-push"
  if "$FIXTURE_REPO/tools/git/install-private-push-guard.sh" --verify; then fail hidden-primary-hook-accepted; fi
  if "$LINKED/tools/git/install-private-push-guard.sh" --verify; then fail hidden-linked-hook-accepted; fi
  if run_push_fixture https://github.com/heeh02/superconnect-private.git; then fail hidden-hook-push-accepted; fi
  test ! -e "$TMP_ROOT/push.log" || fail hidden-hook-push-executed
  git -C "$LINKED" config --unset core.hooksPath
  git -C "$LINKED" config --local --list | sort >"$TMP_ROOT/hidden.before"
  if "$LINKED/tools/git/install-private-push-guard.sh"; then fail hidden-hook-first-install-accepted; fi
  git -C "$LINKED" config --local --list | sort >"$TMP_ROOT/hidden.after"
  cmp "$TMP_ROOT/hidden.before" "$TMP_ROOT/hidden.after" || fail hidden-hook-config-mutated
  cp "$HOOK" "$FIXTURE_REPO/tools/git/hooks/pre-push"
  cp "$HOOK" "$LINKED/tools/git/hooks/pre-push"
  git -C "$FIXTURE_REPO" update-index "--no-$index_flag" tools/git/hooks/pre-push
  git -C "$LINKED" update-index "--no-$index_flag" tools/git/hooks/pre-push
  git -C "$LINKED" config core.hooksPath "$FIXTURE_REPO/tools/git/hooks"
done
git -C "$LINKED" switch -q -c main
if "$LINKED/tools/git/install-private-push-guard.sh"; then fail non-codex-install-accepted; fi
if run_push_fixture https://github.com/heeh02/superconnect-private.git; then fail non-codex-push-accepted; fi
test ! -e "$TMP_ROOT/push.log" || fail non-codex-push-executed
printf 'private_push_boundary_fixture:PASS:linked-worktree:primary-sibling-preserved:negatives-rejected\n'
