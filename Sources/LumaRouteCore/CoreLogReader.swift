import Foundation

/// FileHandle may deliver a UTF-8 character or a sensitive value across reads.
/// Decode and redact complete lines, and flush the final line only at EOF.
final class CoreLogReader: @unchecked Sendable {
    static let maxLineBytes = 64 * 1024
    static let truncationSuffix = " [truncated]\n"
    private let lock = NSLock()
    private var pending = Data()
    private var discardingOversizedLine = false
    private var finished = false
    private let onLog: @Sendable (RedactedLogMessage) -> Void

    init(onLog: @escaping @Sendable (RedactedLogMessage) -> Void) { self.onLog = onLog }

    func attach(to handle: FileHandle) {
        handle.readabilityHandler = { [self] handle in
            let bytes = handle.availableData
            // EOF stays readable. Detach immediately to avoid a busy loop.
            if bytes.isEmpty { handle.readabilityHandler = nil }
            consume(bytes)
        }
    }

    func consume(_ bytes: Data) {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        if bytes.isEmpty {
            finished = true
            discardingOversizedLine = false
            if !pending.isEmpty { emitLine() }
            return
        }
        var start = bytes.startIndex
        for index in bytes.indices where bytes[index] == 0x0a {
            if discardingOversizedLine {
                discardingOversizedLine = false
            } else {
                appendBounded(bytes[start...index])
                if !discardingOversizedLine, !pending.isEmpty { emitLine() }
                discardingOversizedLine = false
            }
            start = bytes.index(after:index)
        }
        if !discardingOversizedLine {
            appendBounded(bytes[start...])
        }
    }

    private func appendBounded(_ slice: Data.SubSequence) {
        guard !slice.isEmpty, !discardingOversizedLine else { return }
        let remaining = Self.maxLineBytes - pending.count
        if slice.count <= remaining {
            pending.append(contentsOf: slice)
            return
        }
        let end = slice.index(slice.startIndex, offsetBy: remaining)
        pending.append(contentsOf: slice[slice.startIndex..<end])
        // Drop any trailing incomplete token at a delimiter so a secret spanning
        // the 64 KB boundary cannot leak a detached credential fragment.
        if let cut = lastSafeDelimiterIndex(in: pending) {
            pending.removeSubrange(cut..<pending.endIndex)
        }
        emitLine(suffix: Self.truncationSuffix)
        discardingOversizedLine = true
    }

    private func lastSafeDelimiterIndex(in data: Data) -> Data.Index? {
        for index in data.indices.reversed() {
            let byte = data[index]
            if byte == 0x20 || byte == 0x09 || byte == 0x0d || byte == 0x0a {
                return index
            }
        }
        return nil
    }

    private func emitLine(suffix: String = "") {
        let text = String(decoding:pending,as:UTF8.self) + suffix
        onLog(RedactedLogMessage(text))
        pending.removeAll(keepingCapacity:true)
    }
}
