# Batch Drive Downloads Implementation Plan

> **For agentic workers:** Use executing-plans and test-driven-development. Keep changes in the current repository without committing or publishing.

**Goal:** Select files in one Drive folder, choose the local destination once, and download without blocking KOReader. Show the current file counter and an independent file progress bar.

**Architecture:** Fetch Drive pages in the existing KOReader subprocess helper. Browse keeps selection in its folder menu, and passes the selected files in displayed order to the same destination dialog as single downloads. A single queue in `download.lua` runs one staged transfer at a time.

**Tech Stack:** LuaJIT, native KOReader menus, timers, `ProgressWidget` and subprocesses, Neovim Lua tests.

## Global Constraints

- Select files only in the current folder; no recursion. Select all includes subsequent Drive API result pages.
- Batch mode skips existing paths (including name collisions within the batch); single downloads retain overwrite confirmation.
- Each current file has its own bar when Drive supplies a size, or a byte count otherwise. Cancellation keeps earlier files and prevents later files from starting. Only a published file remembers the destination.
- Pin the Drive profile to the Browse session, and never retry or retarget to a different profile implicitly.

## Review Focus

- Drive page token encoding, partial-result failures, and repeated cursors.
- UI selection survives page refreshes but not folder/profile changes.
- No overlapping downloads, no publish of canceled/partial files, and existing files not overwritten by a batch.
- Known-size → unknown-size progress transition and skipped/failed totals.

### Task 1: Drive listing and selection

- [x] Add failing tests to `tests/browse_order.lua` for continuation, natural order, and failed pages, and to `tests/browse_selection.lua` for folder-local selection.
- [x] Implement paginated `network.listFiles(token, folder_id)`, background listing, and `GDrive:showBrowseMenu(context, folder_id, folder_name, files)`.
- [x] Extend the existing destination confirmation to accept a batch. Run the tests and verify that individual downloads still require confirmation on overwrite.

### Task 2: Sequential downloads and release checks

- [x] Add failing batch-worker behavior tests to `tests/download_job.lua`.
- [x] Implement `download.startBatch(files, directory, auth, on_saved, is_current)`. Route single and batch through the same staging/polling lifecycle, resetting the display per file.
- [x] Run all Lua tests and `git diff --check`; update the README.
- [ ] Try a known-size batch on the BOOX after deploying.
