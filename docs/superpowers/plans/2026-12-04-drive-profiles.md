# Google Drive Profiles Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remember an active Browse/sync profile, safely switch between Google accounts, and keep configuration and tokens outside the plugin directory.

**Architecture:** A data-only configuration module loads `config.json` and account credential pairs from the KOReader data directory. The plugin binds actions to an active profile and account context; session tokens, destination IDs, and annotation merge snapshots are isolated rather than shared globally.

**Tech Stack:** Lua/LuaJIT, existing KOReader JSON/UI APIs and Drive endpoints, headless Neovim Lua tests.

**Spec:** Approved chat layout and behavior, summarized below.

## Global Constraints

- Use `<koreader-data>/gdrive/config.json` and `<koreader-data>/gdrive/accounts/<account>/client_id.json` plus `refresh_token.txt`. Omitted account means `default`. Never read profile data or credentials from the plugin directory or root-level legacy files.
- `config.json` maps profile names under `profiles`. Each profile optionally supplies `account`, `folder_id`, and boolean `sync_in_profile_folder`. No config on a fresh install means one implicit Default profile opening My Drive.
- Remember the selected profile. If configuration is malformed, the selected profile disappears, or its credentials are missing, do not browse or sync under another account as a fallback.
- Default sync destination is `My Drive/KOReader_Sync` for the selected account. With `sync_in_profile_folder: true`, sync beneath the profile's `folder_id` instead. Keep book-close sync opt-in.
- Replace credential import buttons with **Reload configuration**. Let users select an active profile in the Google Drive menu and test the selected account from Settings. Do not persist new OAuth secrets alongside KOReader preferences.
- Keep Browse sort and background download behavior. Document manual migration from the old layout. Do not commit or push.

## Review Focus

- Invalid JSON, non-string IDs, account traversal attempts, or a missing credential half must not trigger fallback.
- Switching accounts, changing credential files and reloading, or removing the active profile must not reuse stale access tokens or Drive IDs.
- Delayed open sync, token refresh, or a download picker must not retarget an action to a newly selected account.
- Two Browse profiles on one account share its root sync by default; opt-in folder sync and distinct accounts must not reuse root destination IDs or merge snapshots.
- No-config use and old settings migration must not require UI imports or overwrite credential files.

### Task 1: Load configuration and account pairs

**Files:** `profiles.lua`, `tests/profile_config.lua`.

- [ ] Write filesystem tests for implicit Default, sorted names, account defaults, explicit sync routing, valid Desktop/Web JSON, rejected unsafe names, missing/bad files, and no legacy-file fallback. Run red with `nvim --headless --clean -l tests/profile_config.lua`.
- [ ] Implement `profiles.load(data_dir) -> config | nil, error` and `profiles.loadCredentials(data_dir, account) -> auth | nil, error`, using the approved data root. Reject invalid types and path components. Return useful, non-secret errors. Re-run green.

### Task 2: Connect profile state, actions, and settings

**Files:** `main.lua`, `network.lua`, `gdrive_sync.lua`, `tests/profile_actions.lua`; adapt existing picker/auto-sync tests to account-aware routing.

- [ ] Write red integration tests covering profile selection, reload, browse and download account selection, root versus opt-in sync lookup, stale callbacks, credential errors, and distinct annotation cache paths.
- [ ] Persist only preferences and active profile name. Load credentials with the config module and keep an in-memory session per account. Bind Browse, download, open/close sync, progress and vocabulary to that session and the selected profile. Ignore queued actions if the context changed. Replace separate loaders with Reload and add a cancellable connection check via KOReader's subprocess helper.
- [ ] Look up or create `KOReader_Sync` using its explicit selected parent, and cache ID per account and parent. Namespace annotation cache files by account and actual sync folder ID. Do not use the unscoped legacy snapshot for new destinations.
- [ ] Run new and existing tests green.

### Task 3: Package and document the new layout

**Files:** `README.md`, `.github/workflows/release.yml`.

- [ ] Add the profile module to the release archive and document a migration, example config, profile selection, reload, connection test, and sync routing/privacy. Retain the current OAuth troubleshooting instructions.
- [ ] Run every `tests/*.lua` with headless Neovim, check Lua syntax and `git diff --check`, and verify both download and profile modules are staged for packaging. Report that account authorization and navigation still require on-device testing.
