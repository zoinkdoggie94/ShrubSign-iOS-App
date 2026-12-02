import Foundation

struct PayloadDelivery {
    let totalBytes: Int
    private var sent: [Range<Int>] = []
    private var active: [UUID: Stream] = [:]

    private struct Stream {
        let bytes: Range<Int>
        var written = 0

        var writtenRange: Range<Int> { bytes.lowerBound..<(bytes.lowerBound + written) }
    }

    init(totalBytes: Int) {
        self.totalBytes = totalBytes
    }

    var deliveredBytes: Int { sent.reduce(0) { $0 + $1.count } }
    var isComplete: Bool { totalBytes > 0 && deliveredBytes == totalBytes }

    var streamedBytes: Int {
        var coverage = PayloadDelivery(totalBytes: totalBytes)
        coverage.sent = sent
        for stream in active.values { coverage.record(stream.writtenRange) }
        return coverage.deliveredBytes
    }

    mutating func begin(_ id: UUID, bytes: Range<Int>) {
        guard !bytes.isEmpty, bytes.lowerBound >= 0, bytes.upperBound <= totalBytes else { return }
        active[id] = Stream(bytes: bytes)
    }

    mutating func recordWrite(_ id: UUID, count: Int) -> Bool {
        guard let stream = active[id], count > 0, count <= stream.bytes.count - stream.written else { return false }
        active[id]?.written += count
        return true
    }

    mutating func end(_ id: UUID, succeeded: Bool) {
        guard let stream = active.removeValue(forKey: id), succeeded, stream.written == stream.bytes.count else { return }
        record(stream.bytes)
    }

    mutating func record(_ bytes: Range<Int>) {
        guard !bytes.isEmpty, bytes.lowerBound >= 0, bytes.upperBound <= totalBytes else { return }
        var merged = bytes
        var result: [Range<Int>] = []
        for range in sent {
            if range.upperBound < merged.lowerBound {
                result.append(range)
            } else if merged.upperBound < range.lowerBound {
                result.append(merged)
                merged = range
            } else {
                merged = min(range.lowerBound, merged.lowerBound)..<max(range.upperBound, merged.upperBound)
            }
        }
        result.append(merged)
        sent = result
    }

    func responseBytes(partial: Bool, contentRange: String?) -> Range<Int>? {
        guard totalBytes > 0 else { return nil }
        if !partial { return 0..<totalBytes }

        guard let contentRange, contentRange.hasPrefix("bytes ") else { return nil }
        let parts = contentRange.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, Int(parts[1]) == totalBytes else { return nil }
        let bounds = parts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, let start = Int(bounds[0]), let end = Int(bounds[1]),
              start >= 0, start <= end, end < totalBytes else { return nil }
        return start..<(end + 1)
    }
}
