#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HOOKS_PATH="$ROOT/tools/git/hooks"
HOOK="$HOOKS_PATH/pre-push"

fail() {
  printf 'install-private-push-guard:%s\n' "$1" >&2
  exit 1
}

# Git for Windows may return C:/... from config while Bash resolves the same
# absolute path as /c/... . Normalize config paths before comparing or resolving.
posix_path() {
  local path="$1"
  if command -v cygpath >/dev/null 2>&1; then
    path="$(cygpath -u "$path")" || return 1
  fi
  case "$path" in
    /*) printf '%s\n' "$path" ;;
    *) return 1 ;;
  esac
}

canonical_directory() {
  local path
  path="$(posix_path "$1")" || return 1
  (cd "$path" 2>/dev/null && pwd -P)
}

VERIFY_ONLY=0
if test "$#" -eq 1 && test "$1" = --verify; then
  VERIFY_ONLY=1
else
  test "$#" -eq 0 || fail "arguments-not-supported"
fi
git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1 || fail "not-a-git-worktree"
branch="$(git -C "$ROOT" branch --show-current)"
case "$branch" in
  codex/*) ;;
  *) fail "codex-review-branch-required:$branch" ;;
esac
test -f "$HOOK" && test ! -L "$HOOK" && test -x "$HOOK" ||
  fail "tracked-hook-not-executable:$HOOK"
git -C "$ROOT" ls-files --error-unmatch tools/git/hooks/pre-push >/dev/null 2>&1 ||
  fail "untracked-caller-hook"
verify_hook_blob() {
  local expected actual
  expected="$(git -C "$1" rev-parse HEAD:tools/git/hooks/pre-push)" || fail "hook-head-unavailable"
  actual="$(git -C "$1" hash-object --no-filters "$2")" || fail "hook-bytes-unavailable"
  test -n "$expected" && test "$actual" = "$expected" || fail "hook-head-bytes-mismatch:$1"
}
# Read bytes directly: status/diff may trust assume-unchanged or skip-worktree.
# This check also applies to first-time installation, before any config write.
verify_hook_blob "$ROOT" "$HOOK"

remote_url="$(git -C "$ROOT" remote get-url --push private 2>/dev/null || true)"
case "$remote_url" in
  https://github.com/heeh02/superconnect-private.git|\
  git@github.com:heeh02/superconnect-private.git|\
  ssh://git@github.com/heeh02/superconnect-private.git)
    ;;
  *) fail "private-remote-url:$remote_url" ;;
esac

# A linked worktree may inherit the primary checkout's tracked hook. Accept it
# only when it belongs to this same Git repository and has the exact reviewed
# hook bytes. Never replace an unrecognized hook or change shared configuration
# just to point at the calling worktree.
common_dir() {
  local path
  path="$(git -C "$1" rev-parse --git-common-dir)" || return 1
  case "$path" in
    [A-Za-z]:/*) path="$(posix_path "$path")" || return 1 ;;
  esac
  case "$path" in /*) ;; *) path="$1/$path" ;; esac
  canonical_directory "$path"
}
existing_hooks="$(git -C "$ROOT" config --get core.hooksPath || true)"
if test -n "$existing_hooks"; then
  existing_hooks_posix="$(posix_path "$existing_hooks")" ||
    fail "existing-hooks-path:$existing_hooks"
  case "$existing_hooks_posix" in
    */tools/git/hooks) hook_owner="${existing_hooks_posix%/tools/git/hooks}" ;;
    *) fail "existing-hooks-path:$existing_hooks" ;;
  esac
  test -n "$hook_owner" || fail "existing-hooks-path:$existing_hooks"
  test -d "$existing_hooks_posix" && test ! -L "$existing_hooks_posix" ||
    fail "unsafe-hooks-directory"
  test -f "$existing_hooks_posix/pre-push" && test ! -L "$existing_hooks_posix/pre-push" &&
    test -x "$existing_hooks_posix/pre-push" || fail "unsafe-existing-hook"
  owner_root="$(git -C "$hook_owner" rev-parse --show-toplevel 2>/dev/null)" ||
    fail "foreign-hooks-repository"
  owner_root_canonical="$(canonical_directory "$owner_root")" ||
    fail "noncanonical-hooks-root"
  hook_owner_canonical="$(canonical_directory "$hook_owner")" ||
    fail "noncanonical-hooks-root"
  test "$owner_root_canonical" = "$hook_owner_canonical" ||
    fail "noncanonical-hooks-root"
  owner_common="$(common_dir "$hook_owner")" || fail "hooks-common-directory-unavailable"
  caller_common="$(common_dir "$ROOT")" || fail "caller-common-directory-unavailable"
  test -n "$owner_common" && test "$owner_common" = "$caller_common" ||
    fail "foreign-hooks-repository"
  git -C "$hook_owner" ls-files --error-unmatch tools/git/hooks/pre-push >/dev/null 2>&1 ||
    fail "untracked-existing-hook"
  verify_hook_blob "$hook_owner" "$existing_hooks_posix/pre-push"
  cmp -s "$existing_hooks_posix/pre-push" "$HOOK" || fail "existing-hook-policy-drift"
  HOOKS_PATH="$existing_hooks_posix"
elif test "$VERIFY_ONLY" -eq 1; then
  fail "tracked-private-hook-not-installed"
fi

if test "$VERIFY_ONLY" -eq 1; then
  printf 'private_push_guard:VERIFIED:branch=%s:hooks=%s\n' "$branch" "$HOOKS_PATH"
  exit 0
fi

if test -z "$existing_hooks"; then
  git -C "$ROOT" config --local core.hooksPath "$HOOKS_PATH"
fi
if test -z "$(git -C "$ROOT" config --get remote.pushDefault || true)"; then
  git -C "$ROOT" config --local remote.pushDefault private
fi
git -C "$ROOT" config --local "branch.$branch.remote" private
git -C "$ROOT" config --local "branch.$branch.pushRemote" private
git -C "$ROOT" config --local "branch.$branch.merge" "refs/heads/$branch"

configured_hooks="$(git -C "$ROOT" config --get core.hooksPath || true)"
configured_hooks_canonical="$(canonical_directory "$configured_hooks" 2>/dev/null || true)"
expected_hooks_canonical="$(canonical_directory "$HOOKS_PATH" 2>/dev/null || true)"
test -n "$configured_hooks_canonical" &&
  test "$configured_hooks_canonical" = "$expected_hooks_canonical" ||
  fail "hooks-path-not-installed"
test "$(git -C "$ROOT" config --local --get "branch.$branch.pushRemote")" = private ||
  fail "push-remote-not-installed"

printf 'private_push_guard:INSTALLED:branch=%s:remote=private:hooks=%s\n' \
  "$branch" "$HOOKS_PATH"
