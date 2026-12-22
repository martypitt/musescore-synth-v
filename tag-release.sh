#!/usr/bin/env bash
set -euo pipefail

###############################################################################
# tag-release
#
# Prepares and tags a release. Pushing the tag makes GitHub Actions run the
# tests, build the zip and publish a GitHub release (.github/workflows/build.yml).
#
#   • Checks the version does NOT start with "v" and the working tree is clean
#   • Checks the tag doesn't already exist (unless -f is used)
#   • Runs the tests
#   • Writes the version into the MuseScore plugin
#   • Commits the version bump and creates the git tag (moving it if -f is given)
#   • Optionally pushes the commit and tag to origin
#
# Usage:
#   ./tag-release.sh [-f] [-p] <release-version>
#
# Options:
#   -f    Force: allow moving an existing tag to the new commit
#   -p    Push:  push the commit and tag to origin after creating them
#
# Examples:
#   ./tag-release.sh 0.2.0        Tag 0.2.0 locally
#   ./tag-release.sh -p 0.2.0     Tag 0.2.0 and push, which publishes the release
###############################################################################

usage() {
  echo "Usage: $0 [-f] [-p] <release-version>"
  echo "  -f   force: allow existing tag to be moved"
  echo "  -p   push:  push commit and tag to origin"
  exit 1
}

FORCE=false
PUSH=false

while getopts ":fp" opt; do
  case "$opt" in
    f) FORCE=true ;;
    p) PUSH=true ;;
    *) usage ;;
  esac
done
shift $((OPTIND-1))

[ $# -eq 1 ] || usage
VERSION="$1"
cd "$(dirname "$0")"
PLUGIN=musescore/synthv_sync/synthv_sync.qml

if [[ "$VERSION" == v* ]]; then
  echo "❌ Version '${VERSION}' starts with 'v'. Please remove the prefix to maintain consistency."
  exit 1
fi
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]]; then
  echo "❌ Version '${VERSION}' is not of the form 1.2.3."
  exit 1
fi

if ! git diff --quiet || ! git diff --cached --quiet; then
  echo "❌ Working tree has uncommitted changes. Commit or stash first."
  exit 1
fi

if git rev-parse -q --verify "refs/tags/${VERSION}" >/dev/null 2>&1; then
  if [ "$FORCE" = false ]; then
    echo "❌ Tag '${VERSION}' already exists. Use -f to move it."
    exit 1
  else
    echo "⚠️  Tag '${VERSION}' exists and will be moved (force)."
  fi
fi

echo "▶ Running tests"
node test/core_test.js
lua test/sync_test.lua

echo "▶ Setting plugin version to ${VERSION}"
perl -pi -e 's/^(\s*version: ")[^"]*(")$/${1}'"${VERSION}"'${2}/' "$PLUGIN"
if ! grep -q "^ *version: \"${VERSION}\"$" "$PLUGIN"; then
  echo "❌ Could not set the version in ${PLUGIN}."
  exit 1
fi

if ! git diff --quiet; then
  git add "$PLUGIN"
  git commit -q -m "Release ${VERSION}"
  echo "✔ Committed version bump"
else
  echo "✔ Plugin already at ${VERSION}; nothing to commit"
fi

if [ "$FORCE" = true ]; then
  git tag -f "$VERSION"
else
  git tag "$VERSION"
fi
echo "✔ Tagged ${VERSION}"

if [ "$PUSH" = true ]; then
  BRANCH=$(git rev-parse --abbrev-ref HEAD)
  git push origin "$BRANCH"
  if [ "$FORCE" = true ]; then
    git push -f origin "$VERSION"
  else
    git push origin "$VERSION"
  fi
  echo "✔ Pushed. GitHub Actions will publish the release."
else
  echo "Not pushed. To publish: git push origin $(git rev-parse --abbrev-ref HEAD) && git push origin ${VERSION}"
fi
