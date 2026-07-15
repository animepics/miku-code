import Foundation
import XCTest
@testable import MikuCodeApp

final class TerminalKeyEncoderTests: XCTestCase {
    func testEncodesPrintableASCIIAndUnicodeAsUTF8() {
        XCTAssertEqual(bytes(for: .characters("A")), [0x41])
        XCTAssertEqual(
            bytes(for: .characters("miku 🎵")),
            Array("miku 🎵".utf8)
        )
    }

    func testEncodesBasicTerminalKeys() {
        XCTAssertEqual(bytes(for: .returnKey), [0x0D])
        XCTAssertEqual(bytes(for: .tab), [0x09])
        XCTAssertEqual(bytes(for: .escape), [0x1B])
        XCTAssertEqual(bytes(for: .backspace), [0x7F])
    }

    func testEncodesXtermArrowSequences() {
        XCTAssertEqual(bytes(for: .upArrow), [0x1B, 0x5B, 0x41])
        XCTAssertEqual(bytes(for: .downArrow), [0x1B, 0x5B, 0x42])
        XCTAssertEqual(bytes(for: .rightArrow), [0x1B, 0x5B, 0x43])
        XCTAssertEqual(bytes(for: .leftArrow), [0x1B, 0x5B, 0x44])
    }

    func testEncodesControlLetters() {
        XCTAssertEqual(bytes(for: .characters("a"), modifiers: .control), [0x01])
        XCTAssertEqual(bytes(for: .characters("Z"), modifiers: .control), [0x1A])
    }

    func testEncodesControlPunctuation() {
        let mappings: [(String, UInt8)] = [
            (" ", 0x00), ("@", 0x00), ("[", 0x1B), ("\\", 0x1C),
            ("]", 0x1D), ("^", 0x1E), ("_", 0x1F), ("?", 0x7F)
        ]

        for (characters, expected) in mappings {
            XCTAssertEqual(
                bytes(for: .characters(characters), modifiers: .control),
                [expected],
                "Unexpected Ctrl-(characters) mapping"
            )
        }
    }

    func testReservesPagingCommandsAndKeyboardSelection() {
        XCTAssertNil(encode(.pageUp))
        XCTAssertNil(encode(.pageDown))
        XCTAssertNil(encode(.characters("f"), modifiers: .command))
        XCTAssertNil(encode(.characters("g"), modifiers: [.command, .shift]))
        XCTAssertNil(encode(.characters("k"), modifiers: .command))
        XCTAssertNil(encode(.characters("c"), modifiers: .command))
        XCTAssertNil(encode(.leftArrow, modifiers: .shift))
    }

    func testRejectsNonPrintableAndUnsupportedControlInput() {
        XCTAssertNil(encode(.characters("\n")))
        XCTAssertNil(encode(.characters("1"), modifiers: .control))
    }

    func testWrapsPasteOnlyWhenBracketedPasteIsEnabled() {
        let paste = Data("one\ntwo".utf8)

        XCTAssertEqual(
            try? TerminalKeyEncoder.encodePaste(paste, bracketedPasteEnabled: false),
            paste
        )
        XCTAssertEqual(
            try? Array(TerminalKeyEncoder.encodePaste(paste, bracketedPasteEnabled: true)),
            [0x1B, 0x5B, 0x32, 0x30, 0x30, 0x7E]
                + Array(paste)
                + [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E]
        )
    }

    func testRejectsPasteContainingEmbeddedBracketedPasteTerminator() {
        let paste = Data("before\u{1B}[201~after".utf8)

        XCTAssertThrowsError(
            try TerminalKeyEncoder.encodePaste(paste, bracketedPasteEnabled: true)
        ) { error in
            XCTAssertEqual(error as? TerminalSessionError, .invalidPaste)
        }
    }

    func testPreservesPermittedMultilineUnicodePasteFraming() throws {
        let paste = Data("こんにちは 🎵\t\n世界\r".utf8)

        XCTAssertEqual(
            Array(try TerminalKeyEncoder.encodePaste(paste, bracketedPasteEnabled: true)),
            [0x1B, 0x5B, 0x32, 0x30, 0x30, 0x7E]
                + Array(paste)
                + [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E]
        )
    }

    private func bytes(
        for key: TerminalKeyEvent.Key,
        modifiers: TerminalKeyEvent.Modifiers = []
    ) -> [UInt8]? {
        encode(key, modifiers: modifiers).map(Array.init)
    }

    private func encode(
        _ key: TerminalKeyEvent.Key,
        modifiers: TerminalKeyEvent.Modifiers = []
    ) -> Data? {
        TerminalKeyEncoder.encode(TerminalKeyEvent(key: key, modifiers: modifiers))
    }
}
