# MikuCode

MikuCode is a small macOS terminal experiment built around a single live shell session and a Miku-inspired companion UI. It puts a focused terminal panel inside a lightweight SwiftUI stage: type commands, inspect selectable output, search and page through the session, and keep the latest terminal state between launches.

The companion is currently represented by an asset-pending placeholder. MikuCode does not ship an actual licensed Miku 3D model, and it does not claim to be a full replacement for iTerm2, Terminal, or another mature terminal emulator.

## Scope and non-goals

The project currently focuses on:

- one local interactive shell session per window;
- terminal input, common control keys, arrows, interrupt, and resize events;
- ANSI-colored output in a selectable view;
- output search and ten-line paging;
- a small SwiftUI companion interaction surface; and
- a compact persisted snapshot of the session.

It is not currently intended to provide multiple tabs or panes, remote connections, profiles, split views, a complete terminal compatibility matrix, an integrated editor, shell history management, or a production-grade terminal emulator feature set.

## Clean-room status and cmux

MikuCode is an independent implementation and is not affiliated with cmux. The repository does not include cmux source code or use cmux as a runtime dependency. “Clean-room” describes the intended independent implementation boundary; it is not a legal opinion or a claim of compatibility with cmux.

## Architecture

The application is a Swift Package Manager executable targeting macOS 14 or later:

1. `MikuCodeApp` creates the SwiftUI window and companion stage.
2. `TerminalPanel` owns terminal controls, search, and output paging.
3. `TerminalSessionModel` coordinates shell lifecycle, buffering, persistence, and UI updates.
4. `PTYProcess` launches `$SHELL` (falling back to `/bin/zsh`) through `forkpty`, sends input, and resizes the pseudo-terminal.
5. ANSI parsing and attributed-text conversion produce selectable, colored output.
6. Metal renders output when available; AppKit text rendering is the fallback.

The source is intentionally small and has no third-party runtime dependencies.

## Requirements

- macOS 14 Sonoma or later
- Xcode 16 or later, or the corresponding Swift 6 toolchain
- A local executable POSIX shell

## Build, run, and test

```sh
git clone https://github.com/animepics/miku-code.git
cd miku-code
swift build
swift run MikuCodeApp
swift test
```

The same commands run in [GitHub Actions](.github/workflows/ci.yml) on macOS. To match CI’s warning policy locally:

```sh
swift build -Xswiftc -warnings-as-errors
swift test -Xswiftc -warnings-as-errors
```

## Keyboard and terminal workflow

Open the preview with the default action button, then type a command and press Return. Output follows the latest page until you page backward. The output area supports selection, Page Up/Page Down navigation, search, and resizing with the window.

| Shortcut | Action |
| --- | --- |
| Return | Send the command in the input field |
| `⌘L` | Focus command input |
| `⌘F` | Focus output search |
| Return in search | Next match |
| `⌘G` / `⇧⌘G` | Next / previous match |
| Page Up / Page Down | Previous / next output page |
| `⌘.` | Interrupt the running shell |
| `⌘K` | Clear output and saved snapshot |
| Arrow, Tab, Escape, Backspace, Control keys | Send supported terminal input |

Command shortcuts are reserved for the app; ordinary printable input and supported control sequences are sent to the shell. This is a focused workflow, not a promise of complete terminal key-sequence coverage.

## Persistence behavior

When the terminal stops or its shell exits, MikuCode saves the current terminal snapshot, shell path, dimensions, schema version, and timestamp as JSON at:

```text
~/Library/Application Support/MikuCode/terminal-session.json
```

On the next start, the snapshot is restored only when valid, uses the same shell, and is no larger than 8 MiB. The shell itself starts fresh: MikuCode restores displayed state, not a suspended process or full shell context. Clearing the terminal removes the saved snapshot. The file may contain command output, so treat it as user data.

## Accessibility

The terminal panel and output expose labels and hints to macOS accessibility services. The Metal surface is hidden from accessibility APIs while the selectable AppKit text view remains the semantic representation. The app observes Reduce Motion and skips the companion transition animation when enabled.

## Performance expectations

MikuCode is designed for a compact, single-session workload. Incoming output is coalesced for UI delivery and pending output is bounded at 1 MiB; persisted encoded session data is bounded at 8 MiB. Metal rendering is bounded to a 4096-pixel texture dimension and falls back to AppKit when needed. Very large bursts, high-frequency redraws, unusual escape sequences, and long-running workloads may expose limits.

## Limitations

- macOS only; no Linux or Windows target.
- One local shell session; no tabs, panes, SSH, or remote execution.
- Terminal emulation and key encoding are incomplete compared with mature emulators.
- The companion is an asset-pending placeholder, not a licensed Miku character model.
- Persistence stores a bounded display snapshot, not shell processes, environment state, or command history.
- There is no signed/notarized release packaging yet; development is SwiftPM-oriented.

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a change. Community expectations are in [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md); security reports belong in the private channel described by [SECURITY.md](SECURITY.md).

## License

MikuCode is released under the [MIT License](LICENSE).
