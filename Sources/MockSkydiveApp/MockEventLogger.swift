import Foundation

struct MockSubmissionRecord: Codable, Sendable {
    let timestamp: String
    let text: String
    let byteCount: Int
    let switchedFromVoice: Bool
    let mode: String
    let expansionCount: Int?
}

struct MockEventLogger: Sendable {
    let fileURL: URL

    func recordSubmission(
        text: String, switchedFromVoice: Bool, mode: MockLauncherMode, expansionCount: Int? = nil
    ) throws {
        let timestamp = Date.now.ISO8601Format(
            .iso8601WithTimeZone(includingFractionalSeconds: true)
        )
        let record = MockSubmissionRecord(
            timestamp: timestamp,
            text: text,
            byteCount: text.utf8.count,
            switchedFromVoice: switchedFromVoice,
            mode: mode.rawValue,
            expansionCount: expansionCount
        )

        try append(record)
    }

    func append<Record: Encodable>(_ record: Record) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var lineData = try encoder.encode(record)
        lineData.append(0x0A)

        if FileManager.default.fileExists(atPath: fileURL.path) {
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: lineData)
        } else {
            try lineData.write(to: fileURL, options: .atomic)
        }
    }
}
