import Foundation

enum TerminalColumnWidth {
    static func width(of scalar: Unicode.Scalar) -> Int {
        let value = scalar.value
        if isZeroWidth(value) { return 0 }
        if isWide(value) { return 2 }
        return 1
    }

    private static func isZeroWidth(_ value: UInt32) -> Bool {
        switch value {
        case 0x0300 ... 0x036F,
             0x1AB0 ... 0x1AFF,
             0x1DC0 ... 0x1DFF,
             0x200B ... 0x200F,
             0x202A ... 0x202E,
             0x2060 ... 0x206F,
             0x20D0 ... 0x20FF,
             0x1F3FB ... 0x1F3FF,
             0xFE00 ... 0xFE0F,
             0xFE20 ... 0xFE2F,
             0xE0100 ... 0xE01EF:
            true
        default:
            false
        }
    }

    private static func isWide(_ value: UInt32) -> Bool {
        switch value {
        case 0x1100 ... 0x115F,
             0x2329 ... 0x232A,
             0x2E80 ... 0x303E,
             0x3040 ... 0xA4CF,
             0xAC00 ... 0xD7A3,
             0xF900 ... 0xFAFF,
             0xFE10 ... 0xFE19,
             0xFE30 ... 0xFE6F,
             0xFF00 ... 0xFF60,
             0xFFE0 ... 0xFFE6,
             0x1F300 ... 0x1FAFF,
             0x20000 ... 0x3FFFD:
            true
        default:
            false
        }
    }
}

struct TerminalUTF8Decoder: Sendable {
    private var expectedContinuationCount = 0
    private var scalarValue: UInt32 = 0
    private var minimumScalar: UInt32 = 0

    mutating func consume(_ byte: UInt8) -> [Unicode.Scalar] {
        if expectedContinuationCount == 0 {
            switch byte {
            case 0x00 ... 0x7F:
                return [Unicode.Scalar(byte)]
            case 0xC2 ... 0xDF:
                begin(byte, continuationCount: 1, mask: 0x1F, minimum: 0x80)
            case 0xE0 ... 0xEF:
                begin(byte, continuationCount: 2, mask: 0x0F, minimum: 0x800)
            case 0xF0 ... 0xF4:
                begin(byte, continuationCount: 3, mask: 0x07, minimum: 0x10000)
            default:
                return ["�"]
            }
            return []
        }

        guard (0x80 ... 0xBF).contains(byte) else {
            reset()
            return ["�"] + consume(byte)
        }
        scalarValue = (scalarValue << 6) | UInt32(byte & 0x3F)
        expectedContinuationCount -= 1
        guard expectedContinuationCount == 0 else { return [] }

        let value = scalarValue
        let minimum = minimumScalar
        reset()
        guard value >= minimum,
              value <= 0x10FFFF,
              !(0xD800 ... 0xDFFF).contains(value),
              let scalar = Unicode.Scalar(value)
        else { return ["�"] }
        return [scalar]
    }

    mutating func flushIncomplete() -> Bool {
        guard expectedContinuationCount > 0 else { return false }
        reset()
        return true
    }

    mutating func reset() {
        expectedContinuationCount = 0
        scalarValue = 0
        minimumScalar = 0
    }

    private mutating func begin(
        _ byte: UInt8,
        continuationCount: Int,
        mask: UInt8,
        minimum: UInt32
    ) {
        expectedContinuationCount = continuationCount
        scalarValue = UInt32(byte & mask)
        minimumScalar = minimum
    }
}
