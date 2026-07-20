# Handoff: team-plan(main round 2, UI lane) → team-exec

- **Decided**: V1 critical hitTest mirror confirmed on main (fix = convert point for containment only, super.hitTest keeps original). V2 major: composer @FocusState never yields (isPromptFocused stuck true → SwiftUI can steal first responder back from terminal). V3 triple tap-to-focus layers. V4 scroll reset per snapshot. V5 cursor contentsScale once. V6 rim breathing ignores Reduce Motion.
- **Verified NOT bugs on main** (do not chase): cursor line-height drift (all 3 paths measure exactly 16.0pt for 13pt mono font — fragile, so polish = derive from defaultLineHeight); close-target vs resize-handle overlap (18pt gap on main).
- **Lanes**: worker-7: #17 (V1, MikuPanelCoordinator + AppShellPolicyTests), #18 (V3 in TerminalPanel + TerminalWorkspaceView). worker-6 (after worker-4): #19 (V2+V6+V3 in AgentWorkspaceView), #15, #16. worker-8 (after worker-5): #20 (V4+V5+font-derived cursor height in TerminalOutputView/TerminalCursorView).
- **Risks**: #17 regression test must install a real unflipped superview (nil-superview tests are blind). #19 focus fix must not break composer refocus on terminal hide. #20 must not conflict with worker-5's edits — spawn only after worker-5 completes.
- **Deferred polish** (not tasked): cursor blink Reduce Motion, visibleFrame insets, padding token dedup, close-button hit area narrowing.
