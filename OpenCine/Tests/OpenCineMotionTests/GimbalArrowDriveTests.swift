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
        func rate(_ u: Double) -> Double { abs(u) < dead ? 0 : u * fullRate }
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

    func testTapMovesAboutOneStepAndNeverBack() {
        for speed in GimbalArrowDrive.Speed.allCases {
            for fresh in gimbals {
                var g = fresh, t = 0.0, d = GimbalArrowDrive(bounds: bounds, speed: speed)
                d.press(.right, at: t, live: g.report)
                var out = run(&d, &g, &t, 0.12)
                d.release(.right)
                out += run(&d, &g, &t, 6)
                XCTAssertEqual(g.yaw, speed.step, accuracy: max(0.45, speed.step * 0.25), "\(speed) \(fresh.fullRate) \(fresh.dead)")
                XCTAssertTrue(out.allSatisfy { $0.x >= 0 && $0.x <= speed.maxThrow && $0.y == 0 })
                XCTAssertTrue(d.isIdle)
                XCTAssertTrue(out.last!.resting)
            }
        }
    }

    func testHoldSettlesOnTheChosenRateAndStops() {
        for speed in GimbalArrowDrive.Speed.allCases {
            for fresh in gimbals where fresh.fullRate * speed.maxThrow > speed.rate * 1.1 && fresh.dead * fresh.fullRate < speed.rate {
                var g = fresh, t = 0.0, d = GimbalArrowDrive(bounds: bounds, speed: speed)
                d.press(.right, at: t, live: g.report)
                _ = run(&d, &g, &t, 3)
                let a = g.yaw
                _ = run(&d, &g, &t, 1)
                XCTAssertEqual(g.yaw - a, speed.rate, accuracy: speed.rate * 0.35, "\(speed) \(fresh.fullRate) \(fresh.dead)")
                let atRelease = g.yaw
                d.release(.right)
                let out = run(&d, &g, &t, 2)
                XCTAssertLessThan(g.yaw - atRelease, speed.rate * 0.5 + 0.5)
                XCTAssertTrue(out.last!.resting && d.isIdle)
            }
        }
    }

    func testSlowsBeforeTheEndThenLetsGoAndComesBack() {
        for fresh in gimbals {
            var g = fresh
            g.yaw = 170
            var t = 0.0, d = GimbalArrowDrive(bounds: bounds, speed: .three)
            d.press(.right, at: t, live: g.report)
            let out = run(&d, &g, &t, 25)
            XCTAssertLessThan(g.hitSpeed, 15, "\(fresh.fullRate)")
            XCTAssertTrue(out.last!.blocked && out.last!.resting)
            d.release(.right)
            d.press(.left, at: t, live: g.report)
            _ = run(&d, &g, &t, 1.5)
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
}
