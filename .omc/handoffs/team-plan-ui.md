# Handoff: team-plan(ui) → team-exec

- **Decided**: 1 critical + 1 major + 3 minor UI defects, 4 cheap polish items.
  - U1 CRITICAL: MikuPanelCoordinator.swift:306-311 OverlayHitTestView.hitTest compares superview-space (bottom-left) point against interactiveRegion in flipped (top-left) space with no conversion → idle Miku is click-through, terminal can never open. Correct conversion already exists in openIdleEntry (:187-192). Fix: convert(point, from: superview) before contains. Existing tests bypass the flip (AppShellPolicyTests.swift:65-77,125-169) — add a real regression test.
  - U2 MAJOR: MikuCodeApp.swift:183-196 full-rect close target overlaps terminal right-edge/corner resize handles (AppPresentation.swift:260-272 mikuMinX = terminalFrame.maxX - space4; handles at TerminalPanel.swift:197-223) → right-side resize unreachable.
  - U3 minor: TerminalOutputView.swift:97-104 fixed 16pt cell height vs real ~15.3-15.6pt font line height → cursor drifts below text rows.
  - U4 minor: TerminalPanel.swift:107-108,:138 + TerminalPaneView.swift:32-33 container onTapGesture redundant/conflicting with AppKit focus path.
  - U5 minor: TerminalCursorView.swift:18 contentsScale fixed at init; not updated on viewDidChangeBackingProperties.
  - Polish: unused MikuIdleFocus.png asset; MikuArtwork 1x1 silent fallback → debug assertion; TerminalOutputView.swift:159 scroll reset on every snapshot fights user scroll.
- **Rejected**: Moving mikuMinX rail (changes Miku's position) — prefer shrinking close-target hit area to artwork.
- **Risks**: U1 fix must come with a test that actually exercises the coordinate flip; U3 must keep AppKit and Metal paths in sync.
- **File ownership (exec lanes)**:
  - worker-1 (stream-core): TerminalBuffer, TerminalSessionModel, TerminalANSIParser, PTYProcess + their tests
  - worker-2 (rendering): TerminalAttributedText, TerminalOutputView, TerminalOutputTextView, TerminalMetalRenderer, TerminalCursorView + their tests (must NOT edit AppPresentation.swift)
  - worker-3 (companion-ui): MikuPanelCoordinator, MikuCodeApp.swift, AppPresentation, TerminalPanel, TerminalPaneView, MikuCompanion, Assets + AppShellPolicyTests
- **Remaining**: exec → verify (verifier + code-reviewer opus) → fix loop.
