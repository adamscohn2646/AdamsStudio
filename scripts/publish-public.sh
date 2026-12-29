#!/usr/bin/env bash
# Publishes a clean, single-commit release snapshot from the current private branch HEAD
# to the `public` GitHub remote without exposing private commit history.
#
# Usage:
#   ./scripts/publish-public.sh <tag> [commit-message] [--skip-tests]
#
# Example:
#   ./scripts/publish-public.sh v0.4.0 "Adam's Studio v0.4.0 — Initial public release"
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <tag> [commit-message] [--skip-tests]"
  echo "Example: $0 v0.4.0 \"Adam's Studio v0.4.0 — Initial public release\""
  exit 1
fi

TAG="$1"
shift
MESSAGE="Adam's Studio $TAG"
SKIP_TESTS=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-tests)
      SKIP_TESTS=1
      shift
      ;;
    *)
      MESSAGE="$1"
      shift
      ;;
  esac
done

# 1. Verify git remote and clean working tree
if ! git remote get-url public >/dev/null 2>&1; then
  echo "ERROR: No 'public' git remote configured."
  echo "Run: git remote add public https://github.com/<owner>/<repo>.git"
  exit 1
fi

if ! git diff-index --quiet HEAD --; then
  echo "ERROR: Working tree has uncommitted changes. Commit or stash them before publishing."
  exit 1
fi

if [[ -n "$(git ls-files --others --exclude-standard)" ]]; then
  echo "ERROR: Untracked files present. Commit, remove, or .gitignore them before publishing."
  exit 1
fi

# 2. Privacy & portability audit across all tracked files
echo "==> Running privacy & hardcoded-path audit on tracked files..."
TRACKED_FILES="$(git ls-files)"
AUDIT_PATTERN='/Users/[A-Za-z0-9._-]+|\.gemini/antigravity|BEGIN [A-Z ]*PRIVATE KEY'
if git grep -n -E "$AUDIT_PATTERN" -- ':!scripts/publish-public.sh'; then
  echo "ERROR: Found hardcoded user path or sensitive pattern in tracked files (see above)."
  exit 1
fi
echo "==> Audit passed!"

# 3. Unit test gate
if [[ "$SKIP_TESTS" == "0" ]]; then
  echo "==> Running swift test..."
  swift test
else
  echo "==> Skipping tests (--skip-tests)."
fi

# 4. Build clean squashed commit from HEAD tree (zero private history)
TREE_SHA="$(git rev-parse 'HEAD^{tree}')"
PUBLIC_URL="$(git remote get-url public)"
echo "==> Preparing release commit for $PUBLIC_URL ($TAG)..."

if git ls-remote --exit-code --heads public main >/dev/null 2>&1; then
  git fetch public main
  PARENT_SHA="$(git rev-parse FETCH_HEAD)"
  PARENT_TREE="$(git rev-parse 'FETCH_HEAD^{tree}')"
  if [[ "$PARENT_TREE" == "$TREE_SHA" ]]; then
    echo "Nothing new to publish: public/main already matches HEAD tree."
    exit 0
  fi
  RELEASE_COMMIT="$(git commit-tree "$TREE_SHA" -p "$PARENT_SHA" -m "$MESSAGE")"
else
  RELEASE_COMMIT="$(git commit-tree "$TREE_SHA" -m "$MESSAGE")"
fi

echo "==> Pushing commit $RELEASE_COMMIT to public/main..."
git push public "$RELEASE_COMMIT:refs/heads/main"

echo "==> Pushing release tag $TAG to public..."
TAG_OBJ="$(git mktag <<EOF
object $RELEASE_COMMIT
type commit
tag $TAG
tagger $(git var GIT_COMMITTER_IDENT)

$MESSAGE
EOF
)"
git push public "$TAG_OBJ:refs/tags/$TAG"

echo "==> Published $TAG to $PUBLIC_URL (commit $RELEASE_COMMIT)"
