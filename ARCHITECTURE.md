# Architecture

`MikuCodeApp` remains a single macOS executable target so the companion panel,
terminal, and bundled assets ship together. Source files are grouped by runtime
responsibility rather than by framework or build order.

```text
Application/          App lifecycle and display selection
Companion/            Idle/terminal presentation state and transparent panel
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
Application + Companion -> Terminal Rendering -> Terminal Workspace/Session -> PTY + Core
```

`TerminalWorkspaceModel` is the only owner of tab/split topology. Every leaf
maps to exactly one `TerminalSessionModel` and one `TerminalSessionID`-derived
persistence file; views route focus and raw input to that leaf only. It never
creates another `NSWindow`.

`Terminal/Core` contains deterministic terminal behavior and must not import
SwiftUI, AppKit, Metal, or process-launch concerns. UI and process boundaries
belong to their named directories; this keeps parser and buffer changes
independently testable while preserving the fast single-target build.
