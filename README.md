# MikuCode

MikuCode is a macOS menu-bar-style companion that becomes a focused local PTY
terminal in place. One transparent, persistent `NSPanel` owns both states:
the idle panel shows Miku on the display under the pointer, and the active panel
fills the display with a speech-bubble terminal and Miku on the right.

## Behavior

- The PTY output view is selectable and receives keyboard input directly.
- Miku stays still and front-facing in her idle area. Hovering crossfades to an
  attentive gaze and reveals a small terminal speech bubble; selecting either
  Miku or that bubble opens the full terminal in the same panel.
- The expanded terminal uses the default MikuCode theme with a compact
  `miku-code` header, a horizontally scrollable tab strip, and one close
  button. `Command-T` opens a new local shell tab; `Command-D` splits the
  focused terminal to the right; `Shift-Command-D` splits it below. Each leaf
  owns an independent PTY, transcript, current directory, and persisted
  session snapshot. Selecting the expanded Miku or the
  close button returns the same running app to its small idle Miku without
  sending it behind other windows; it returns to the desktop layer only after
  the app loses focus, and never quits MikuCode.
- Printable keys, control sequences, paste, resize, paging, find, clear, and
  interrupt use terminal keyboard actions. Command-F opens a compact transient
  finder inside the terminal bubble; Command-G and Shift-Command-G move between
  case-insensitive results, including results on other output pages. There are
  no permanent toolbars, buttons, status chips, or demo controls.
- Command-W closes the active presentation and returns the same panel to the
  transparent idle overlay.
- The shell starts in `~/Desktop` when that directory exists, stops and drains
  on exit, and persists a bounded display snapshot.

The application does not launch another terminal application, post global
keyboard events, or create a second window. The bundled companion art is
original application artwork.

## Architecture

The Swift Package Manager executable targets macOS 14 or later and has no
third-party runtime dependencies.

The responsibility-oriented source layout and dependency rules are documented
in [ARCHITECTURE.md](ARCHITECTURE.md).

- `MikuPanelCoordinator` retains the single panel and applies the presentation
  state machine.
- `TerminalWorkspaceModel` owns tabs, focused-pane splits, per-session
  storage, and workspace restoration while retaining one outer speech bubble.
- `TerminalPanel` embeds an individual terminal pane.
- `TerminalSessionModel` owns one PTY lifecycle, buffering, persistence, and
  terminal updates.
- `PTYProcess` uses `forkpty`, a bounded non-blocking output/input path, and
  direct writes to its owned PTY master.
- ANSI parsing, selectable AppKit rendering, and optional Metal rendering
  preserve terminal output semantics and accessibility.

## Build and test

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift build -Xswiftc -warnings-as-errors
swift test -Xswiftc -warnings-as-errors
./scripts/build-app.sh
open build/MikuCode.app
```

`MikuCode.app` is the normal Dock-launchable application and does not keep a
terminal emulator open. `swift run MikuCodeApp` is only a development launcher:
it intentionally runs as a child of the terminal that invoked it, so its exit
output remains in that terminal.

Requirements: macOS 14 or later, Swift 6 or later, and a local POSIX shell.

## Scope

MikuCode provides local shell tabs and focused-pane splits inside one panel.
Remote connections, profiles, SSH, editor features, tab closing/reordering,
and complete terminal compatibility are out of scope. The protocol
intentionally covers a focused subset of UTF-8, ANSI SGR, cursor movement,
erasure, and bracketed paste behavior.

## License

MikuCode is released under the MIT License.
