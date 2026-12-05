# Background Drive Downloads Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Keep KOReader responsive while transferring a file selected in Google Drive Browse, with progress and a working Cancel button.

**Architecture:** A KOReader subprocess streams the file to a uniquely reserved staging directory beside the destination. The UI polls staged bytes, reaps the worker, and publishes the file only after explicit worker success. Sync keeps its existing API and behavior.

**Tech Stack:** Lua/LuaJIT, LuaSec/LuaSocket, KOReader `ffi/util`, `UIManager`, `ButtonDialog`, and `ProgressWidget`; headless Neovim LuaJIT for local tests.

**Spec:** Approved download behavior in chat; summarized in Global Constraints below.

## Global Constraints

- Browse downloads only; leave annotation, progress, and vocabulary sync and profile configuration untouched.
- Use KOReader's child-process API; don't require another executable or Lua module.
- With a nonzero Drive file size, show a progress bar; when size is unavailable, show bytes downloaded without guessing a total. A zero-byte file can finish normally.
- Keep Cancel responsive; cancel or failure removes staging data without replacing any pre-existing file. Do not retain partial downloads for resuming.
- Show a pre-download dialog with the file name and destination, plus Choose folder, Cancel, and Download. Use KOReader's native directory picker, start in the configured default, and use the selected folder for this download only. Ask before replacing an existing file. No commits or pushes.

## Review Focus

- Chunked or very large bodies: do not accumulate all bytes in memory or wait for the full body to begin saving.
- HTTP errors, interrupted streams, and write failures: no success marker or destination replacement.
- Cancel races with worker completion: a cancelled transfer must not publish, even if the worker has finished but the UI has not yet finalized it.
- Worker cannot start, staging directory is unwritable, or rename fails: report failure and clean up without taking down KOReader.
- Expired OAuth token: refresh in the child so the transfer path doesn't perform HTTP on the main thread; never write credentials to staging files or messages.

### Task 1: Stream Drive media

**Files:** `network.lua`, `tests/download_network.lua`

**Produces:** `network.downloadFileStream(access_token, file_id, staging_path, expected_size) -> boolean`; only the worker uses this helper. When available, use the Drive listing size as a fallback if the response omits Content-Length. Leave `downloadFileSync` unchanged.

- [ ] Write `tests/download_network.lua` with a fake HTTPS request that emits chunks into a real temporary file. Assert the first chunk reaches the sink before the response returns and the final file is byte-identical. Assert false for a non-200 response, a connection error after a chunk, and an unwritable path. Cover a successful empty response.
- [ ] Run `nvim --headless --clean -l tests/download_network.lua` from the fork root; verify failure because `downloadFileStream` does not exist.
- [ ] Implement `downloadFileStream` using the Drive media endpoint and an HTTPS sink writing to an open file. Check request, write, and close results; return true only for HTTP 200 and a closed, successfully written file. Do not publish, remove, or interpret the staging file here.
- [ ] Re-run the network test; verify pass.

### Task 2: Run and show the cancellable download

**Files:** new `download.lua`, `tests/download_job.lua`, and `tests/download_picker.lua`; modify `main.lua`, `.github/workflows/release.yml`, and `README.md`.

**Consumes:** `network.downloadFileStream`. **Produces:** `download.start(file, dest_path, auth)`, where `file` has `id`, `name`, and optional Drive `size`, and `auth` is the current OAuth settings snapshot (client ID/secret, refresh token, cached access token, expiry).

- [ ] Write `tests/download_job.lua` using a controlled worker and KOReader UI/scheduler doubles plus real temp files. Assert that starting returns before the worker runs; writing half of a known-size body updates the progress bar; an unknown size shows a byte count; and only collected success creates/replaces the final file. Assert an expired token is refreshed in the worker. Cover cancellation both mid-stream and after worker success but before finalization, unsuccessful workers, spawn failure, unavailable staging directory, and rename failure. In each failure case, assert the pre-existing destination is unchanged and no staging directory remains.
- [ ] Run `nvim --headless --clean -l tests/download_job.lua` from the fork root; verify failure because `download.lua` does not exist.
- [ ] Implement `download.start`. Reserve a unique staging subdirectory alongside the target with `lfs.mkdir`; the worker writes the body and creates a success marker only after closing the body successfully. Start it with `ffi/util.runInSubProcess`; resolve cached or fresh OAuth in the worker. The parent polls file size and `isSubProcessDone` with `UIManager:scheduleIn` (nonblocking wait), and uses `terminateSubProcess` on Cancel. Reap the process before cleanup. Rename from staging in the parent only if the worker marked success and the job wasn't cancelled. Use a modal KOReader `ButtonDialog` with explicit Cancel, show progress via `ProgressWidget` and/or byte count as appropriate, and report success or failure. Don't start a second concurrent transfer from the dialog.
- [ ] Write `tests/download_picker.lua` to check that opening a download shows a dialog without starting a worker; choosing a directory updates the displayed path without starting a worker or changing the configured default; pressing Download passes the selected path to `download.start`; cancelling starts no transfer; and an existing destination requires confirmation. Run it before the UI change and observe failure.
- [ ] In `main.lua`, have `GDrive:download` show a KOReader `ButtonDialog` and use `PathChooser` in directory-only mode, matching Cloud Storage. Route the confirmed download to `download.start`; preserve existing filename sanitization and the configured default. Do not call the synchronous token/download path from that action. Include `download.lua` in the workflow's explicit release file list and document the dialog and cancellation in `README.md`.
- [ ] Run the three Lua tests again, inspect `git diff --check`, and check that all changed and new Lua files load. When a KOReader device is available, pick a folder, test a large download, cancel mid-transfer, and confirm the successful file opens and no partial file remains. Clearly report which checks were only run against test doubles.
