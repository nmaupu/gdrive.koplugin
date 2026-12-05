# Non-blocking book-open sync Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Keep KOReader responsive while Drive syncs the newly opened book.

**Architecture:** `open_sync.lua` owns a cancelable two-phase background job, Drive reads/writes, and staged results. `main.lua` starts and invalidates the job and applies current results on the UI thread, reusing existing annotation and progress logic.

**Tech Stack:** KOReader LuaJIT, LuaSec/LuaSocket, `ffi/util.runInSubProcess`, LuaFileSystem, existing Neovim Lua tests.

**Spec:** `docs/superpowers/specs/2026-12-04-non-blocking-open-sync-design.md`

## Global Constraints

- Work in the existing uncommitted fork. Do not commit, push, create a branch, or deploy to the device.
- Keep the existing book-open/close settings and account/destination rules. No blocking fallback or new OS dependency.
- Workers receive paths and captured account/target data, never a live document. No staged credentials.

## Review Focus

- Failed lookup/download must not be interpreted as a missing annotation/vocabulary file.
- Cancelled or timed-out jobs must be reaped before removing staging; released jobs must never reschedule.
- Changes to reading position, annotations, or vocabulary during fetch must not be silently overwritten.
- Account switch, configuration reload, and book close before or during a job must not apply stale results.
- An upload changes the local sync baseline only on confirmed success and only to the sent snapshot.

### Task 1: Background transport and job lifecycle

**Files:** `open_sync.lua`, `network.lua`, `tests/open_sync_job.lua`, `tests/sync_lookup.lua`

**Interfaces:** `open_sync.start(options)`, `open_sync.cancel(owner?)`, `open_sync.isWriting(account, parent)`. Options carry an owner, current predicate, IO paths, pinned auth/target, and apply/commit callbacks. Worker results carry only non-credential metadata and use dedicated staging files.

- [x] Test delayed fetch/write, isolated staged results, strict failed lookup, no stale apply or cleanup before reap, and deadline cleanup.
- [x] Observe RED in `nvim --headless --clean -l tests/open_sync_job.lua` and `tests/sync_lookup.lua`.
- [x] Implement read/commit phases, explicit error return from `network.findFile`, and bounded worker polling with cleanup.
- [x] Run the worker test and the existing Lua suite; confirm GREEN.

### Task 2: Integrate book-open sync safely

**Files:** `main.lua`, `annotations.lua`, `gdrive_sync.lua`, `utils.lua`, `tests/auto_sync.lua`, `tests/open_sync_apply.lua`, `tests/profile_actions.lua`, `.github/workflows/release.yml`, `README.md`

**Interfaces:** `GDrive:startOpenSync(document, context, initial_position, is_current)` wires the job. Callbacks return staged upload choices or apply the upload acknowledgment. Open sync never invokes the old synchronous sync orchestration. Close and interactive conflict guards use the manager's write status for the pinned account and parent.

- [x] Test dispatch, late progress, live annotations, local database fingerprint (including WAL), successful/failed snapshots, and book/account cancellation.
- [x] Verify tests fail against baseline behavior.
- [x] Wire orchestration and verify the full suite. Package `open_sync.lua` and document the asynchronous open behavior and remaining synchronous calls.
- [x] Review the diff, run `git diff --check`, and run a release-package smoke test. The independent reviewer was unavailable; reviewed inline.
- [ ] Deploy and verify on the BOOX with the reader present.
