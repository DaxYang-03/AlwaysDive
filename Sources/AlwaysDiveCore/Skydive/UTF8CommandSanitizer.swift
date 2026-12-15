import Foundation

/// Enforces Skydive's verified UTF-8 command length boundary (1 to 8192 UTF-8 bytes)
/// without ever splitting multi-byte UTF-8 code points or extended grapheme clusters.
public enum UTF8CommandSanitizer {
    public static let minUTF8Bytes = 1
    public static let maxUTF8Bytes = 8192

    /// Submitting a prefix could change the meaning of a command. Keep truncation
    /// available for previews, but reject oversized instructions before waking.
    static func completeCommand(_ raw: String, maxBytes: Int) throws -> String {
        guard let cleaned = sanitize(raw, maxBytes: .max) else {
            throw SkydiveBridgeError.emptyCommand
        }
        let limit = min(maxUTF8Bytes, maxBytes)
        guard cleaned.utf8.count <= limit else {
            throw SkydiveBridgeError.injectionFailed("指令超过 \(limit) 字节，未发送")
        }
        return cleaned
    }

    public static func sanitize(_ raw: String, maxBytes: Int = maxUTF8Bytes) -> String? {
        guard maxBytes >= minUTF8Bytes else { return nil }

        let cleaned = raw
            .replacingOccurrences(of: "\u{0000}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let totalBytes = cleaned.utf8.count
        guard totalBytes >= minUTF8Bytes else { return nil }
        if totalBytes <= maxBytes {
            return cleaned
        }

        var result = ""
        result.reserveCapacity(min(cleaned.count, maxBytes))
        var usedBytes = 0

        for cluster in cleaned {
            let clusterBytes = String(cluster).utf8.count
            if usedBytes + clusterBytes > maxBytes {
                break
            }
            result.append(cluster)
            usedBytes += clusterBytes
        }

        let trimmedResult = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedResult.utf8.count >= minUTF8Bytes ? trimmedResult : nil
    }
}
