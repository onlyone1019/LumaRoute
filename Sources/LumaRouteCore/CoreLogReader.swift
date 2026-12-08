import Foundation

/// FileHandle may deliver a UTF-8 character or a sensitive value across reads.
/// Decode and redact complete lines, and flush the final line only at EOF.
final class CoreLogReader: @unchecked Sendable {
    static let maxLineBytes = 64 * 1024
    private let lock = NSLock()
    private var pending = Data()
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
            if !pending.isEmpty { emitLine() }
            return
        }
        var start = bytes.startIndex
        for index in bytes.indices where bytes[index] == 0x0a {
            appendBounded(bytes[start...index])
            if !pending.isEmpty { emitLine() }
            start = bytes.index(after:index)
        }
        appendBounded(bytes[start...])
    }

    private func appendBounded(_ slice: Data.SubSequence) {
        var cursor = slice.startIndex
        while cursor < slice.endIndex {
            let remaining = Self.maxLineBytes - pending.count
            let next = slice.index(cursor, offsetBy: remaining, limitedBy: slice.endIndex) ?? slice.endIndex
            pending.append(contentsOf: slice[cursor..<next])
            cursor = next
            if pending.count >= Self.maxLineBytes { emitLine() }
        }
    }

    private func emitLine() {
        onLog(RedactedLogMessage(String(decoding:pending,as:UTF8.self)))
        pending.removeAll(keepingCapacity:true)
    }
}
