import Foundation

/// Bounds-checked little-endian reads. File contents are untrusted, so every read can fail.
extension Data {
    func integer(at offset: Int, bytes: Int) -> UInt64? {
        guard offset >= 0, bytes <= 8, offset <= count - bytes else { return nil }
        var value: UInt64 = 0
        for i in 0..<bytes { value |= UInt64(self[startIndex + offset + i]) << (8 * UInt64(i)) }
        return value
    }

    func slice(at offset: Int, length: Int) -> Data? {
        guard offset >= 0, length >= 0, offset <= count, length <= count - offset else { return nil }
        return self[(startIndex + offset)..<(startIndex + offset + length)]
    }

    func has(_ signature: [UInt8], at offset: Int = 0) -> Bool {
        slice(at: offset, length: signature.count)?.elementsEqual(signature) ?? false
    }
}
