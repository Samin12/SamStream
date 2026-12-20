# Keeping SamStream current

SamStream shares Git history with [AIOStreams](https://github.com/Viren070/AIOStreams). The native Apple client lives under `apple/`. The [LG package](../lg/README.md) builds from the shared web client with a separate SamStream mode. Check for updates from the root of a full clone of `Samin12/SamStream`.

```sh
apple/Tools/upstream.sh --check
```

This fetches the current AIOStreams `main` and compares it with local `main`. It lists recent pending commits and highlights changes to the Jellyfin API, playback, subtitles, shared UI and TV packages. It adds a fetch-only `upstream` remote on a fresh clone. It leaves your working files and branches alone. Checks run on demand.

## Bring in updates

1. Start on a clean `main` matching `origin/main`. Use `git pull --ff-only origin main` if the local branch is behind.
2. Run `apple/Tools/upstream.sh --merge` on a Mac with Xcode. This creates a local `sync/aiostreams-<revision>` branch, stages the merge and runs `swift test --package-path apple`. It stops for review before any commit or push. A change from upstream under `apple/`, `lg/`, `packages/web/src/samstream/` or the LG catalog config requires manual integration.
3. Inspect `git diff --cached --stat` and compare highlighted files with [the Swift client](Sources/Network) and [fixture tests](Tests/NetworkTests.swift). Check Quick Connect, response fields, stream selection, subtitles, and progress reporting against the server. A successful merge alone cannot update the Swift implementation when an API changes.
4. Resolve conflicts on the review branch, stage only reviewed changes and rerun the tests. Review any inherited release workflows before pushing. Build both Xcode schemes and exercise the offline demo. Follow [the LG build and tests](../lg/README.md#build-and-test) to check the new shared web client, the TV service and the packaged app. Confirm the server still supports your apps before shipping.
5. After review, commit the merge and integrate the branch into the fork with a merge commit or fast-forward. Keep the upstream commits in history so future checks recognize them. Rebuild and distribute new native versions separately.

To abandon an in-progress merge on the review branch, use `git merge --abort` and `git switch main`. The review branch remains for inspection. The script never overwrites an existing branch. It does not update a hosted server, sign apps, publish builds or change viewer settings.

Run `apple/Tools/test-upstream.sh` to exercise the sync safeguards with isolated local Git repositories and a stub test runner. These checks do not contact GitHub.
