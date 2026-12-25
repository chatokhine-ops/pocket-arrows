import Foundation

/// Arrow-key gimbal control by speed, like the camera's own joystick. The output is a joystick
/// throw per axis. Every move, a tap or a hold, follows one planned path: it gathers speed evenly,
/// runs at the operator's rate and slows down evenly. While an arrow is held the throw stays the
/// same, like a thumb that does not move: reports are late and uneven, and chasing them made the
/// speed swing. A hold only teaches the next one; a tap corrects itself near its goal. No absolute
/// angle is ever sent.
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
        var ramp: Double { switch self { case .one: 0.7; case .two: 0.8; case .three: 1.0 } }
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
        /// `fullRate` as seen at each turn speed: the camera's joystick curve is not a line.
        public var rates: [Int: Double]?
        public init() {}
        func rate(at speed: Speed) -> Double { rates?[speed.rawValue] ?? fullRate }
        mutating func learn(_ rate: Double, at speed: Speed) {
            rates = (rates ?? [:]).merging([speed.rawValue: rate]) { _, new in new }
            fullRate += (rate - fullRate) * 0.3
            self = sane
        }
        var sane: Motor {
            var m = self
            m.fullRate = m.fullRate.isFinite ? min(max(m.fullRate, 40), 300) : 120
            m.rates = m.rates?.mapValues { $0.isFinite ? min(max($0, 20), 400) : 120 }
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
        /// The camera answered this move.
        var moved = false
        /// Where the even part of a hold began.
        var steady: Sample?
        var steadyEnd: Sample?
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
                moved = false
            }
            self.sign = sign
            if !moved { boost = 0 }
            mode = .step
            plannedAt = nil
            steady = nil
            steadyEnd = nil
            pressedAt = now
            down = true
        }

        mutating func release(_ speed: Speed) {
            down = false
            // Always room to slow down evenly.
            if mode == .step { goal = max(goal, plan + speedNow * speedNow * speed.ramp / (2 * speed.rate)) }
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
            if mode == .step, !down { limit = min(limit, (2 * acceleration * max(goal - plan, 0)).squareRoot()) }
            if mode == .stopping { limit = 0 }
            // The way the axis really runs decides which end is near.
            let first = samples.first?.live ?? live
            let left = live - first > 0.05 ? range.upperBound - live : live - first < -0.05 ? live - range.lowerBound : .infinity
            if left.isFinite {
                let room = max(0, left - speedNow * 2 * GimbalArrowDrive.latency)
                limit = min(limit, max(GimbalArrowDrive.edgeRate, (acceleration * room).squareRoot()))
            }
            // The first moments are the softest: the push grows from nothing, like a slow attack.
            let onset = 0.12 + 0.88 * min(1, max(0, now - pressedAt) / 0.45)
            let change = acceleration * dt * (limit > speedNow ? onset : 1)
            speedNow += min(max(limit - speedNow, -max(change, speedNow * dt / 0.15)), change)
            plan += speedNow * dt
            if mode == .step, !down, goal - plan < 0.02 || (speedNow < 0.05 && plan > 0) { plan = goal; speedNow = 0 }

            samples.append(Sample(t: now, live: live, plan: plan))
            samples.removeAll { now - $0.t > 0.8 }

            // Correct toward where the plan was when the camera made this report.
            let past = samples.last { now - $0.t >= GimbalArrowDrive.latency }?.plan ?? 0
            let traveled = abs(live - start)
            let lag = min(max(past - traveled, -speed.rate * 0.3 - 0.3), speed.rate * 0.3 + 0.3)
            var wanted = speedNow
            if mode == .step, !down { wanted += 1.5 * lag }

            let finished = speedNow == 0 && (mode == .stopping || (mode == .step && !down && plan >= goal))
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
            if mode == .step, !down {
                wanted = min(wanted, 5 * max(0, goal - traveled - measured(0.2) * GimbalArrowDrive.latency))
            }

            // No answer to a small throw: raise it slowly until the camera moves, then keep it for
            // the whole move. Taking it back right away stalled the turn again.
            let rate = measured(0.2)
            if !moved, rate >= 0.3 {
                moved = true
                let kept = min(boost * 0.6, 0.08 - motor.idleThrow)
                motor.idleThrow += kept
                boost = down ? boost - kept : 0
            }
            if !moved, wanted > 0, mode != .stopping, plan > 0.3 { boost += 0.08 * dt }

            let target = wanted <= 0 ? 0
                : min(wanted / motor.rate(at: speed) + (motor.idleThrow + boost) * min(1, wanted / 0.6), speed.maxThrow)
            // One last smoothing, so a correction never shows as a jolt.
            let most = max(0.2, 2 * speed.rate / motor.rate(at: speed) / speed.ramp) * dt
            output += min(max((target - output) * min(1, dt / 0.09), -most), most)
            if target == 0, output < 0.003 { output = 0 }

            if mode == .hold, moved, speedNow >= speed.rate * 0.999, left > 5, let sample = samples.last {
                if steady == nil { steady = sample }
                steadyEnd = sample
            }
            let stuck = moved ? measured(0.7) < min(0.25, speed.rate * 0.1) && speedNow > 0.5
                : output >= min(0.09, speed.maxThrow) && measured(0.5) < 0.25
            if mode != .stopping, wanted > 0, now - pressedAt > 1.2, stuck {
                output = 0
                speedNow = 0
                mode = down ? .blocked : .idle
            }
            if finished, output == 0, let since = plannedAt, now - since > 0.3, wanted == 0 {
                // A tap that went too far or not far enough corrects the next one.
                if mode == .step, goal > 0, now - pressedAt > 0.5 {
                    motor.learn(motor.rate(at: speed) * min(max((traveled / goal).squareRoot(), 0.8), 1.25), at: speed)
                }
                learnFromHold(speed)
                mode = .idle
            }
        }

        /// The mean speed of the even part of a hold tells the throw of the next hold.
        private mutating func learnFromHold(_ speed: Speed) {
            defer { steady = nil; steadyEnd = nil }
            guard let steady, let steadyEnd, steadyEnd.t - steady.t > 1 else { return }
            let real = abs(steadyEnd.live - steady.live) / (steadyEnd.t - steady.t)
            let ratio = min(max(real / speed.rate, 0.5), 2)
            motor.learn(motor.rate(at: speed) * (1 + (ratio - 1) * 0.9), at: speed)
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
        case .right: if pan.sign > 0 { pan.release(speed) }
        case .left: if pan.sign < 0 { pan.release(speed) }
        case .up: if tilt.sign > 0 { tilt.release(speed) }
        case .down: if tilt.sign < 0 { tilt.release(speed) }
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

/// One held zoom key: the zoom breathes in, runs evenly and breathes out after the key is let go,
/// and it slows down before either end of the range.
public struct ZoomGlide: Equatable, Sendable {
    /// Seconds from rest to full speed, and from full speed to rest.
    static let attack = 0.9
    static let release = 0.6
    /// A tap runs at least this long, so it still shows.
    static let shortest = 0.35

    public private(set) var factor: Double
    public let zoomIn: Bool
    private let limit: Double
    private var phase = 0.0
    private var age = 0.0
    public private(set) var finished = false

    public init(from factor: Double, zoomIn: Bool, max limit: Double) {
        self.limit = Swift.max(limit, 1)
        self.factor = min(Swift.max(factor, 1), self.limit)
        self.zoomIn = zoomIn
    }

    public mutating func tick(dt: TimeInterval, held: Bool, speed: ZoomDrive.Speed) -> Double {
        let dt = min(Swift.max(dt, 0), 0.2)
        guard !finished else { return factor }
        age += dt
        if held || age < Self.shortest { phase = min(1, phase + dt / Self.attack) } else { phase -= dt / Self.release }
        guard phase > 0 else { finished = true; return factor }
        // Flat at both ends, so neither the start nor the stop has an edge.
        var rate = phase * phase * (3 - 2 * phase) / speed.secondsPerDoubling
        let room = zoomIn ? log2(limit / factor) : log2(factor)
        rate = min(rate, room / 0.3)
        if room < 0.003 {
            factor = zoomIn ? limit : 1
            finished = !held
            return factor
        }
        factor = min(Swift.max(factor * pow(2, (zoomIn ? rate : -rate) * dt), 1), limit)
        return factor
    }
}
