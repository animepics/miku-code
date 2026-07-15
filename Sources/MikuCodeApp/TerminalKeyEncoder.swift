import Foundation

struct TerminalKeyEvent: Equatable, Sendable {
    enum Key: Equatable, Sendable {
        case characters(String)
        case returnKey
        case tab
        case escape
        case backspace
        case upArrow
        case downArrow
        case rightArrow
        case leftArrow
        case pageUp
        case pageDown
    }

    struct Modifiers: OptionSet, Sendable {
        let rawValue: UInt8

        static let shift = Modifiers(rawValue: 1 << 0)
        static let control = Modifiers(rawValue: 1 << 1)
        static let option = Modifiers(rawValue: 1 << 2)
        static let command = Modifiers(rawValue: 1 << 3)
    }

    let key: Key
    let modifiers: Modifiers

    init(key: Key, modifiers: Modifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }
}

enum TerminalKeyEncoder {
    static func encode(_ event: TerminalKeyEvent) -> Data? {
        guard !event.modifiers.contains(.command) else { return nil }

        switch event.key {
        case let .characters(characters):
            return encodeCharacters(characters, modifiers: event.modifiers)
        case .returnKey:
            return Data([0x0D])
        case .tab:
            return Data([0x09])
        case .escape:
            return Data([0x1B])
        case .backspace:
            return Data([0x7F])
        case .upArrow:
            return encodeArrow([0x1B, 0x5B, 0x41], modifiers: event.modifiers)
        case .downArrow:
            return encodeArrow([0x1B, 0x5B, 0x42], modifiers: event.modifiers)
        case .rightArrow:
            return encodeArrow([0x1B, 0x5B, 0x43], modifiers: event.modifiers)
        case .leftArrow:
            return encodeArrow([0x1B, 0x5B, 0x44], modifiers: event.modifiers)
        case .pageUp, .pageDown:
            return nil
        }
    }

    static func encodePaste(_ data: Data, bracketedPasteEnabled: Bool) throws -> Data {
        guard data.allSatisfy(isAllowedPasteByte) else {
            throw TerminalSessionError.invalidPaste
        }
        guard bracketedPasteEnabled, !data.isEmpty else { return data }
        var wrapped = Data([0x1B, 0x5B, 0x32, 0x30, 0x30, 0x7E])
        wrapped.append(data)
        wrapped.append(contentsOf: [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E])
        return wrapped
    }

    private static func isAllowedPasteByte(_ byte: UInt8) -> Bool {
        byte == 0x09 || byte == 0x0A || byte == 0x0D || !(0x00 ... 0x1F).contains(byte)
    }

    private static func encodeCharacters(
        _ characters: String,
        modifiers: TerminalKeyEvent.Modifiers
    ) -> Data? {
        if modifiers.contains(.control) {
            return controlByte(for: characters).map { Data([$0]) }
        }
        guard !characters.isEmpty,
              characters.unicodeScalars.allSatisfy(isPrintable)
        else { return nil }
        return Data(characters.utf8)
    }

    private static func encodeArrow(
        _ bytes: [UInt8],
        modifiers: TerminalKeyEvent.Modifiers
    ) -> Data? {
        guard !modifiers.contains(.shift) else { return nil }
        return Data(bytes)
    }

    private static func controlByte(for characters: String) -> UInt8? {
        guard characters.unicodeScalars.count == 1,
              let value = characters.unicodeScalars.first?.value
        else { return nil }

        switch value {
        case 0x41 ... 0x5A:
            return UInt8(value - 0x40)
        case 0x61 ... 0x7A:
            return UInt8(value - 0x60)
        case 0x20, 0x40, 0x60:
            return 0x00
        case 0x5B, 0x7B:
            return 0x1B
        case 0x5C, 0x7C:
            return 0x1C
        case 0x5D, 0x7D:
            return 0x1D
        case 0x5E, 0x7E:
            return 0x1E
        case 0x5F:
            return 0x1F
        case 0x3F:
            return 0x7F
        default:
            return nil
        }
    }

    private static func isPrintable(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator,
             .privateUse, .surrogate, .unassigned:
            return false
        default:
            return true
        }
    }
}
