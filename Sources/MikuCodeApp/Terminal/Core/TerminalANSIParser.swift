import Foundation

struct TerminalANSIParser: Sendable {
    enum Event: Sendable {
        case ground(UInt8)
        case clear
        case saveCursor
        case restoreCursor
        case bracketedPaste(enabled: Bool)
        case malformed
        case csi(parameters: [Int], final: UInt8, isPrivate: Bool)
    }

    private enum State: Sendable {
        case ground
        case escape
        case escapeIntermediate
        case csi
        case osc
        case oscEscape
        case controlString
        case controlStringEscape
    }

    private var state = State.ground
    private var csiBytes: [UInt8] = []

    var isGround: Bool { state == .ground }

    mutating func reset() {
        state = .ground
        csiBytes.removeAll(keepingCapacity: true)
    }

    mutating func consume(_ byte: UInt8) -> Event? {
        switch state {
        case .ground:
            if byte == 0x1B {
                state = .escape
            }
            return .ground(byte)
        case .escape:
            return consumeEscape(byte)
        case .escapeIntermediate:
            state = .ground
            return nil
        case .csi:
            return consumeCSI(byte)
        case .osc:
            if byte == 0x07 {
                state = .ground
            } else if byte == 0x1B {
                state = .oscEscape
            }
            return nil
        case .oscEscape:
            state = byte == 0x5C ? .ground : .osc
            return nil
        case .controlString:
            if byte == 0x1B {
                state = .controlStringEscape
            }
            return nil
        case .controlStringEscape:
            state = byte == 0x5C ? .ground : .controlString
            return nil
        }
    }

    private mutating func consumeEscape(_ byte: UInt8) -> Event? {
        switch byte {
        case 0x5B:
            csiBytes.removeAll(keepingCapacity: true)
            state = .csi
            return nil
        case 0x5D:
            state = .osc
            return nil
        case 0x50, 0x58, 0x5E, 0x5F:
            state = .controlString
            return nil
        case 0x20 ... 0x2F:
            state = .escapeIntermediate
            return nil
        case 0x63:
            state = .ground
            return .clear
        case 0x37:
            state = .ground
            return .saveCursor
        case 0x38:
            state = .ground
            return .restoreCursor
        default:
            state = .ground
            return nil
        }
    }

    private mutating func consumeCSI(_ byte: UInt8) -> Event? {
        if byte == 0x1B {
            csiBytes.removeAll(keepingCapacity: true)
            state = .escape
            return nil
        }
        if (0x40 ... 0x7E).contains(byte) {
            let parameters = Self.parseParameters(csiBytes)
            let isPrivate = csiBytes.first == 0x3F
            state = .ground
            if (byte == 0x68 || byte == 0x6C),
               csiBytes.first == 0x3F,
               parameters.contains(2004) {
                return .bracketedPaste(enabled: byte == 0x68)
            }
            return .csi(parameters: parameters, final: byte, isPrivate: isPrivate)
        }
        if csiBytes.count < 64 {
            csiBytes.append(byte)
        } else {
            state = .ground
            return .malformed
        }
        return nil
    }

    private static func parseParameters(_ bytes: [UInt8]) -> [Int] {
        let clean = bytes.drop(while: { $0 == 0x3F || $0 == 0x3E })
        guard !clean.isEmpty else { return [0] }
        return String(decoding: clean, as: UTF8.self)
            .split(separator: ";", omittingEmptySubsequences: false)
            .map { Int($0) ?? 0 }
    }
}

struct TerminalProtocolState: Sendable {
    private var parser = TerminalANSIParser()
    private(set) var isBracketedPasteEnabled = false

    mutating func reset(bracketedPasteEnabled: Bool = false) {
        parser.reset()
        isBracketedPasteEnabled = bracketedPasteEnabled
    }

    mutating func consume(_ data: Data) {
        for byte in data {
            guard let event = parser.consume(byte) else { continue }
            switch event {
            case let .bracketedPaste(enabled):
                isBracketedPasteEnabled = enabled
            case .malformed:
                isBracketedPasteEnabled = false
            default:
                break
            }
        }
    }
}

enum TerminalGraphicRendition {
    static func applying(_ rawValues: [Int], to initialStyle: TerminalStyle) -> TerminalStyle {
        let values = rawValues.isEmpty ? [0] : rawValues
        var style = initialStyle
        var index = 0
        while index < values.count {
            let value = values[index]
            switch value {
            case 0: style = .default
            case 1: style.isBold = true
            case 22: style.isBold = false
            case 7: style.isInverse = true
            case 27: style.isInverse = false
            case 30 ... 37: style.foreground = .ansi(value - 30)
            case 39: style.foreground = nil
            case 40 ... 47: style.background = .ansi(value - 40)
            case 49: style.background = nil
            case 90 ... 97: style.foreground = .ansi(value - 90 + 8)
            case 100 ... 107: style.background = .ansi(value - 100 + 8)
            case 38, 48:
                let isForeground = value == 38
                if index + 2 < values.count, values[index + 1] == 5 {
                    setColor(.ansi(values[index + 2]), foreground: isForeground, style: &style)
                    index += 2
                } else if index + 4 < values.count, values[index + 1] == 2 {
                    let red = UInt8(clamping: values[index + 2])
                    let green = UInt8(clamping: values[index + 3])
                    let blue = UInt8(clamping: values[index + 4])
                    setColor(.rgb(red, green, blue), foreground: isForeground, style: &style)
                    index += 4
                }
            default: break
            }
            index += 1
        }
        return style
    }

    private static func setColor(
        _ color: TerminalColor,
        foreground: Bool,
        style: inout TerminalStyle
    ) {
        if foreground {
            style.foreground = color
        } else {
            style.background = color
        }
    }
}
