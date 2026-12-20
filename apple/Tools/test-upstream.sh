#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-only
# Exercise upstream.sh on local fixture repositories. No GitHub or Xcode access.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p .local/upstream-test
export LAB
LAB=$(mktemp -d "$PWD/.local/upstream-test/case.XXXXXX")
mkdir "$LAB/bin"
cp apple/Tools/upstream.sh "$LAB/upstream.sh"
cd "$LAB"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file
export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
export GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
export LOCAL_GIT
LOCAL_GIT=$(command -v git)
cat > bin/git <<'STUB'
#!/bin/bash
set -eu
case "$1" in
    fetch)
        [[ "$5" = upstream || "$5" = origin ]] || exit 91
        exec "$LOCAL_GIT" fetch "$2" "$3" "$4" "$LAB/$5" "$6" ;;
    push) echo "Unexpected push" >&2; exit 92 ;;
    *) exec "$LOCAL_GIT" "$@" ;;
esac
STUB
cat > bin/swift <<'STUB'
#!/bin/bash
[[ "$*" = 'test --package-path apple' ]] || exit 93
echo ran >> "$LAB/tests"
exit "${MOCK_TEST_STATUS:-0}"
STUB
chmod +x bin/git bin/swift
export PATH="$LAB/bin:$PATH"

expect_failure() {
    local expected=$1 output
    shift
    if output=$("$@" 2>&1); then echo "Unexpected success: $*" >&2; exit 1; fi
    [[ "$output" == *"$expected"* ]] || { echo "$output" >&2; exit 1; }
}

git init -q -b main upstream
mkdir -p upstream/packages/server/src/routes/jellyfin
mkdir -p upstream/packages/smart-tv/webos-service
echo first > upstream/packages/smart-tv/webos-service/service.js
echo first > upstream/packages/server/src/routes/jellyfin/users.ts
git -C upstream add .
git -C upstream commit -qm 'AIOStreams baseline'
git clone -q upstream origin
mkdir -p origin/apple/Tools
cp upstream.sh origin/apple/Tools/
echo native > origin/apple/Package.swift
echo fork > origin/NOTICE.md
git -C origin add .
git -C origin commit -qm 'Native client'
git clone -q origin local
cd local
tool=apple/Tools/upstream.sh
git remote set-url origin git@github.com:Samin12/SamStream.git
start=$(git rev-parse HEAD)
[[ "$("$tool")" == *'new commits relative to local main: 0'* ]]
[[ "$(git remote get-url --push upstream)" = DISABLED ]]
git remote set-url --push origin https://github.com/Viren070/AIOStreams.git
expect_failure "Expected GitHub repository Samin12/SamStream" "$tool" --merge
git remote set-url --push origin https://github.com/Samin12/SamStream.git
git remote set-url upstream https://github.com/example/unexpected.git
expect_failure "Expected GitHub repository Viren070/AIOStreams" "$tool" --check
git remote set-url upstream https://github.com/Viren070/AIOStreams.git

echo updated >> "$LAB/upstream/packages/server/src/routes/jellyfin/users.ts"
echo updated >> "$LAB/upstream/packages/smart-tv/webos-service/service.js"
git -C "$LAB/upstream" commit -qam 'Change API fixture'
report=$("$tool" --check)
[[ "$report" == *"new commits relative to local main: 1"* && "$report" == *"jellyfin/users.ts"* ]]
[[ "$report" == *"webos-service/service.js"* && "$report" == *"lg/README.md"* ]]
[[ "$(git rev-parse HEAD)" = "$start" && -z "$(git status --porcelain)" ]]
echo dirty >> apple/Package.swift
expect_failure "working tree must be clean" "$tool" --merge
git restore apple/Package.swift
git switch -qc feature
expect_failure "Start on local main" "$tool" --merge
git switch -q main

"$tool" --merge
[[ "$(git branch --show-current)" = sync/aiostreams-* && -s "$LAB/tests" ]]
[[ "$(git rev-parse main)" = "$start" && "$(git rev-parse HEAD)" = "$start" ]]
[[ "$(git rev-parse MERGE_HEAD)" = "$(git -C "$LAB/upstream" rev-parse HEAD)" ]]
git diff --quiet --cached HEAD -- apple/
git commit -qm 'Reviewed upstream merge'
git switch -q main
git merge --ff-only --quiet - >/dev/null
[[ "$("$tool" --check)" == *"new commits relative to local main: 0"* ]]

echo data > "$LAB/upstream/README.md"
git -C "$LAB/upstream" add .
git -C "$LAB/upstream" commit -qm 'Non-API update'
expect_failure "origin/main differ" "$tool" --merge
git -C "$LAB/origin" fetch -q "$LAB/local" main
git -C "$LAB/origin" merge -q --ff-only FETCH_HEAD
MOCK_TEST_STATUS=1 expect_failure "Native tests failed" "$tool" --merge
git merge --abort
git switch -q main
expect_failure "already exists" "$tool" --merge
echo upstream > "$LAB/upstream/NOTICE.md"
git -C "$LAB/upstream" add .
git -C "$LAB/upstream" commit -qm 'Conflicting notice'
expect_failure "Merge stopped" "$tool" --merge
[[ "$(git diff --name-only --diff-filter=U)" = NOTICE.md ]]
git merge --abort
git switch -q main
mkdir "$LAB/upstream/lg"
echo overlap > "$LAB/upstream/lg/README.md"
git -C "$LAB/upstream" add .
git -C "$LAB/upstream" commit -qm 'LG tree overlap'
expect_failure "AIOStreams changed a SamStream LG directory" "$tool" --merge
[[ "$(git branch --show-current)" = main && -z "$(git status --porcelain)" ]]
mkdir "$LAB/upstream/apple"
echo overlap > "$LAB/upstream/apple/new-file"
git -C "$LAB/upstream" add .
git -C "$LAB/upstream" commit -qm 'Native tree overlap'
expect_failure "AIOStreams changed apple/" "$tool" --merge
[[ "$(git branch --show-current)" = main && -z "$(git status --porcelain)" ]]
echo "Upstream fixture checks passed."
