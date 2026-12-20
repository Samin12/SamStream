#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-only
# Review AIOStreams updates without resetting the fork or pushing anything.
set -euo pipefail
cd "$(dirname "$0")/../.."

fail() { printf '%s\n' "$*" >&2; exit 1; }
mode=${1:---check}
[[ $# -le 1 && ( "$mode" = --check || "$mode" = --merge ) ]] ||
    fail "Usage: apple/Tools/upstream.sh [--check | --merge]"

# Reject multiple URLs, credentials in URLs, and unexpected Git rewrites.
verify_repo() {
    local url=${1%.git} repo=$2
    case "$url" in
        "https://github.com/$repo"|"git@github.com:$repo"|"ssh://git@github.com/$repo") ;;
        *) fail "Expected GitHub repository $repo. Check your remotes before continuing." ;;
    esac
}

verify_repo "$(git remote get-url --all origin)" Samin12/SamStream
verify_repo "$(git remote get-url --push --all origin)" Samin12/SamStream
if ! git remote | grep -qx upstream; then
    git remote add -t main upstream https://github.com/Viren070/AIOStreams.git
    git remote set-url --push upstream DISABLED
fi
verify_repo "$(git remote get-url --all upstream)" Viren070/AIOStreams

fetch_main() {
    git fetch --no-tags --no-recurse-submodules --refmap= "$1" "refs/heads/main:refs/remotes/$1/main"
}
fetch_main upstream
main=$(git rev-parse --verify refs/heads/main)
tip=$(git rev-parse --verify refs/remotes/upstream/main)
base=$(git merge-base "$main" "$tip") ||
    fail "No common history found. Use a full clone of Samin12/SamStream."
count=$(git rev-list --count "$main..$tip")
printf 'AIOStreams %s · new commits relative to local main: %s\n' "${tip:0:12}" "$count"
[[ "$count" != 0 ]] || exit 0

git log -8 --format='%h %s' "$main..$tip"
paths=(packages/core/src/jellyfin packages/server/src/routes/jellyfin packages/server/src/app.ts
       packages/web/src/lib/jellyfin packages/web/src/lib/playback packages/web/src/lib/subtitles)
if git diff --quiet "$base" "$tip" -- "${paths[@]}"; then
    echo "No changes detected in the tracked Jellyfin and playback paths."
else
    echo "Review these Jellyfin and playback changes against the Swift and LG clients:"
    git diff --name-status "$base" "$tip" -- "${paths[@]}"
fi
tv_paths=(packages/smart-tv packages/webos packages/web packages/ui pnpm-lock.yaml)
if ! git diff --quiet "$base" "$tip" -- "${tv_paths[@]}"; then
    echo "LG webOS also shares the TV service, web client and UI. Review these changes:"
    git diff --stat=92,60,20 "$base" "$tip" -- "${tv_paths[@]}"
    echo "Before distributing, rebuild the LG package and run the tests in lg/README.md."
fi
[[ "$mode" = --merge ]] || exit 0

git diff --quiet "$base" "$tip" -- ':(icase)apple' ||
    fail "AIOStreams changed apple/. Review the overlap manually before merging."
git diff --quiet "$base" "$tip" -- ':(icase)lg' ':(icase)packages/web/src/samstream' ':(icase)packages/web/lingui.samstream.config.ts' ||
    fail "AIOStreams changed a SamStream LG directory or config. Review the overlap manually before merging."
fetch_main origin
[[ "$(git symbolic-ref -q HEAD)" = refs/heads/main && "$(git rev-parse HEAD)" = "$main" ]] ||
    fail "Start on local main to prepare a review branch."
[[ "$(git rev-parse refs/remotes/origin/main)" = "$main" ]] ||
    fail "Local main and origin/main differ. Reconcile them first."
working_tree=$(git status --porcelain --untracked-files=normal)
[[ -z "$working_tree" ]] ||
    fail "Save your changes first. The working tree must be clean."
command -v swift >/dev/null || fail "Install Xcode and select its toolchain to run the native tests."
branch="sync/aiostreams-${tip:0:12}"
if git show-ref --verify --quiet "refs/heads/$branch"; then
    fail "Review branch $branch already exists. Inspect it before starting another merge."
fi
git switch --no-track -c "$branch" "$main"
if ! git merge --no-ff --no-commit "$tip"; then
    fail "Merge stopped on $branch. Inspect git status, resolve conflicts, then run swift test --package-path apple. To cancel an in-progress merge, use git merge --abort."
fi
git diff --cached --quiet HEAD -- ':(icase)apple' ||
    fail "Native files changed during the merge. Inspect the staged diff before running any tests."
git diff --cached --quiet HEAD -- ':(icase)lg' ':(icase)packages/web/src/samstream' ':(icase)packages/web/lingui.samstream.config.ts' ||
    fail "SamStream LG files changed during the merge. Inspect the staged diff before running any tests."
swift test --package-path apple ||
    fail "Native tests failed on $branch. Fix and retest, or cancel with git merge --abort."
echo "Swift tests passed on $branch. Inspect git diff --cached, review API compatibility and test the LG package before publishing."
