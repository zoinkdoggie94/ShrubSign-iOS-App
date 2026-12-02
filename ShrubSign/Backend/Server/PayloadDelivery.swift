import Foundation

struct PayloadDelivery {
    let totalBytes: Int
    private var sent: [Range<Int>] = []

    init(totalBytes: Int) {
        self.totalBytes = totalBytes
    }

    var deliveredBytes: Int { sent.reduce(0) { $0 + $1.count } }
    var isComplete: Bool { totalBytes > 0 && deliveredBytes == totalBytes }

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
