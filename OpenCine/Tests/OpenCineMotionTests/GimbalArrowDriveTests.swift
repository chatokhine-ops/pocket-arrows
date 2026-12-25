import XCTest
@testable import OpenCineMotion

final class GimbalArrowDriveTests: XCTestCase {
    private let bounds = MotionBounds(pan: -48...225, tilt: -44...70)
    private func live(_ yaw: Double = 0, _ pitch: Double = 0) -> GimbalWaypoint {
        GimbalWaypoint(yawDeg: yaw, pitchDeg: pitch, zoom: 1, nativePitchDeg: 170)
    }
    /// Runs the 20 Hz pump and returns every target.
    private func run(_ d: inout GimbalArrowDrive, from t: inout Double, seconds: Double, invert: Bool = false)
        -> [GimbalWaypoint] {
        var out: [GimbalWaypoint] = []
        for _ in 0..<Int((seconds / 0.05).rounded()) {
            t += 0.05
            guard let p = d.tick(at: t, dt: 0.05, invertPan: invert) else { break }
            out.append(p)
        }
        return out
    }

    func testTapTurnsExactlyOneStepThenEnds() throws {
        for speed in GimbalArrowDrive.Speed.allCases {
            var d = try XCTUnwrap(GimbalArrowDrive(live: live(), bounds: bounds, speed: speed))
            var t = 0.0
            d.press(.right, at: t, invertPan: false); d.release(.right)
            let path = run(&d, from: &t, seconds: 6)
            XCTAssertEqual(path.last!.yawDeg, speed.step, accuracy: 1e-9)
            XCTAssertEqual(path.last!.pitchDeg, 0)
            XCTAssertLessThan(Double(path.count) * 0.05, 3)
            XCTAssertTrue(zip(path, path.dropFirst()).allSatisfy { $0.yawDeg <= $1.yawDeg })
        }
    }

    func testFastTapsAddUpExactly() throws {
        var d = try XCTUnwrap(GimbalArrowDrive(live: live(), bounds: bounds, speed: .two))
        var t = 0.0, path: [GimbalWaypoint] = []
        for _ in 0..<5 {
            d.press(.left, at: t, invertPan: false); d.release(.left)
            path += run(&d, from: &t, seconds: 0.1)
        }
        path += run(&d, from: &t, seconds: 5)
        XCTAssertEqual(path.last!.yawDeg, -10, accuracy: 1e-9)
    }

    func testHoldTurnsAtTheChosenRateAndStopsSoftly() throws {
        for speed in GimbalArrowDrive.Speed.allCases {
            var d = try XCTUnwrap(GimbalArrowDrive(live: live(), bounds: bounds, speed: speed))
            var t = 0.0
            d.press(.right, at: t, invertPan: false)
            let moving = run(&d, from: &t, seconds: 3)
            let n = moving.count
            XCTAssertEqual((moving[n - 1].yawDeg - moving[n - 21].yawDeg), speed.rate, accuracy: 0.01)
            d.release(.right)
            let stop = run(&d, from: &t, seconds: 3)
            XCTAssertLessThanOrEqual(stop.last!.yawDeg - moving.last!.yawDeg, speed.rate * 0.25)
            XCTAssertGreaterThanOrEqual(stop.last!.yawDeg, moving.last!.yawDeg)
            let all = [moving.last!] + stop
            for (a, b) in zip(all, all.dropFirst()) {
                XCTAssertLessThanOrEqual(abs(b.yawDeg - a.yawDeg), speed.rate * 0.05 + 1e-6)
            }
        }
    }

    func testTiltMovesNativePitchTheOtherWayAndLeavesPan() throws {
        var d = try XCTUnwrap(GimbalArrowDrive(live: live(12, 5), bounds: bounds, speed: .three))
        var t = 0.0
        d.press(.up, at: t, invertPan: false); d.release(.up)
        let last = run(&d, from: &t, seconds: 5).last!
        XCTAssertEqual(last.pitchDeg, 10, accuracy: 1e-9)
        XCTAssertEqual(last.nativePitchDeg!, 165, accuracy: 1e-9)
        XCTAssertEqual(last.yawDeg, 12)
    }

    func testInvertedPictureStillTurnsTowardTheArrow() throws {
        var d = try XCTUnwrap(GimbalArrowDrive(live: live(90), bounds: bounds, speed: .two))
        var t = 0.0
        d.press(.right, at: t, invertPan: true); d.release(.right)
        XCTAssertEqual(run(&d, from: &t, seconds: 5, invert: true).last!.yawDeg, 88, accuracy: 1e-9)
    }

    func testNeverLeavesTheReach() throws {
        var d = try XCTUnwrap(GimbalArrowDrive(live: live(220, 65), bounds: bounds, speed: .three))
        var t = 0.0
        d.press(.right, at: t, invertPan: false); d.press(.up, at: t, invertPan: false)
        let path = run(&d, from: &t, seconds: 4)
        XCTAssertTrue(path.allSatisfy(bounds.contains))
        XCTAssertEqual(path.last!.yawDeg, 225)
        XCTAssertEqual(path.last!.pitchDeg, 70)
    }

    func testRejectsPoseItCannotDriveFrom() {
        XCTAssertNil(GimbalArrowDrive(live: live(0, 80), bounds: bounds, speed: .one))
        XCTAssertNil(GimbalArrowDrive(
            live: GimbalWaypoint(yawDeg: 0, pitchDeg: 0, zoom: 1), bounds: bounds, speed: .one))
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
