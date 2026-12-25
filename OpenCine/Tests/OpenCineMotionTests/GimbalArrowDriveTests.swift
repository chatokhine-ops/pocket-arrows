import XCTest
@testable import OpenCineMotion

/// A gimbal with an unknown gain, a throw it ignores, late reports, noise-free angles in 0.1
/// degree steps and hard ends.
private struct FakeGimbal {
    var fullRate: Double
    var dead: Double
    var delay = 2
    var yaw = 0.0, pitch = 0.0
    var pan = -48.0...225.0, tilt = -44.0...70.0
    var velocity = (0.0, 0.0)
    var hitSpeed = 0.0
    var history: [GimbalWaypoint] = []

    mutating func move(_ out: GimbalArrowDrive.Output, dt: Double) {
        func rate(_ u: Double) -> Double { abs(u) < dead ? 0 : (u - (u < 0 ? -dead : dead)) * fullRate }
        velocity.0 += (rate(out.x) - velocity.0) * 0.6
        velocity.1 += (rate(out.y) - velocity.1) * 0.6
        let y = yaw + velocity.0 * dt
        if !pan.contains(y) { hitSpeed = max(hitSpeed, abs(velocity.0)); velocity.0 = 0 }
        yaw = min(max(y, pan.lowerBound), pan.upperBound)
        pitch = min(max(pitch + velocity.1 * dt, tilt.lowerBound), tilt.upperBound)
        history.append(GimbalWaypoint(yawDeg: (yaw * 10).rounded() / 10, pitchDeg: (pitch * 10).rounded() / 10, zoom: 1))
    }
    var report: GimbalWaypoint {
        history.isEmpty ? GimbalWaypoint(yawDeg: yaw, pitchDeg: pitch, zoom: 1) : history[max(0, history.count - 1 - delay)]
    }
}

final class GimbalArrowDriveTests: XCTestCase {
    private let bounds = MotionBounds(pan: -48...225, tilt: -44...70)
    private let gimbals = [60.0, 120, 200].flatMap { rate in [0.01, 0.04].map { FakeGimbal(fullRate: rate, dead: $0) } }

    private func run(_ d: inout GimbalArrowDrive, _ g: inout FakeGimbal, _ t: inout Double, _ seconds: Double)
        -> [GimbalArrowDrive.Output] {
        (0..<Int((seconds / 0.04).rounded())).map { _ in
            t += 0.04
            let out = d.tick(at: t, dt: 0.04, live: g.report)
            g.move(out, dt: 0.04)
            return out
        }
    }

    func testTapMovesOneStepSmoothlyAndNeverBack() {
        for speed in GimbalArrowDrive.Speed.allCases {
            for fresh in gimbals {
                var g = fresh, t = 0.0, d = GimbalArrowDrive(bounds: bounds, speed: speed)
                // The first taps teach the drive this motor.
                for i in 0..<4 {
                    let from = g.yaw
                    d.press(.right, at: t, live: g.report)
                    var out = run(&d, &g, &t, 0.12)
                    d.release(.right)
                    out += run(&d, &g, &t, 5)
                    XCTAssertTrue(out.allSatisfy { $0.x >= 0 && $0.x <= speed.maxThrow && $0.y == 0 })
                    XCTAssertTrue(d.isIdle && out.last!.resting)
                    smooth(out, speed, "\(speed) \(fresh.fullRate) \(fresh.dead)")
                    if i == 3 {
                        XCTAssertEqual(g.yaw - from, speed.step, accuracy: max(0.35, speed.step * 0.3), "\(speed) \(fresh.fullRate) \(fresh.dead)")
                    }
                }
            }
        }
    }

    /// No sudden change of throw between two commands, start and end included.
    private func smooth(_ out: [GimbalArrowDrive.Output], _ speed: GimbalArrowDrive.Speed, _ note: String) {
        for (a, b) in zip([GimbalArrowDrive.Output()] + out, out) {
            XCTAssertLessThan(abs(b.x - a.x), max(0.012, speed.rate / 60 * 0.14), note)
        }
    }

    func testHoldGathersSpeedRunsEvenlyAndSlowsDown() {
        for speed in GimbalArrowDrive.Speed.allCases {
            for fresh in gimbals where fresh.fullRate * speed.maxThrow > speed.rate * 1.3 && fresh.dead * fresh.fullRate < speed.rate {
                var g = fresh, t = 0.0, d = GimbalArrowDrive(bounds: bounds, speed: speed)
                for i in 0..<2 {
                    g.yaw = 0; g.velocity.0 = 0; g.history = []
                    d.press(.right, at: t, live: g.report)
                    var out = run(&d, &g, &t, 3)
                    let a = g.yaw
                    out += run(&d, &g, &t, 1)
                    if i == 1 { XCTAssertEqual(g.yaw - a, speed.rate, accuracy: speed.rate * 0.3, "\(speed) \(fresh.fullRate) \(fresh.dead)") }
                    let atRelease = g.yaw
                    d.release(.right)
                    out += run(&d, &g, &t, 3)
                    XCTAssertLessThan(g.yaw - atRelease, speed.rate * 0.9 + 0.5)
                    XCTAssertTrue(out.last!.resting && d.isIdle)
                    smooth(out, speed, "\(speed) \(fresh.fullRate) \(fresh.dead)")
                }
            }
        }
    }

    /// Reports as late and uneven as over Wi-Fi, guessed ahead like the live pose, and a camera
    /// whose joystick curve bends: a held arrow still turns at one speed.
    func testHoldKeepsOneSpeedWhenReportsAreUneven() {
        for speed in GimbalArrowDrive.Speed.allCases {
            for bend in [1.0, 1.4] {
                var yaw = 0.0, velocity = 0.0, t = 0.0, seed: UInt64 = 7
                func random() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 40) / Double(1 << 24) }
                var d = GimbalArrowDrive(bounds: bounds, speed: speed)
                for round in 0..<4 {
                    yaw = 0; velocity = 0
                    var last = 0.0, before = 0.0, due = t
                    var out: [Double] = [], speeds: [Double] = []
                    d.press(.right, at: t, live: GimbalWaypoint(yawDeg: 0, pitchDeg: 0, zoom: 1))
                    for i in 0..<175 {
                        t += 0.04
                        if t >= due { before = last; last = (yaw * 10).rounded() / 10; due = t + 0.05 + random() * 0.15 }
                        if i == 125 { d.release(.right) }
                        let guess = last + (last - before) * random()
                        let x = d.tick(at: t, dt: 0.04, live: GimbalWaypoint(yawDeg: guess, pitchDeg: 0, zoom: 1)).x
                        velocity += (pow(max(x - 0.01, 0), bend) * 140 - velocity) * 0.5
                        yaw += velocity * 0.04
                        if i > 60, i < 125 { out.append(x); speeds.append(velocity) }
                    }
                    XCTAssertEqual(out.min()!, out.max()!, accuracy: 0.0005, "\(speed) \(bend) \(round)")
                    if round == 3 { XCTAssertEqual(speeds.last!, speed.rate, accuracy: speed.rate * 0.25, "\(speed) \(bend)") }
                    XCTAssertTrue(d.isIdle, "\(speed) \(bend)")
                }
            }
        }
    }

    func testSlowsBeforeTheEndThenLetsGoAndComesBack() {
        for fresh in gimbals {
            var g = fresh
            g.yaw = 150
            var t = 0.0, d = GimbalArrowDrive(bounds: bounds, speed: .three)
            d.press(.right, at: t, live: g.report)
            let out = run(&d, &g, &t, 25)
            XCTAssertLessThan(g.hitSpeed, 14, "\(fresh.fullRate) \(fresh.dead)")
            XCTAssertTrue(out.last!.blocked && out.last!.resting, "\(fresh.fullRate) \(fresh.dead)")
            d.release(.right)
            d.press(.left, at: t, live: g.report)
            _ = run(&d, &g, &t, 2)
            XCTAssertLessThan(g.yaw, 224)
        }
    }

    func testLeavesAnEndItStartsOnEvenPastTheKnownRange() {
        var g = FakeGimbal(fullRate: 120, dead: 0.01)
        g.pan = -60...240
        g.yaw = 235
        var t = 0.0, d = GimbalArrowDrive(bounds: bounds, speed: .two)
        d.press(.left, at: t, live: g.report)
        _ = run(&d, &g, &t, 3)
        XCTAssertLessThan(g.yaw, 232)
    }

    func testTiltMovesAlone() {
        var g = FakeGimbal(fullRate: 120, dead: 0.01), t = 0.0
        var d = GimbalArrowDrive(bounds: bounds, speed: .three)
        d.press(.down, at: t, live: g.report)
        _ = run(&d, &g, &t, 0.1)
        d.release(.down)
        _ = run(&d, &g, &t, 4)
        XCTAssertEqual(g.pitch, -5, accuracy: 1.25)
        XCTAssertEqual(g.yaw, 0)
    }

    func testZoomDoublesInTheChosenTimeAndStaysInRange() {
        for speed in ZoomDrive.Speed.allCases {
            var z = 1.0
            for _ in 0..<Int((speed.secondsPerDoubling / 0.05).rounded()) {
                z = ZoomDrive.next(z, zoomIn: true, speed: speed, dt: 0.05, max: 4)
            }
            XCTAssertEqual(z, 2, accuracy: 1e-6)
        }
        XCTAssertEqual(ZoomDrive.next(2, zoomIn: true, speed: .three, dt: 0.05, max: 2), 2)
        XCTAssertEqual(ZoomDrive.next(1, zoomIn: false, speed: .three, dt: 0.05, max: 2), 1)
    }

    func testZoomBreathesInAndOut() {
        for speed in ZoomDrive.Speed.allCases {
            for zoomIn in [true, false] {
                var z = ZoomGlide(from: zoomIn ? 1 : 4, zoomIn: zoomIn, max: 4)
                var rates: [Double] = [], last = z.factor
                for i in 0..<120 {
                    let next = z.tick(dt: 0.05, held: i < 40, speed: speed)
                    rates.append(abs(log2(next / last)) / 0.05 * speed.secondsPerDoubling); last = next
                }
                XCTAssertLessThan(rates[1], 0.06)
                XCTAssertLessThan(zip(rates, rates.dropFirst()).map { abs($1 - $0) }.max()!, 0.14)
                XCTAssertTrue(z.finished)
                XCTAssertEqual(rates.last!, 0)
            }
        }
        var end = ZoomGlide(from: 3.5, zoomIn: true, max: 4)
        for _ in 0..<200 { _ = end.tick(dt: 0.05, held: true, speed: .three) }
        XCTAssertEqual(end.factor, 4)
        var tap = ZoomGlide(from: 1, zoomIn: true, max: 4)
        for i in 0..<60 { _ = tap.tick(dt: 0.05, held: i < 1, speed: .three) }
        XCTAssertGreaterThan(tap.factor, 1.01)
    }
}
