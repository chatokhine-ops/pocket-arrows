import Foundation

/// Arrow-key gimbal control by speed, like the camera's own joystick. The output is a joystick
/// throw per axis. Every move, a tap or a hold, follows one planned path: it gathers speed evenly,
/// runs at the operator's rate and slows down evenly. The camera's reported pose corrects the
/// throw gently on the way. No absolute angle is ever sent.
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
        /// Seconds from rest to full rate, and back.
        var ramp: Double { switch self { case .one: 0.6; case .two: 0.7; case .three: 0.9 } }
    }

    /// Joystick throws, -1...1: x right, y up, as seen in the picture.
    public struct Output: Equatable, Sendable {
        public var x = 0.0
        public var y = 0.0
        /// An arrow still pressed no longer moves the gimbal: it stands at the end of its travel.
        public var blocked = false
        public var resting: Bool { x == 0 && y == 0 }
    }

    /// What the drive learned about one motor. Kept between sessions, so moves are exact sooner.
    public struct Motor: Equatable, Sendable, Codable {
        /// Degrees per second at full throw.
        public var fullRate = 120.0
        /// The throw the camera ignores.
        public var idleThrow = 0.0
        public init() {}
        var sane: Motor {
            var m = self
            m.fullRate = m.fullRate.isFinite ? min(max(m.fullRate, 40), 300) : 120
            m.idleThrow = m.idleThrow.isFinite ? min(max(m.idleThrow, 0), 0.08) : 0
            return m
        }
    }

    public static let holdDelay: TimeInterval = 0.35
    /// Camera reports trail the motor by about this much.
    static let latency = 0.12
    /// The slowest approach to an end of travel.
    static let edgeRate = 3.0

    struct Axis: Equatable, Sendable {
        enum Mode: Equatable, Sendable { case idle, step, hold, stopping, blocked }
        struct Sample: Equatable, Sendable { var t: Double; var live: Double; var plan: Double }

        var motor = Motor()
        var mode = Mode.idle
        var sign = 0.0
        var pressedAt = 0.0
        var down = false
        var start = 0.0
        var goal = 0.0
        /// The planned travel and speed of this move.
        var plan = 0.0
        var speedNow = 0.0
        var output = 0.0
        var boost = 0.0
        var plannedAt: Double?
        var steadySince: Double?
        var samples: [Sample] = []

        mutating func press(_ sign: Double, at now: Double, live: Double, speed: Speed) {
            if mode == .step, self.sign == sign {
                // Quick taps add up into one longer, still smooth, move.
                goal += speed.step
            } else {
                start = live
                goal = speed.step
                plan = 0
                speedNow = 0
                output = 0
                samples = []
            }
            self.sign = sign
            boost = 0
            mode = .step
            plannedAt = nil
            steadySince = nil
            pressedAt = now
            down = true
        }

        mutating func release() {
            down = false
            if mode == .hold { mode = .stopping } else if mode == .blocked { mode = .idle }
        }

        /// Speed over the recent reports, whichever way the axis runs.
        private func measured(_ window: Double) -> Double {
            guard let last = samples.last, let first = samples.first(where: { last.t - $0.t <= window }),
                last.t - first.t > window * 0.6 else { return 0 }
            return abs(last.live - first.live) / (last.t - first.t)
        }

        mutating func tick(at now: Double, dt: Double, live: Double, range: ClosedRange<Double>, speed: Speed) {
            guard mode != .idle, mode != .blocked else { output = 0; return }
            if mode == .step, down, now - pressedAt >= GimbalArrowDrive.holdDelay { mode = .hold }
            let acceleration = speed.rate / speed.ramp

            // Plan: the speed changes evenly, and always in time to stop.
            var limit = speed.rate
            if mode == .step { limit = min(limit, (2 * acceleration * max(goal - plan, 0)).squareRoot()) }
            if mode == .stopping { limit = 0 }
            // The way the axis really runs decides which end is near.
            let first = samples.first?.live ?? live
            let left = live - first > 0.05 ? range.upperBound - live : live - first < -0.05 ? live - range.lowerBound : .infinity
            if left.isFinite {
                let room = max(0, left - speedNow * 2 * GimbalArrowDrive.latency)
                limit = min(limit, max(GimbalArrowDrive.edgeRate, (acceleration * room).squareRoot()))
            }
            let change = acceleration * dt
            speedNow += min(max(limit - speedNow, -max(change, speedNow * dt / 0.15)), change)
            plan += speedNow * dt
            if mode == .step, goal - plan < 0.02 || (speedNow < 0.05 && plan > 0) { plan = goal; speedNow = 0 }

            samples.append(Sample(t: now, live: live, plan: plan))
            samples.removeAll { now - $0.t > 0.8 }

            // Correct toward where the plan was when the camera made this report.
            let past = samples.last { now - $0.t >= GimbalArrowDrive.latency }?.plan ?? 0
            let traveled = abs(live - start)
            let lag = min(max(past - traveled, -speed.rate * 0.3 - 0.3), speed.rate * 0.3 + 0.3)
            var wanted = speedNow
            if mode == .step || (mode == .hold && now - pressedAt > 0.6) { wanted += 1.5 * lag }

            let finished = speedNow == 0 && (mode == .stopping || (mode == .step && plan >= goal))
            if finished {
                let since = plannedAt ?? now
                plannedAt = since
                let short = goal - traveled
                let settled = now - since
                // A step that fell short creeps on; it never turns back.
                if mode == .step, settled < 1.5, short > max(0.12, goal * 0.07) {
                    wanted = min(max(1.5 * short, 0.8), max(speed.rate * 0.4, 1))
                } else {
                    wanted = 0
                }
            } else {
                plannedAt = nil
            }

            // Ahead of the plan near the goal: ease off by what the motor still travels.
            if mode == .step {
                wanted = min(wanted, 5 * max(0, goal - traveled - measured(0.2) * GimbalArrowDrive.latency))
            }

            // No answer to a small throw: raise it slowly and remember what the camera ignores.
            let rate = measured(0.2)
            if wanted > 0, rate < 0.3, now - pressedAt > 0.3 { boost += 0.08 * dt }
            if boost > 0, rate >= 0.3 {
                motor.idleThrow = min(motor.idleThrow + boost * 0.6, 0.08)
                boost = 0
            }

            let target = wanted <= 0 ? 0
                : min(wanted / motor.fullRate + (motor.idleThrow + boost) * min(1, wanted / 0.6), speed.maxThrow)
            // One last smoothing, so a correction never shows as a jolt.
            let most = max(0.2, 2 * speed.rate / motor.fullRate / speed.ramp) * dt
            output += min(max((target - output) * min(1, dt / 0.09), -most), most)
            if target == 0, output < 0.003 { output = 0 }

            learn(now: now, speed: speed, left: left, rate: measured(0.6))
            if output >= min(0.09, speed.maxThrow), now - pressedAt > 1.2, measured(0.5) < 0.25 {
                output = 0
                speedNow = 0
                mode = down ? .blocked : .idle
            }
            if finished, output == 0, let since = plannedAt, now - since > 0.3, wanted == 0 {
                // A tap that went too far or not far enough corrects the next one.
                if mode == .step, goal > 0, now - pressedAt > 0.5 {
                    motor.fullRate *= min(max((traveled / goal).squareRoot(), 0.8), 1.25)
                    motor = motor.sane
                }
                mode = .idle
            }
        }

        private mutating func learn(now: Double, speed: Speed, left: Double, rate: Double) {
            guard mode == .hold, speedNow >= speed.rate * 0.99, left > 20 else { steadySince = nil; return }
            let since = steadySince ?? now
            steadySince = since
            guard now - since > 0.8, rate > 0.5, output > motor.idleThrow + 0.004 else { return }
            motor.fullRate += (rate / (output - motor.idleThrow) - motor.fullRate) * 0.03
            motor = motor.sane
        }
    }

    public let bounds: MotionBounds
    public var speed: Speed
    private var pan = Axis()
    private var tilt = Axis()

    public init(bounds: MotionBounds, speed: Speed, motors: [Motor] = []) {
        self.bounds = bounds
        self.speed = speed
        if motors.count == 2 { pan.motor = motors[0].sane; tilt.motor = motors[1].sane }
    }

    /// Pan and tilt, to store between sessions.
    public var motors: [Motor] { [pan.motor, tilt.motor] }

    /// Forgets the running move, keeps what was learned about the motors.
    public mutating func cancel() {
        for axis in [\GimbalArrowDrive.pan, \GimbalArrowDrive.tilt] {
            self[keyPath: axis].mode = .idle
            self[keyPath: axis].down = false
            self[keyPath: axis].output = 0
            self[keyPath: axis].speedNow = 0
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
