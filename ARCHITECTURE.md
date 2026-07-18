# Architecture

`MikuCodeApp` remains a single macOS executable target so the companion panel,
terminal, and bundled assets ship together. Source files are grouped by runtime
responsibility rather than by framework or build order.

```text
Application/          App lifecycle and display selection
Companion/            Idle/terminal presentation state and transparent panel
Agent/                Coding-agent request construction and delivery state
Terminal/
  Core/               ANSI parsing, buffer, paging, input encoding, value types
  PTY/                Pseudoterminal process and non-blocking I/O boundary
  Session/            Per-PTY lifecycle, workspace topology, persistence, observable models
  Rendering/          AppKit, Metal, and SwiftUI terminal presentation
  Welcome/            First-session terminal banner
Assets/               Processed application and companion artwork
```

Dependency direction is intentionally one-way:

```text
Application + Companion -> Agent + Terminal Rendering -> Terminal Workspace/Session -> PTY + Core
```

`MikuPanelCoordinator` owns one `TerminalSessionModel` for the one visible
embedded PTY. Views route focus and raw input to that session only; it never
creates another `NSWindow`.

`AgentWorkspaceModel` is the UI-side owner of a coding-agent request. It
constructs only supported provider/approval commands, hands them to the active
`TerminalSessionModel`, and records the request in conversation history only
after the PTY reports delivery for the matching request token. It does not own
or create a second PTY, panel, or window.

`Terminal/Core` contains deterministic terminal behavior and must not import
SwiftUI, AppKit, Metal, or process-launch concerns. UI and process boundaries
belong to their named directories; this keeps parser and buffer changes
independently testable while preserving the fast single-target build.
