# Handoff: team-plan(stream) → team-exec

- **Decided**: Streaming path has 1 correctness root cause + per-flush CPU costs. Priority: M2 (duplicate parse) → M3 (per-cell font/attr alloc) → M5 (no frame cap) → M4 (texture/bitmap realloc + double isEqual/copy) → C1 (no vertical cursor addressing; bounded active-region fix scoped to visible rows) → m6-m10 minors.
- **Rejected**: Full grid emulator rewrite for C1 (speculative, violates karpathy surgical-change rule). Use bounded active-region of last `rows` lines only.
- **Risks**: C1 must reconcile active region with scrollback trimming in `enforceBounds`. M5 frame cap must still flush promptly when stream idles. M3 cache must key on full TerminalStyle incl. rgb.
- **Files (stream lane)**: TerminalBuffer.swift, TerminalSessionModel.swift, TerminalANSIParser.swift, PTYProcess.swift, TerminalAttributedText.swift, TerminalOutputView.swift, TerminalMetalRenderer.swift
- **Key evidence**:
  - C1: TerminalBuffer.swift:226-254 CUU/CUD/VPA fall to default; :244-246 CUP discards row; :29-31 cursor row hardwired to last line
  - M2: TerminalSessionModel.swift:261 duplicate protocolState.consume; flag already at TerminalBuffer.swift:15,79-80; consume at :286/:172
  - M3: TerminalAttributedText.swift:15-22, 65-86 per-cell NSAttributedString + monospacedSystemFont per cell
  - M4: TerminalOutputView.swift:147-149 isEqual+copy; TerminalMetalRenderer.swift:61,72,100-154 second isEqual+copy + fresh CGContext+MTLTexture per render
  - M5: TerminalSessionModel.swift:64-71 flush per read, no cadence; :271-275 1MB overflow drops output
  - minors: TerminalBuffer.swift:21-23 snapshot rebuild (m6); TerminalSessionModel.swift:186 snapshot peek (m7); byte iteration m8; PTYProcess.swift:414 drain copy (m9); :37 8KB buffer (m10); ANSIParser :98-108 only ?2004 (m11, note only)
- **Remaining**: Await UI-lane findings; partition Rendering file ownership between lanes before spawning workers.
- **Baseline**: build clean, 95/95 tests pass.
