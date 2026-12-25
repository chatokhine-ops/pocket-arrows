import Foundation

/// Arrow-key gimbal control in exact angles. One tap turns by one step; holding an arrow turns at
/// a constant rate until it is released. The drive only plans absolute targets: the host sends
/// each target to the camera and keeps the camera's own pose as feedback.
public struct GimbalArrowDrive: Equatable, Sendable {
    public enum Arrow: Hashable, Sendable, CaseIterable { case left, right, up, down }

    /// The operator's TURN SPEED.
    public enum Speed: Int, CaseIterable, Sendable {
        case one = 1, two, three
        /// Hold rate, degrees per second.
        public var rate: Double { switch self { case .one: 3; case .two: 10; case .three: 30 } }
        /// Tap size, degrees.
        public var step: Double { switch self { case .one: 0.5; case .two: 2; case .three: 5 } }
    }

    /// A press longer than this turns continuously.
    public static let holdDelay: TimeInterval = 0.35
    /// The rate is reached, and shed, over this time.
    public static let rampTime: TimeInterval = 0.25
    /// The last target stays live this long, so the camera arrives before the stream ends.
    public static let settleTime: TimeInterval = 0.5

    struct Axis: Equatable, Sendable {
        var value: Double
        var goal: Double
        var velocity = 0.0
        /// -1 or 1 while an arrow of this axis turns continuously.
        var hold = 0.0

        var resting: Bool { hold == 0 && velocity == 0 && value == goal }

        mutating func step(by delta: Double, in range: ClosedRange<Double>) {
            goal = min(max(goal + delta, range.lowerBound), range.upperBound)
        }

        /// Ends a hold where the ramp comes to rest, never with a jerk.
        mutating func release(rate: Double, in range: ClosedRange<Double>) {
            guard hold != 0 else { return }
            hold = 0
            let distance = velocity * abs(velocity) / (2 * rate / GimbalArrowDrive.rampTime)
            goal = min(max(value + distance, range.lowerBound), range.upperBound)
        }

        mutating func advance(dt: Double, rate: Double, in range: ClosedRange<Double>) {
            let end = hold == 0 ? goal : (hold > 0 ? range.upperBound : range.lowerBound)
            let left = end - value
            guard left != 0 else { velocity = 0; return }
            let accel = rate / GimbalArrowDrive.rampTime
            // Fastest speed that can still stop at the end.
            let allowed = min(rate, (2 * accel * abs(left)).squareRoot())
            let wanted = left > 0 ? allowed : -allowed
            let change = accel * dt
            velocity += min(max(wanted - velocity, -change), change)
            // Never faster than the braking curve or the operator's rate.
            velocity = min(max(velocity, -allowed), allowed)
            let move = velocity * dt
            if abs(left) < 0.02 || (move != 0 && move * left > 0 && abs(move) >= abs(left)) {
                value = end
                velocity = 0
            } else {
                value += move
            }
            if hold != 0 { goal = value }
        }
    }

    public let bounds: MotionBounds
    public var speed: Speed
    private let origin: GimbalWaypoint
    private var pan: Axis
    private var tilt: Axis
    private var pressed: [Arrow: TimeInterval] = [:]
    private var restingSince: TimeInterval?

    /// Nil when the live pose cannot be driven from: no native pitch, or outside the reach.
    public init?(live: GimbalWaypoint, bounds: MotionBounds, speed: Speed) {
        guard live.nativePitchDeg?.isFinite == true, bounds.contains(live) else { return nil }
        self.bounds = bounds
        self.speed = speed
        origin = live
        pan = Axis(value: live.yawDeg, goal: live.yawDeg)
        tilt = Axis(value: live.pitchDeg, goal: live.pitchDeg)
    }

    /// `invertPan` keeps "right" meaning right in the picture (selfie facing, mirrored view).
    public mutating func press(_ arrow: Arrow, at now: TimeInterval, invertPan: Bool) {
        guard pressed[arrow] == nil else { return }
        pressed[arrow] = now
        restingSince = nil
        let delta = Self.sign(arrow, invertPan: invertPan) * speed.step
        if Self.isPan(arrow) { pan.step(by: delta, in: bounds.pan) }
        else { tilt.step(by: delta, in: bounds.tilt) }
    }

    public mutating func release(_ arrow: Arrow) {
        guard pressed.removeValue(forKey: arrow) != nil else { return }
        if Self.isPan(arrow) { pan.release(rate: speed.rate, in: bounds.pan) }
        else { tilt.release(rate: speed.rate, in: bounds.tilt) }
    }

    public mutating func releaseAll() { for arrow in Arrow.allCases { release(arrow) } }

    /// The next absolute target, or nil once the camera has had time to arrive.
    public mutating func tick(at now: TimeInterval, dt: TimeInterval, invertPan: Bool) -> GimbalWaypoint? {
        for (arrow, since) in pressed where now - since >= Self.holdDelay {
            let sign = Self.sign(arrow, invertPan: invertPan)
            if Self.isPan(arrow) { pan.hold = sign } else { tilt.hold = sign }
        }
        let dt = min(max(dt, 0), 0.1)
        pan.advance(dt: dt, rate: speed.rate, in: bounds.pan)
        tilt.advance(dt: dt, rate: speed.rate, in: bounds.tilt)
        if pressed.isEmpty, pan.resting, tilt.resting {
            let since = restingSince ?? now
            restingSince = since
            if now - since >= Self.settleTime { return nil }
        } else {
            restingSince = nil
        }
        // Native pitch falls 1 degree per degree of look-up tilt (see HeadTrackNative).
        return GimbalWaypoint(
            yawDeg: pan.value, pitchDeg: tilt.value, zoom: origin.zoom,
            nativePitchDeg: origin.nativePitchDeg.map { $0 - (tilt.value - origin.pitchDeg) })
    }

    private static func isPan(_ arrow: Arrow) -> Bool { arrow == .left || arrow == .right }

    private static func sign(_ arrow: Arrow, invertPan: Bool) -> Double {
        switch arrow {
        case .right: invertPan ? -1 : 1
        case .left: invertPan ? 1 : -1
        case .up: 1
        case .down: -1
        }
    }
}

/// Constant-speed zoom. The factor changes by the same ratio every second, so the picture grows
/// evenly at every focal length.
public enum ZoomDrive {
    public enum Speed: Int, CaseIterable, Sendable {
        case one = 1, two, three
        /// Seconds from 1x to 2x.
        public var secondsPerDoubling: Double { switch self { case .one: 10; case .two: 5; case .three: 2 } }
    }

    public static func next(
        _ factor: Double, zoomIn: Bool, speed: Speed, dt: TimeInterval, max limit: Double
    ) -> Double {
        let ratio = pow(2, min(Swift.max(dt, 0), 0.2) / speed.secondsPerDoubling)
        return min(Swift.max(zoomIn ? factor * ratio : factor / ratio, 1), Swift.max(limit, 1))
    }
}
