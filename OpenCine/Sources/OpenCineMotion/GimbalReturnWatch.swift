import Foundation

/// Remembers where the camera pointed before the link was lost. A restarted Pocket comes back with
/// its gimbal centered: then it offers the old framing. A camera that points anywhere else was
/// moved by its operator and stays there.
public struct GimbalReturnWatch: Equatable, Sendable {
    /// A pause without a position longer than this is a lost link.
    static let gap = 2.0
    /// The gimbal's own centering ends before positions are compared.
    static let settle = 2.5
    /// After a longer break it is another scene.
    static let memory = 600.0
    static let offerLife = 120.0
    static let difference = 4.0
    /// A restarted gimbal rests this close to the middle of both axes.
    static let centered = 3.0

    public private(set) var offer: GimbalPreset?
    private var last: GimbalPreset?
    private var lastAt = -Double.infinity
    private var backAt: Double?
    private var offeredAt = 0.0

    public init() {}

    /// Call often. `live` is nil while the camera is not connected or does not report.
    public mutating func note(_ live: GimbalWaypoint?, zoom: Double, at now: Double) {
        if offer != nil, now - offeredAt > Self.offerLife { offer = nil }
        guard let live else { backAt = nil; return }
        if last != nil, backAt != nil || now - lastAt > Self.gap {
            guard now - lastAt < Self.memory else { return keep(live, zoom, now) }
            let back = backAt ?? now
            backAt = back
            guard now - back >= Self.settle, let old = last else { return }
            let rests = abs(live.yawDeg) < Self.centered && abs(live.pitchDeg) < Self.centered
            let moved = abs(old.yaw - live.yawDeg) > Self.difference || abs(old.pitch - live.pitchDeg) > Self.difference
            if rests, moved {
                offer = old
                offeredAt = now
            }
        }
        keep(live, zoom, now)
    }

    private mutating func keep(_ live: GimbalWaypoint, _ zoom: Double, _ now: Double) {
        last = GimbalPreset(name: "", yaw: live.yawDeg, pitch: live.pitchDeg, zoom: max(1, zoom))
        lastAt = now
        backAt = nil
    }

    public mutating func dismiss() { offer = nil }
}
