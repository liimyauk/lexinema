import Foundation

/// XDR encoding/decoding error (RFC 4506).
public struct XdrException: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { "XdrException: \(message)" }
}

/// Big-endian 4-byte-aligned XDR encoder (RFC 4506).
public struct XdrWriter: Sendable {
    public private(set) var bytes: [UInt8] = []

    public init() {}

    public var count: Int { bytes.count }

    public mutating func u32(_ value: UInt32) {
        bytes.append(UInt8((value >> 24) & 0xFF))
        bytes.append(UInt8((value >> 16) & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
        bytes.append(UInt8(value & 0xFF))
    }

    public mutating func i32(_ value: Int32) {
        u32(UInt32(bitPattern: value))
    }

    public mutating func u64(_ value: UInt64) {
        u32(UInt32((value >> 32) & 0xFFFF_FFFF))
        u32(UInt32(value & 0xFFFF_FFFF))
    }

    public mutating func i64(_ value: Int64) {
        u64(UInt64(bitPattern: value))
    }

    public mutating func boolean(_ value: Bool) {
        u32(value ? 1 : 0)
    }

    /// Fixed-length opaque bytes padded with trailing zeroes to a 4-byte boundary.
    public mutating func fixedOpaque(_ data: [UInt8]) {
        bytes.append(contentsOf: data)
        let pad = (4 - (data.count % 4)) % 4
        if pad > 0 {
            bytes.append(contentsOf: repeatElement(0, count: pad))
        }
    }

    /// Variable-length opaque: u32 length prefix + padded bytes.
    public mutating func opaque(_ data: [UInt8]) {
        u32(UInt32(data.count))
        fixedOpaque(data)
    }

    /// UTF-8 string encoded as variable-length opaque.
    public mutating func string(_ value: String) {
        opaque(Array(value.utf8))
    }

    /// Variable-length array: u32 element count + encoded elements.
    public mutating func array<T>(_ items: [T], write: (inout XdrWriter, T) -> Void) {
        u32(UInt32(items.count))
        for item in items {
            write(&self, item)
        }
    }
}

/// Big-endian 4-byte-aligned XDR decoder (RFC 4506).
public struct XdrReader: Sendable {
    private enum Storage: Sendable {
        case bytes([UInt8])
        case data(Data)
    }

    private let storage: Storage
    private let baseOffset: Int
    private let totalCount: Int
    public private(set) var offset: Int

    public init(_ bytes: [UInt8], offset: Int = 0) {
        self.storage = .bytes(bytes)
        self.baseOffset = 0
        self.totalCount = bytes.count
        self.offset = offset
    }

    /// Zero-copy initializer backed directly by a `Data` buffer or slice.
    public init(data: Data, offset: Int = 0) {
        self.storage = .data(data)
        self.baseOffset = data.startIndex
        self.totalCount = data.count
        self.offset = offset
    }

    public var remaining: Int { totalCount - offset }
    public var atEnd: Bool { remaining <= 0 }

    private func need(_ n: Int) throws {
        guard n >= 0, remaining >= n else {
            throw XdrException("XDR buffer underrun: need \(n) bytes, have \(remaining)")
        }
    }

    public mutating func u32() throws -> UInt32 {
        try need(4)
        let v: UInt32
        switch storage {
        case .bytes(let b):
            v = (UInt32(b[offset]) << 24)
                | (UInt32(b[offset + 1]) << 16)
                | (UInt32(b[offset + 2]) << 8)
                | UInt32(b[offset + 3])
        case .data(let d):
            let i = baseOffset + offset
            v = (UInt32(d[i]) << 24)
                | (UInt32(d[i + 1]) << 16)
                | (UInt32(d[i + 2]) << 8)
                | UInt32(d[i + 3])
        }
        offset += 4
        return v
    }

    public mutating func i32() throws -> Int32 {
        Int32(bitPattern: try u32())
    }

    public mutating func u64() throws -> UInt64 {
        let high = UInt64(try u32())
        let low = UInt64(try u32())
        return (high << 32) | low
    }

    public mutating func i64() throws -> Int64 {
        Int64(bitPattern: try u64())
    }

    public mutating func boolean() throws -> Bool {
        try u32() != 0
    }

    public mutating func fixedOpaque(length: Int) throws -> [UInt8] {
        try need(length)
        let out: [UInt8]
        switch storage {
        case .bytes(let b):
            out = Array(b[offset..<(offset + length)])
        case .data(let d):
            let start = baseOffset + offset
            out = Array(d[start..<(start + length)])
        }
        offset += length
        let pad = (4 - (length % 4)) % 4
        if pad > 0 {
            try need(pad)
            offset += pad
        }
        return out
    }

    /// Reads fixed-length opaque bytes as a `Data` slice when backed by `Data`.
    public mutating func fixedOpaqueData(length: Int) throws -> Data {
        try need(length)
        let out: Data
        switch storage {
        case .bytes(let b):
            out = Data(b[offset..<(offset + length)])
        case .data(let d):
            let start = baseOffset + offset
            out = d[start..<(start + length)]
        }
        offset += length
        let pad = (4 - (length % 4)) % 4
        if pad > 0 {
            try need(pad)
            offset += pad
        }
        return out
    }

    public mutating func opaque() throws -> [UInt8] {
        let len = Int(try u32())
        return try fixedOpaque(length: len)
    }

    /// Reads variable-length opaque bytes as a `Data` slice when backed by `Data`.
    public mutating func opaqueData() throws -> Data {
        let len = Int(try u32())
        return try fixedOpaqueData(length: len)
    }

    public mutating func string() throws -> String {
        let raw = try opaque()
        guard let decoded = String(bytes: raw, encoding: .utf8) else {
            throw XdrException("Invalid UTF-8 string in XDR stream")
        }
        return decoded
    }

    public mutating func array<T>(read: (inout XdrReader) throws -> T) throws -> [T] {
        let count = Int(try u32())
        var out: [T] = []
        out.reserveCapacity(count)
        for _ in 0..<count {
            out.append(try read(&self))
        }
        return out
    }

    public mutating func rest() -> [UInt8] {
        let out: [UInt8]
        switch storage {
        case .bytes(let b):
            out = Array(b[offset...])
        case .data(let d):
            out = Array(d[(baseOffset + offset)..<(baseOffset + totalCount)])
        }
        offset = totalCount
        return out
    }
}
