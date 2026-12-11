#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
REMOTE=private
REPOSITORY=heeh02/superconnect-private
HOOKS_PATH="$ROOT/tools/git/hooks"

fail() {
  printf 'push-private-review-branch:%s\n' "$1" >&2
  exit 1
}

test "$#" -eq 0 || fail "arguments-not-supported"
command -v git >/dev/null 2>&1 || fail "git-missing"
command -v gh >/dev/null 2>&1 || fail "gh-missing"
cd "$ROOT"

branch="$(git branch --show-current)"
case "$branch" in
  codex/*) ;;
  *) fail "codex-review-branch-required:$branch" ;;
esac
test -z "$(git status --porcelain)" || fail "worktree-not-clean"
source_sha="$(git rev-parse HEAD)"
case "$source_sha" in
  *[!0-9a-f]*) fail "source-sha" ;;
esac
case "${#source_sha}" in
  40|64) ;;
  *) fail "source-sha-length" ;;
esac

remote_url="$(git remote get-url --push "$REMOTE")"
case "$remote_url" in
  https://github.com/heeh02/superconnect-private.git|\
  git@github.com:heeh02/superconnect-private.git|\
  ssh://git@github.com/heeh02/superconnect-private.git)
    ;;
  *) fail "private-remote-url:$remote_url" ;;
esac
"$ROOT/tools/git/install-private-push-guard.sh" --verify >/dev/null ||
  fail "tracked-private-hook-not-installed"
HOOKS_PATH="$(git config --get core.hooksPath)"
test "$(git config --get "branch.$branch.remote" || true)" = "$REMOTE" ||
  fail "branch-remote-not-private"
test "$(git config --get "branch.$branch.pushRemote" || true)" = "$REMOTE" ||
  fail "branch-push-remote-not-private"
test -x "$HOOKS_PATH/pre-push" || fail "tracked-private-hook-not-executable"

visibility="$(gh repo view "$REPOSITORY" --json visibility --jq '.visibility')"
test "$visibility" = PRIVATE || fail "repository-not-private:$visibility"
actions="$(gh api "repos/$REPOSITORY/actions/permissions" --jq '.enabled')"
test "$actions" = false || fail "github-actions-enabled"
run_count="$(gh run list --repo "$REPOSITORY" --commit "$source_sha" \
  --json databaseId,status,conclusion,workflowName,url --jq 'length')"
test "$run_count" = 0 || fail "pre-push-github-runs:$run_count"

git push --porcelain "$REMOTE" "refs/heads/$branch:refs/heads/$branch"
remote_sha="$(git ls-remote "$REMOTE" "refs/heads/$branch" | awk 'NR == 1 {print $1}')"
test "$remote_sha" = "$source_sha" ||
  fail "remote-sha-mismatch:expected=$source_sha:actual=$remote_sha"

actions="$(gh api "repos/$REPOSITORY/actions/permissions" --jq '.enabled')"
test "$actions" = false || fail "post-push-github-actions-enabled"
run_count="$(gh run list --repo "$REPOSITORY" --commit "$source_sha" \
  --json databaseId,status,conclusion,workflowName,url --jq 'length')"
test "$run_count" = 0 || fail "post-push-github-runs:$run_count"

printf 'private_push:PASS:branch=%s:sha=%s:actions=false:runs=0\n' \
  "$branch" "$source_sha"
