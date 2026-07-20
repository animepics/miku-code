# Handoff: codex-style thread system (new-thread empty state + folder picker + persistence)

## Context snapshot (survives compaction)
- Repo: ~/Desktop/khope/mikucode on branch main @ 97b6993 (origin animepics/miku-code + 3 local commits, NOT pushed). Build/test: 177/177 green, -warnings-as-errors.
- Architecture: idle Miku = transparent MikuPanel (desktop level). Workspace = standard NSWindow (WorkspaceWindow.swift: titled/resizable/fullScreenPrimary, traffic lights over bubble header via ignoresSafeArea + tall titlebar accessory). MikuPanelCoordinator owns both + WorkspaceSessionStore (Sources/MikuCodeApp/Agent/WorkspaceSessionStore.swift): sessions = WorkspaceSessionEntry(id, createdAt, TerminalSessionModel, AgentWorkspaceModel, title from first prompt); implements PresentationTerminalLifecycle (start/stop all).
- AgentWorkspaceView: left SessionSidebar (212pt, SESSIONS + "+"), centered welcome, Codex-Desktop composer (bright card, multi-line, chips via Menu .menuStyle(.button).buttonStyle(.plain), circular send). Run lifecycle per session (tcgetpgrp + 500ms grace). Terminal persistence: TerminalSessionPersistence (single snapshot file today).
- Verification rules: NO synthetic clicks/keys while user is active (one landed in Discord). Never run build-app.sh while app runs (bundle rm-rf hangs launching process in _CFBundleCreate). `open` may stall in Gatekeeper after rebuild; raw binary launch works. pkill name: MikuCodeApp. User displays: built-in 1728x1117 primary + external 1920x1080 at (1728,189).

## User requirements this round
1. Empty state (no sessions, or none selected): CENTERED "New thread" affordance replacing the welcome block — big new-thread button + working-directory row: shows the chosen folder path, or a "폴더 선택(Choose folder…)" button when unset (NSOpenPanel, directories only). Creating starts the thread in that folder.
2. Per-session working directory: each thread has its own cwd — PTY shell must start there (TerminalSessionModel/PTYProcess start directory; today defaults to ~/Desktop per DESIGN), agent runs execute in it. Show the folder (abbreviated, e.g. ~/path) in the sidebar row and/or header.
3. Session persistence like Codex desktop threads: sessions survive app restart — persist metadata (id, title, createdAt, workingDirectory, provider/approval, submitted prompts) + per-session terminal snapshot; restore the list on launch, restore selection; PTYs start lazily (on open/selection), not all at once. Storage: ~/Library/Application Support/MikuCode/sessions/ (JSON per session or one index) reusing/extending TerminalSessionPersistence for per-session snapshots.
4. Study (read-only) how codex CLI stores its sessions (~/.codex/sessions rollout files) for naming/shape inspiration only — do NOT import or touch codex's files.

## Acceptance
- swift build/test -warnings-as-errors fully green; new tests: store persistence round-trip (save→load), lazy PTY start, working-directory plumbed to PTY spawn, empty-state model logic.
- Restart simulation test: create sessions → serialize → new store instance loads same list/titles/cwd.
- No regressions to run gating, sidebar switching, presentation lifecycle.
