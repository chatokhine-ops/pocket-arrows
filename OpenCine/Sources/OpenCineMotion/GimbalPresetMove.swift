import Foundation

/// One saved framing: where the gimbal points and how far the picture is zoomed.
public struct GimbalPreset: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var yaw: Double
    public var pitch: Double
    public var zoom: Double

    public init(id: UUID = UUID(), name: String, yaw: Double, pitch: Double, zoom: Double) {
        self.id = id
        self.name = name
        self.yaw = yaw
        self.pitch = pitch
        self.zoom = max(1, zoom)
    }
}

/// A move from the present framing to a saved one. Pan, tilt and zoom start together, share one
/// even ease in and out, and arrive together. Like the arrows it only sends joystick throws and
/// checks the camera's reported pose; it never sends an absolute angle.
public struct GimbalPresetMove: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case running, arrived, failed }

    public struct Output: Equatable, Sendable {
        /// Throw toward greater yaw and greater (look-up) pitch, -1...1.
        public var yaw = 0.0
        public var pitch = 0.0
        public var zoom = 1.0
    }

    /// The fastest the gimbal is ever asked to turn. A shorter time is stretched to keep to it.
    public static let maxRate = 45.0
    static let maxThrow = 0.85
    static let latency = 0.12
    static let tolerance = 0.3
    static let settleTime = 3.0

    struct Axis: Equatable, Sendable {
        struct Sample: Equatable, Sendable { var t: Double; var plan: Double; var live: Double; var push = 0.0 }
        let from: Double
        let to: Double
        var motor: GimbalArrowDrive.Motor
        /// -1 when a positive throw turns this axis the other way.
        var sense: Double
        var output = 0.0
        var boost = 0.0
        /// Since when the throw has pushed steadily toward the goal.
        var pushedSince: Double?
        var turned = false
        var samples: [Sample] = []
        var travel: Double { to - from }

        mutating func tick(now: Double, dt: Double, share: Double, shareRate: Double, live: Double, over: Bool) {
            let plan = from + travel * share
            samples.append(Sample(t: now, plan: plan, live: live, push: abs(output)))
            samples.removeAll { now - $0.t > 1 }
            let past = samples.last { now - $0.t >= GimbalPresetMove.latency }?.plan ?? from
            let error = past - live
            let way = travel < 0 ? -1.0 : 1.0
            // Gently: reports come late and uneven, and a strong pull toward them shows as a tremble.
            let pull = 0.5 + abs(travel * shareRate) * 0.15
            var wanted = travel * shareRate + min(max(0.5 * error, -pull), pull)
            // On the way it slows down or speeds up, but never turns back.
            if wanted * way < 0 { wanted = 0 }
            if over {
                // Count what the motor still travels, then close the last bit gently.
                let left = to - live - measured(0.2) * GimbalPresetMove.latency
                wanted = abs(left) <= GimbalPresetMove.tolerance ? 0 : min(max(0.9 * left, -4), 4)
                if wanted != 0, abs(wanted) < 0.7 { wanted = wanted < 0 ? -0.7 : 0.7 }
                if wanted * way < 0, abs(left) < 0.6 { wanted = 0 }
            }
            // An axis with nothing to do stays quiet instead of hunting.
            if abs(travel) < GimbalPresetMove.tolerance, abs(to - live) < 2 * GimbalPresetMove.tolerance { wanted = 0 }

            let rate = measured(0.2)
            if abs(wanted) > 0.5, abs(rate) < 0.3 { boost = min(boost + 0.08 * dt, 0.1) }
            else if boost > 0, abs(rate) >= 0.3 { motor.idleThrow = min(motor.idleThrow + boost * 0.6, 0.08); boost = 0 }

            // Learn how fast this motor answers, for the rest of this move and the next ones.
            // The reported speed answers the throws of a moment ago, so compare it with those.
            let pushes = samples.filter { now - $0.t >= 0.14 && now - $0.t <= 0.34 }.map(\.push)
            let push = pushes.isEmpty ? 0 : pushes.reduce(0, +) / Double(pushes.count)
            if !over, abs(rate) > 1, rate * way > 0, push > motor.idleThrow + 0.006 {
                motor.fullRate += (abs(rate) / (push - motor.idleThrow) - motor.fullRate) * 0.04
                motor = motor.sane
            }

            var target = 0.0
            if wanted != 0 {
                let size = abs(wanted) / motor.fullRate + (motor.idleThrow + boost) * min(1, abs(wanted) / 0.6)
                target = (wanted < 0 ? -1 : 1) * min(size, GimbalPresetMove.maxThrow)
            }
            let most = 1.2 * dt
            output += min(max((target - output) * min(1, dt / 0.09), -most), most)
            if target == 0, abs(output) < 0.003 { output = 0 }
            if output * way > 0.004 { pushedSince = pushedSince ?? now } else { pushedSince = nil }
        }

        func measured(_ window: Double) -> Double {
            guard let last = samples.last, let first = samples.first(where: { last.t - $0.t <= window }),
                last.t - first.t > window * 0.6 else { return 0 }
            return (last.live - first.live) / (last.t - first.t)
        }
    }

    public let target: GimbalPreset
    public let duration: TimeInterval
    public private(set) var phase = Phase.running
    private let started: TimeInterval
    private let zoomFrom: Double
    private let zoomTo: Double
    private var pan: Axis
    private var tilt: Axis
    private var last: TimeInterval
    private var stopping = false

    /// Nil when the saved framing lies outside the gimbal's range.
    public init?(
        from live: GimbalWaypoint, zoom: Double, to target: GimbalPreset, seconds: TimeInterval,
        bounds: MotionBounds, maxZoom: Double, motors: [GimbalArrowDrive.Motor], senses: [Double], at now: TimeInterval
    ) {
        guard bounds.pan.contains(target.yaw), bounds.tilt.contains(target.pitch), seconds.isFinite else { return nil }
        let far = max(abs(target.yaw - live.yawDeg), abs(target.pitch - live.pitchDeg))
        // The ease runs 1.875 times faster in the middle than on average.
        duration = max(seconds, 0.8, far * 1.875 / Self.maxRate)
        self.target = target
        started = now
        last = now
        zoomFrom = max(1, zoom)
        zoomTo = min(max(1, target.zoom), max(1, maxZoom))
        let known = motors.count == 2 ? motors.map(\.sane) : [.init(), .init()]
        let sense = senses.count == 2 ? senses.map { $0 < 0 ? -1.0 : 1.0 } : [1, 1]
        pan = Axis(from: live.yawDeg, to: target.yaw, motor: known[0], sense: sense[0])
        tilt = Axis(from: live.pitchDeg, to: target.pitch, motor: known[1], sense: sense[1])
    }

    public var motors: [GimbalArrowDrive.Motor] { [pan.motor, tilt.motor] }
    /// Which way each axis answered, to store between sessions.
    public var senses: [Double] { [pan.sense, tilt.sense] }
    public func progress(at now: TimeInterval) -> Double { min(max((now - started) / duration, 0), 1) }

    /// Eases both axes to rest where they are.
    public mutating func stop() { stopping = true }

    public mutating func tick(at now: TimeInterval, live: GimbalWaypoint) -> Output {
        let dt = min(max(now - last, 0), 0.1)
        last = now
        let u = progress(at: now)
        let share = u * u * u * (u * (6 * u - 15) + 10)
        let zoom = zoomFrom * pow(zoomTo / zoomFrom, share)
        guard phase == .running else { return Output(zoom: zoom) }
        if stopping {
            pan.output = Self.fade(pan.output, dt)
            tilt.output = Self.fade(tilt.output, dt)
            if pan.output == 0, tilt.output == 0 { phase = .failed }
            return Output(yaw: pan.output * pan.sense, pitch: tilt.output * tilt.sense, zoom: zoom)
        }
        let shareRate = 30 * u * u * (u - 1) * (u - 1) / duration
        let over = u >= 1
        pan.tick(now: now, dt: dt, share: share, shareRate: shareRate, live: live.yawDeg, over: over)
        tilt.tick(now: now, dt: dt, share: share, shareRate: shareRate, live: live.pitchDeg, over: over)
        let panStuck = Self.check(&pan)
        let tiltStuck = Self.check(&tilt)
        if panStuck || tiltStuck { phase = .failed }
        if phase == .running, over {
            let still = abs(pan.measured(0.2)) < 0.6 && abs(tilt.measured(0.2)) < 0.6
            let near = still && abs(pan.to - live.yawDeg) <= Self.tolerance && abs(tilt.to - live.pitchDeg) <= Self.tolerance
            if (near && pan.output == 0 && tilt.output == 0) || now - started - duration > Self.settleTime { phase = .arrived }
        }
        guard phase == .running else { return Output(zoom: zoom) }
        return Output(yaw: pan.output * pan.sense, pitch: tilt.output * tilt.sense, zoom: zoom)
    }

    /// True when the axis is far behind and does not move: an end of travel or a hand on the gimbal.
    private static func check(_ axis: inout Axis) -> Bool {
        guard let now = axis.samples.last, let first = axis.samples.first else { return false }
        let planned = now.plan - first.plan
        let moved = now.live - first.live
        // It clearly answers the other way: turn the throw round once and keep going.
        if abs(planned) > 1.5, moved * planned < 0, abs(moved) > 1, axis.pushedSince.map({ now.t - $0 > 0.4 }) == true {
            guard !axis.turned else { return true }
            axis.turned = true
            axis.sense = -axis.sense
            axis.output = 0
            axis.pushedSince = nil
            axis.samples = [now]
            return false
        }
        // Moving off with nothing left to explain it: let go.
        if abs(now.live - now.plan) > 12, moved * (now.plan - now.live) < 0, abs(moved) > 3 { return true }
        return abs(now.plan - now.live) > 6 && now.t - first.t > 0.8 && abs(moved) < 0.3
    }

    private static func fade(_ value: Double, _ dt: Double) -> Double {
        let next = value * max(0, 1 - dt / 0.15)
        return abs(next) < 0.004 ? 0 : next
    }
}
