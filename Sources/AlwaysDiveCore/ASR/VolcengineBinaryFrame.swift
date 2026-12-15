import Foundation
import zlib

/// Volcengine Doubao BigModel / Seed-ASR v3 4-byte binary framing encoder and decoder.
public struct VolcengineBinaryFrame: Sendable, Equatable {
    public enum MessageType: UInt8, Sendable, Equatable {
        case fullClientRequest = 0x1
        case audioOnlyRequest = 0x2
        case fullServerResponse = 0x9
        case serverError = 0xF
    }

    public enum Serialization: UInt8, Sendable, Equatable {
        case raw = 0x0
        case json = 0x1
    }

    public enum Compression: UInt8, Sendable, Equatable {
        case none = 0x0
        case gzip = 0x1
    }

    public let messageType: MessageType
    public let flags: UInt8
    public let serialization: Serialization
    public let compression: Compression
    public let sequence: Int32?
    public let errorCode: UInt32?
    public let payload: Data

    public init(
        messageType: MessageType,
        flags: UInt8 = 0x0,
        serialization: Serialization,
        compression: Compression = .none,
        sequence: Int32? = nil,
        errorCode: UInt32? = nil,
        payload: Data
    ) {
        self.messageType = messageType
        self.flags = flags & 0x0F
        self.serialization = serialization
        self.compression = compression
        self.sequence = sequence
        self.errorCode = errorCode
        self.payload = payload
    }

    /// Creates a Full Client Request frame (`0x11 0x10 0x10/0x11 0x00`).
    public static func fullClientRequest(
        jsonPayload: Data,
        compress: Bool = false
    ) -> VolcengineBinaryFrame {
        VolcengineBinaryFrame(
            messageType: .fullClientRequest,
            flags: 0x0,
            serialization: .json,
            compression: compress ? .gzip : .none,
            payload: jsonPayload
        )
    }

    /// Creates an Audio-Only Request frame (`0x11 0x20/0x22 0x00/0x01 0x00`).
    /// Serialization is strictly `.raw` (`0x0`) per Volcengine v3 spec to avoid error 45000151.
    public static func audioOnlyRequest(
        pcmData: Data,
        isLast: Bool = false,
        compress: Bool = false
    ) -> VolcengineBinaryFrame {
        VolcengineBinaryFrame(
            messageType: .audioOnlyRequest,
            flags: isLast ? 0x2 : 0x0,
            serialization: .raw,
            compression: compress ? .gzip : .none,
            payload: pcmData
        )
    }

    /// Encodes the frame into wire bytes: [4-byte header] [optional 4-byte seq/err] [4-byte BE size] [payload].
    public func encode() throws -> Data {
        let wirePayload: Data
        switch compression {
        case .none:
            wirePayload = payload
        case .gzip:
            wirePayload = try VolcengineGzip.compress(payload)
        }

        var output = Data(capacity: 12 + wirePayload.count)
        let byte0: UInt8 = 0x11 // Protocol version 1 (0b0001) + header size 4 bytes (0b0001)
        let byte1: UInt8 = (messageType.rawValue << 4) | (flags & 0x0F)
        let byte2: UInt8 = (serialization.rawValue << 4) | (compression.rawValue & 0x0F)
        let byte3: UInt8 = 0x00

        output.append(contentsOf: [byte0, byte1, byte2, byte3])

        if messageType == .serverError {
            appendUInt32BE(errorCode ?? 0, to: &output)
        } else if let seq = sequence, (flags & 0x01) != 0 || flags == 0x03 {
            appendUInt32BE(UInt32(bitPattern: seq), to: &output)
        }

        appendUInt32BE(UInt32(wirePayload.count), to: &output)
        output.append(wirePayload)
        return output
    }

    /// Decodes a Volcengine v3 binary WebSocket frame.
    public static func decode(_ data: Data) throws -> VolcengineBinaryFrame {
        guard data.count >= 8 else {
            throw ASRProviderError.decodingFailed("Volcengine binary frame shorter than 8 bytes")
        }

        let bytes = [UInt8](data)
        let headerSize = Int(bytes[0] & 0x0F) * 4
        guard headerSize >= 4, data.count >= headerSize + 4 else {
            throw ASRProviderError.decodingFailed("Invalid Volcengine binary frame header length \(headerSize)")
        }

        let rawMessageType = bytes[1] >> 4
        let flags = bytes[1] & 0x0F
        let rawSerialization = bytes[2] >> 4
        let rawCompression = bytes[2] & 0x0F

        guard let messageType = MessageType(rawValue: rawMessageType) else {
            throw ASRProviderError.decodingFailed("Unknown Volcengine message type 0x\(String(rawMessageType, radix: 16))")
        }
        guard let serialization = Serialization(rawValue: rawSerialization) else {
            throw ASRProviderError.decodingFailed("Unknown Volcengine serialization 0x\(String(rawSerialization, radix: 16))")
        }
        guard let compression = Compression(rawValue: rawCompression) else {
            throw ASRProviderError.decodingFailed("Unknown Volcengine compression 0x\(String(rawCompression, radix: 16))")
        }

        var offset = headerSize
        var sequence: Int32?
        var errorCode: UInt32?

        if messageType == .serverError {
            guard data.count >= offset + 8 else {
                throw ASRProviderError.decodingFailed("Truncated Volcengine error frame")
            }
            errorCode = readUInt32BE(bytes, at: offset)
            offset += 4
        } else if messageType == .fullServerResponse && ((flags & 0x01) != 0 || flags == 0x03) {
            guard data.count >= offset + 8 else {
                throw ASRProviderError.decodingFailed("Truncated Volcengine sequenced server frame")
            }
            sequence = Int32(bitPattern: readUInt32BE(bytes, at: offset))
            offset += 4
        }

        let payloadSize = Int(readUInt32BE(bytes, at: offset))
        offset += 4

        guard data.count >= offset + payloadSize else {
            throw ASRProviderError.decodingFailed(
                "Volcengine frame payload truncated: expected \(payloadSize), available \(data.count - offset)"
            )
        }

        let rawPayload = Data(bytes[offset..<(offset + payloadSize)])
        let decodedPayload: Data
        switch compression {
        case .none:
            decodedPayload = rawPayload
        case .gzip:
            decodedPayload = try VolcengineGzip.decompress(rawPayload)
        }

        return VolcengineBinaryFrame(
            messageType: messageType,
            flags: flags,
            serialization: serialization,
            compression: compression,
            sequence: sequence,
            errorCode: errorCode,
            payload: decodedPayload
        )
    }

    private func appendUInt32BE(_ value: UInt32, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func readUInt32BE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }
}

/// Minimal RFC 1952 Gzip codec backed by Darwin `zlib`.
enum VolcengineGzip {
    static func compress(_ input: Data) throws -> Data {
        if input.isEmpty { return Data() }
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            MAX_WBITS + 16,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw ASRProviderError.decodingFailed("zlib deflateInit2 failed (\(initStatus))")
        }
        defer { deflateEnd(&stream) }

        var output = Data(count: max(64, input.count + 64))
        var status: Int32 = Z_OK

        input.withUnsafeBytes { rawIn in
            guard let inBase = rawIn.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: inBase)
            stream.avail_in = uInt(input.count)

            repeat {
                if Int(stream.total_out) >= output.count {
                    output.count += max(1024, input.count)
                }
                let totalOut = Int(stream.total_out)
                let avail = output.count - totalOut
                output.withUnsafeMutableBytes { rawOut in
                    guard let outBase = rawOut.bindMemory(to: Bytef.self).baseAddress else { return }
                    stream.next_out = outBase.advanced(by: totalOut)
                    stream.avail_out = uInt(avail)
                    status = deflate(&stream, Z_FINISH)
                }
            } while status == Z_OK
        }

        guard status == Z_STREAM_END else {
            throw ASRProviderError.decodingFailed("zlib gzip compression failed (\(status))")
        }
        output.count = Int(stream.total_out)
        return output
    }

    static func decompress(_ input: Data) throws -> Data {
        if input.isEmpty { return Data() }
        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            MAX_WBITS + 32,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw ASRProviderError.decodingFailed("zlib inflateInit2 failed (\(initStatus))")
        }
        defer { inflateEnd(&stream) }

        var output = Data(count: max(256, input.count * 2))
        var status: Int32 = Z_OK

        input.withUnsafeBytes { rawIn in
            guard let inBase = rawIn.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: inBase)
            stream.avail_in = uInt(input.count)

            repeat {
                if Int(stream.total_out) >= output.count {
                    output.count += max(2048, input.count * 2)
                }
                let totalOut = Int(stream.total_out)
                let avail = output.count - totalOut
                output.withUnsafeMutableBytes { rawOut in
                    guard let outBase = rawOut.bindMemory(to: Bytef.self).baseAddress else { return }
                    stream.next_out = outBase.advanced(by: totalOut)
                    stream.avail_out = uInt(avail)
                    status = inflate(&stream, Z_NO_FLUSH)
                }
            } while status == Z_OK
        }

        guard status == Z_STREAM_END else {
            throw ASRProviderError.decodingFailed("zlib gzip decompression failed (\(status))")
        }
        output.count = Int(stream.total_out)
        return output
    }
}
