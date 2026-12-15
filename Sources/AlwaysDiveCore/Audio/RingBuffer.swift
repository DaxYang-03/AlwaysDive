import Foundation

/// Fixed-capacity circular buffer preserving pre-roll audio samples before speech onset.
public struct AudioRingBuffer: Sendable {
    private var storage: [Float]
    private var writeIndex: Int = 0
    private var filledCount: Int = 0

    public let capacity: Int

    public init(capacity: Int) {
        let safeCapacity = max(1, capacity)
        self.capacity = safeCapacity
        self.storage = [Float](repeating: 0, count: safeCapacity)
    }

    public init(durationMs: Int, sampleRate: Int) {
        let samples = max(1, (durationMs * sampleRate) / 1000)
        self.init(capacity: samples)
    }

    public var count: Int { filledCount }
    public var isEmpty: Bool { filledCount == 0 }

    public mutating func append(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        if samples.count >= capacity {
            let tail = samples.suffix(capacity)
            for (offset, value) in tail.enumerated() {
                storage[offset] = value
            }
            writeIndex = 0
            filledCount = capacity
            return
        }

        for sample in samples {
            storage[writeIndex] = sample
            writeIndex = (writeIndex + 1) % capacity
            if filledCount < capacity {
                filledCount += 1
            }
        }
    }

    /// Returns stored samples in chronological order without clearing the buffer.
    public func snapshot() -> [Float] {
        guard filledCount > 0 else { return [] }
        if filledCount < capacity {
            return Array(storage[0..<filledCount])
        }
        var result = [Float]()
        result.reserveCapacity(capacity)
        result.append(contentsOf: storage[writeIndex..<capacity])
        result.append(contentsOf: storage[0..<writeIndex])
        return result
    }

    /// Returns stored samples in chronological order and resets the buffer.
    public mutating func drain() -> [Float] {
        let result = snapshot()
        clear()
        return result
    }

    public mutating func clear() {
        writeIndex = 0
        filledCount = 0
    }
}
