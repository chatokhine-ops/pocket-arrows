import Foundation

/// Keeps every command datagram until the camera counts it as received, and says which to send
/// again. The camera reports the last command it took, in order, in group 2 of its 34-byte
/// telemetry. A command lost on the way holds up all later ones: the camera then answers nothing
/// and stops the picture about 8 s later, because it no longer hears the app either.
public struct CommandResend: Sendable {
    /// Silence of the counter that means a loss, not a round trip.
    public static let patience: TimeInterval = 0.25
    /// The most datagrams repeated at once; the camera's window is 100.
    public static let burst = 64
    /// Older than this a command is not worth sending: the session is renewed instead.
    public static let stuckAfter: TimeInterval = 3
    private static let capacity = 400

    private struct Sent: Sendable { var seq: UInt16, bytes: [UInt8], at: TimeInterval }
    private var sent: [Sent] = []
    private var movedAt: TimeInterval = 0
    private var repeatedAt: TimeInterval = 0
    /// The camera has reported its counter while a command was waiting.
    private var reportedAt: TimeInterval?
    public private(set) var repeats = 0

    public init() {}

    public var waiting: Int { sent.count }

    public mutating func note(seq: UInt16, bytes: [UInt8], now: TimeInterval) {
        if sent.isEmpty { movedAt = now }
        sent.append(.init(seq: seq, bytes: bytes, at: now))
        if sent.count > Self.capacity { sent.removeFirst(sent.count - Self.capacity) }
    }

    /// `cursor` is the last command the camera took.
    public mutating func reported(cursor: UInt16, now: TimeInterval) {
        reportedAt = now
        guard let last = sent.lastIndex(where: { cursor &- $0.seq < 0x4000 }) else { return }
        sent.removeFirst(last + 1)
        movedAt = now
        repeats = 0
    }

    /// The datagrams to send again now, unchanged and in order.
    public mutating func due(now: TimeInterval) -> [[UInt8]] {
        guard let first = sent.first, let reportedAt, reportedAt > first.at + 0.1,
            now - first.at >= Self.patience, now - movedAt >= Self.patience,
            now - repeatedAt >= Self.patience, now - first.at < Self.stuckAfter else { return [] }
        repeatedAt = now
        repeats += 1
        return sent.prefix(Self.burst).map(\.bytes)
    }

    /// The camera takes no commands though it still reports.
    public func isStuck(now: TimeInterval) -> Bool {
        guard let first = sent.first, let reportedAt else { return false }
        return reportedAt > first.at + 0.1 && now - first.at >= Self.stuckAfter && now - movedAt >= Self.stuckAfter
    }
}
