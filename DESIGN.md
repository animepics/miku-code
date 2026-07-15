# MikuCode Design

MikuCode is one persistent AppKit panel with two presentation states: a clear,
clickable idle overlay and a focused terminal surface. The panel is never
replaced, and the app never creates a second window or a system fullscreen
space.

## State contract

| State | Surface | PTY |
| --- | --- | --- |
| `idle` | Transparent panel; Miku is on the display under the pointer and reveals a terminal bubble on hover | Stopped |
| `opening` | Same panel transitions to the active composition | Stopped |
| `terminal` | Screen-sized, borderless, normal-level panel with a large speech-bubble PTY terminal and Miku right rail | Running and directly focused |
| `closing` | Active composition leaves the same panel | Stopped, drained, and persisted |

Repeated or out-of-order events are no-ops. Command-W and panel-close requests
use the close transition and return to `idle`.

## Composition

- The active terminal occupies 74% of display width and 84% of display height;
  the Miku rail is right-aligned and occupies the remaining region.
- The idle panel is fully transparent, shadowless, and passes pointer events
  through outside its documented 160 × 280 point lower-right Miku region.
- Hover shifts Miku's focus toward the user and reveals a small speech-bubble
  terminal affordance. That bubble, rather than the desktop surface itself,
  begins the terminal transition.
- The terminal is the only visible active control. It has no title bar,
  traffic lights, toolbar, status chips, text fields, paging/search controls,
  or permanent Clear, Interrupt, or Send buttons.
- Terminal output remains selectable through AppKit accessibility text even
  when Metal renders the visible glyphs.

## Input and lifecycle

The app activates and makes its own panel key before requesting first-responder
focus for the terminal output view. Printable keys, control keys, navigation,
paste, and terminal keyboard actions write only to the owned PTY master. No
external app launch, global keyboard dispatch, synthetic key posting, or global
event monitor is used.

PTY output is read without blocking, input is bounded and drained through a
write source, resize is sent through `TIOCSWINSZ`, and shutdown sends `SIGHUP`
with a bounded `SIGKILL` fallback. Session snapshots are bounded and persisted
on terminal exit.

## Visual tokens

The visual system uses a 4-point spacing base. Idle is transparent; active
surfaces use a blue-black two-stop bubble, a translucent rim, a restrained
teal shadow, and white terminal text. ANSI colors are confined to terminal
output. Reduce Motion removes companion float and state transitions while
preserving state changes.
