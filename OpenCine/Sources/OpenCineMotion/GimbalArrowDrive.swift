import Foundation

/// Arrow-key gimbal control by speed, like the camera's own joystick. The output is a joystick
/// throw per axis. The camera's reported pose closes the loop: a tap stops after one step, a hold
/// settles on the operator's rate. No absolute angle is ever sent, so a wrong angle reading can
/// never throw the gimbal against its stop.
public struct GimbalArrowDrive: Equatable, Sendable {
    public enum Arrow: Hashable, Sendable, CaseIterable { case left, right, up, down }

    /// The operator's TURN SPEED.
    public enum Speed: Int, CaseIterable, Sendable {
        case one = 1, two, three
        /// Hold rate, degrees per second.
        public var rate: Double { switch self { case .one: 3; case .two: 10; case .three: 30 } }
        /// Tap size, degrees.
        public var step: Double { switch self { case .one: 0.5; case .two: 2; case .three: 5 } }
        /// The strongest throw this speed may ever use.
        public var maxThrow: Double { switch self { case .one: 0.2; case .two: 0.4; case .three: 0.8 } }
    }

    /// Joystick throws, -1...1: x right, y up, as seen in the picture.
    public struct Output: Equatable, Sendable {
        public var x = 0.0
        public var y = 0.0
        /// An arrow still pressed no longer moves the gimbal: it stands at the end of its travel.
        public var blocked = false
        public var resting: Bool { x == 0 && y == 0 }
    }

    public static let holdDelay: TimeInterval = 0.35
    /// First guess of the rate at full throw, corrected from feedback.
    static let assumedFullRate = 120.0
    static let minThrow = 0.025
    static let fineZone = 1.0
    /// Close to a known end of travel the rate drops to this.
    static let edgeRate = 4.0
    static let edgeZone = 10.0

    struct Axis: Equatable, Sendable {
        enum Mode: Equatable, Sendable { case idle, step, hold, stopping, blocked }
        var mode = Mode.idle
        var sign = 0.0
        var pressedAt = 0.0
        var down = false
        var start = 0.0
        var goal = 0.0
        var output = 0.0
        /// Added throw while the gimbal has not answered a small one.
        var boost = 0.0
        var restedAt: Double?
        var retries = 0
        /// The last short pulse of the final approach.
        var pulseAt: Double?
        var pulseFrom = 0.0
        var samples: [Sample] = []
        /// The throw that held each speed last time.
        var learned: [Int: Double] = [:]
        struct Sample: Equatable, Sendable { var t: Double; var v: Double }

        mutating func press(_ sign: Double, at now: Double, live: Double, speed: Speed) {
            // Taps in the same direction add up, also while the last step still runs.
            if mode == .step, self.sign == sign {
                goal += speed.step
            } else {
                start = live
                goal = speed.step
                boost = 0
                output = 0
                pulseAt = nil
                samples = []
            }
            self.sign = sign
            mode = .step
            restedAt = nil
            retries = 0
            pressedAt = now
            down = true
        }

        mutating func release() {
            down = false
            if mode == .hold { mode = .stopping } else if mode == .blocked { mode = .idle; output = 0 }
        }

        /// Degrees per second over the last quarter second, whichever way the axis runs.
        var rate: Double {
            guard let a = samples.first, let b = samples.last, b.t - a.t > 0.08 else { return 0 }
            return abs(b.v - a.v) / (b.t - a.t)
        }

        mutating func tick(at now: Double, dt: Double, live: Double, range: ClosedRange<Double>, speed: Speed) {
            samples.append(Sample(t: now, v: live))
            samples.removeAll { now - $0.t > 0.26 }
            let measured = rate
            // The way the axis really runs decides which end is near.
            let moved = (samples.last?.v ?? live) - (samples.first?.v ?? live)
            let left = moved > 0.05 ? range.upperBound - live : moved < -0.05 ? live - range.lowerBound : .infinity
            let limit = left < GimbalArrowDrive.edgeZone ? min(speed.rate, GimbalArrowDrive.edgeRate) : speed.rate
            if mode == .step, down, now - pressedAt >= GimbalArrowDrive.holdDelay {
                mode = .hold
                boost = 0
                output = max(output, GimbalArrowDrive.minThrow)
            }
            switch mode {
            case .idle, .blocked:
                output = 0
            case .stopping:
                output -= max(output, 0.02) * dt / 0.12 + 0.01 * dt
                if output <= 0.02 { output = 0; mode = .idle }
            case .hold:
                let first = learned[speed.rawValue] ?? speed.rate / GimbalArrowDrive.assumedFullRate
                let age = now - pressedAt - GimbalArrowDrive.holdDelay
                if age < 0.25 {
                    output = max(output, first * age / 0.25)
                } else {
                    output += (limit - measured) / GimbalArrowDrive.assumedFullRate * 2.5 * dt
                    if left >= GimbalArrowDrive.edgeZone, age > 1, abs(measured - speed.rate) < speed.rate * 0.1 {
                        learned[speed.rawValue] = output
                    }
                }
                output = min(max(output, 0.008), speed.maxThrow)
                if left < GimbalArrowDrive.edgeZone { output = min(output, max(first * limit / speed.rate, 0.03)) }
                noteStall(measured: measured, since: pressedAt + GimbalArrowDrive.holdDelay, now: now, dt: dt, speed: speed)
            case .step:
                let done = abs(live - start)
                let remaining = goal - done
                // Reports trail the motor: stop early by what it still travels.
                let coast = max(0.05, measured * 0.12)
                if remaining <= coast {
                    output = 0
                    let since = restedAt ?? now
                    restedAt = since
                    if now - since >= 0.3 { mode = .idle }
                } else if let since = restedAt {
                    // Short of the goal after coming to rest: nudge on, never back.
                    output = 0
                    if now - since >= 0.3 {
                        if remaining > max(0.15, goal * 0.1), retries < 3 { restedAt = nil; retries += 1; boost = 0 }
                        else { mode = .idle }
                    }
                } else if remaining <= GimbalArrowDrive.fineZone {
                    // The last degree goes in single short pulses, each one checked before the next.
                    output = 0
                    if let at = pulseAt, now - at < 0.24 { break }
                    if pulseAt != nil {
                        if done - pulseFrom < 0.05 { boost += 0.015 } else if done - pulseFrom > 0.3 { boost = max(0, boost - 0.01) }
                    } else if measured > 1 { break }
                    guard boost <= 0.15 else { mode = down ? .blocked : .idle; break }
                    pulseAt = now
                    pulseFrom = done
                    output = min(GimbalArrowDrive.minThrow + boost, speed.maxThrow)
                } else {
                    let wanted = min(limit, max(1.5, remaining * 3))
                    output = max(GimbalArrowDrive.minThrow, wanted / GimbalArrowDrive.assumedFullRate) + boost
                    output = min(output, speed.maxThrow)
                    if measured < 0.4 { boost += 0.1 * dt } else if measured > wanted { boost = max(0, boost - 0.3 * dt) }
                    noteStall(measured: measured, since: pressedAt, now: now, dt: dt, speed: speed)
                }
            }
        }

        private mutating func noteStall(measured: Double, since: Double, now: Double, dt: Double, speed: Speed) {
            if mode == .hold, measured < 0.4 { output = min(output + 0.1 * dt, speed.maxThrow) }
            guard now - since > 0.9, measured < 0.3, output >= min(0.1, speed.maxThrow) else { return }
            output = 0
            mode = down ? .blocked : .idle
        }
    }

    public let bounds: MotionBounds
    public var speed: Speed
    private var pan = Axis()
    private var tilt = Axis()

    public init(bounds: MotionBounds, speed: Speed) {
        self.bounds = bounds
        self.speed = speed
    }

    /// Forgets the running move, keeps what was learned about the motor.
    public mutating func cancel() {
        for axis in [\GimbalArrowDrive.pan, \GimbalArrowDrive.tilt] {
            self[keyPath: axis].mode = .idle
            self[keyPath: axis].down = false
            self[keyPath: axis].output = 0
        }
    }

    public var isIdle: Bool { pan.mode == .idle && tilt.mode == .idle }

    public mutating func press(_ arrow: Arrow, at now: TimeInterval, live: GimbalWaypoint) {
        switch arrow {
        case .right: pan.press(1, at: now, live: live.yawDeg, speed: speed)
        case .left: pan.press(-1, at: now, live: live.yawDeg, speed: speed)
        case .up: tilt.press(1, at: now, live: live.pitchDeg, speed: speed)
        case .down: tilt.press(-1, at: now, live: live.pitchDeg, speed: speed)
        }
    }

    public mutating func release(_ arrow: Arrow) {
        switch arrow {
        case .right: if pan.sign > 0 { pan.release() }
        case .left: if pan.sign < 0 { pan.release() }
        case .up: if tilt.sign > 0 { tilt.release() }
        case .down: if tilt.sign < 0 { tilt.release() }
        }
    }

    public mutating func tick(at now: TimeInterval, dt: TimeInterval, live: GimbalWaypoint) -> Output {
        let dt = min(max(dt, 0), 0.1)
        pan.tick(at: now, dt: dt, live: live.yawDeg, range: bounds.pan, speed: speed)
        tilt.tick(at: now, dt: dt, live: live.pitchDeg, range: bounds.tilt, speed: speed)
        return Output(
            x: pan.sign * pan.output, y: tilt.sign * tilt.output,
            blocked: pan.mode == .blocked || tilt.mode == .blocked)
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
