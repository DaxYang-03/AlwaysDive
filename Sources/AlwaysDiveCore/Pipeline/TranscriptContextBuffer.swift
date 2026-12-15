import Foundation

/// Rolling 15-second transcript window and temporary wait_more prefix buffer.
struct TranscriptContextBuffer: Sendable {
    struct Entry: Sendable, Equatable {
        let text: String
        let timestamp: Date
    }

    private var entries: [Entry] = []
    private(set) var pendingWaitMore: Entry?
    private let maxEntries: Int

    init(maxEntries: Int = 12) {
        self.maxEntries = max(1, maxEntries)
    }

    var pendingText: String? {
        pendingWaitMore?.text
    }

    mutating func append(_ text: String, at timestamp: Date) {
        entries.append(Entry(text: text, timestamp: timestamp))
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
    }

    mutating func recentTexts(now: Date, windowSeconds: TimeInterval) -> [String] {
        prune(now: now, windowSeconds: windowSeconds)
        return entries.map(\.text)
    }

    mutating func prune(now: Date, windowSeconds: TimeInterval) {
        entries.removeAll { now.timeIntervalSince($0.timestamp) > windowSeconds }
    }

    mutating func combineWithPending(
        _ newText: String,
        now: Date,
        timeoutSeconds: TimeInterval
    ) -> String {
        guard let pending = pendingWaitMore else {
            return newText
        }
        if now.timeIntervalSince(pending.timestamp) <= timeoutSeconds {
            return Self.joinUtterances(pending.text, newText)
        }
        pendingWaitMore = nil
        return newText
    }

    mutating func setPending(_ text: String, at timestamp: Date) {
        pendingWaitMore = Entry(text: text, timestamp: timestamp)
    }

    mutating func clearPending() {
        pendingWaitMore = nil
    }

    @discardableResult
    mutating func expirePendingIfMatching(timestamp: Date) -> Bool {
        guard pendingWaitMore?.timestamp == timestamp else {
            return false
        }
        pendingWaitMore = nil
        return true
    }

    /// Joins two sequential speech fragments cleanly without awkward spacing for Chinese/CJK text.
    static func joinUtterances(_ lhs: String, _ rhs: String) -> String {
        let left = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        if left.isEmpty { return right }
        if right.isEmpty { return left }
        let leftLastIsASCII = left.unicodeScalars.last?.isASCII ?? false
        let rightFirstIsASCII = right.unicodeScalars.first?.isASCII ?? false
        if leftLastIsASCII && rightFirstIsASCII {
            return "\(left) \(right)"
        }
        return "\(left)\(right)"
    }
}
