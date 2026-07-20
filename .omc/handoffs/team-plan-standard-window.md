# Handoff: team-plan(standard-window rearchitecture) → team-exec

User decision (overrides DESIGN.md single-panel contract): the presented workspace must be a
STANDARD macOS window; only the background is transparent (outside the bubble and behind Miku).

## Target architecture
- Idle companion: existing transparent MikuPanel + OverlayHitTestView stays (desktop-level Miku, hover, click-to-open).
- Workspace: new `WorkspaceWindow: NSWindow` (NOT NSPanel):
  - styleMask [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
  - titleVisibility .hidden, titlebarAppearsTransparent, isOpaque=false, backgroundColor=.clear
  - collectionBehavior [.fullScreenPrimary] → native green-button fullscreen
  - Standard traffic lights REPOSITIONED to the bubble's top-left inside the header (standardWindowButton frames moved on layout/resize; header reserves ~76pt leading)
  - Window frame ≈ bubble+Miku composition (PresentationLayout), natively draggable (titlebar strip) and resizable; min size enforced
  - Delegate windowShouldClose → return-to-idle (never quits); Cmd-W same path
- Window content: NSHostingView with the active-surface SwiftUI (AgentWorkspaceView + Miku right rail + veil removed — transparency instead)
- Coordinator: open = panel orderOut + window makeKeyAndOrderFront + NSApp.activate; close = window orderOut + panel returns (floating → desktop on deactivate)
- Keep AgentWorkspaceView internals as-is (composer, pills, terminal); remove reliance on sendEvent activation hack for the workspace (standard window activates normally). Keep custom TerminalResizeHandles only if harmless alongside native resize; prefer native.
- Fullscreen: GeometryReader already adapts; bubble stretches; system space background shows behind transparent areas.

## Verification (MANDATORY, runtime — unit tests alone are insufficient, proven in round 4)
- Probe toolkit in scratchpad: probe-click.swift (CGEvent clicks, AX trusted), winlist.swift (window stacking), screencapture -l <windowID> for pixels. Process name for pkill: MikuCodeApp. Displays: built-in 1728x1117 primary + external 1920x1080 at (1728,189).
- Must verify on the live app: traffic lights visible at bubble top-left and functional (red→idle, green→fullscreen enter+exit), click/typing works after switching to Finder and back (keystroke CGEvents land in the TextField — check via AX value), dragging moves the window, native resize works, transparency outside bubble.

## Risks
- Repositioned standard buttons revert on window state changes → re-apply in windowDidResize/windowDidEndLiveResize/fullscreen delegates.
- Transparent titled window + fullscreen: system may force opaque backing; acceptable (space wallpaper).
- AppShellPolicyTests assert single-panel behaviors → update tests to the new two-surface contract.
- App is currently launched as raw binary in user session; relaunch via open after build.
