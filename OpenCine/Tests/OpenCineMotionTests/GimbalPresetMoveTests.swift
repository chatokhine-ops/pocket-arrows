import XCTest
@testable import OpenCineMotion

final class GimbalPresetMoveTests: XCTestCase {
    private let bounds = MotionBounds(pan: -57...234, tilt: -118...69)
    private struct Cam {
        var k: Double, dead: Double, sense = 1.0
        var yaw = 0.0, pitch = 0.0, vy = 0.0, vp = 0.0, stuck = false
        var past: [GimbalWaypoint] = []
        mutating func move(_ o: GimbalPresetMove.Output, _ dt: Double) {
            func v(_ u: Double) -> Double { abs(u) < dead ? 0 : (u - (u < 0 ? -dead : dead)) * k * sense }
            vy += ((stuck ? 0 : v(o.yaw)) - vy) * 0.6; vp += (v(o.pitch) - vp) * 0.6
            yaw += vy * dt; pitch += vp * dt
            past.append(.init(yawDeg: (yaw * 10).rounded() / 10, pitchDeg: (pitch * 10).rounded() / 10, zoom: 1))
        }
        var report: GimbalWaypoint { past.isEmpty ? .init(yawDeg: yaw, pitchDeg: pitch, zoom: 1) : past[max(0, past.count - 3)] }
    }
    private func run(_ m: inout GimbalPresetMove, _ c: inout Cam, _ seconds: Double, _ t: inout Double) -> [GimbalPresetMove.Output] {
        var out: [GimbalPresetMove.Output] = []
        for _ in 0..<Int(seconds / 0.04) where m.phase == .running {
            t += 0.04
            let o = m.tick(at: t, live: c.report); c.move(o, 0.04); out.append(o)
        }
        return out
    }
    private func move(_ c: Cam, to p: GimbalPreset, _ s: Double, zoom: Double = 1) -> GimbalPresetMove {
        GimbalPresetMove(from: c.report, zoom: zoom, to: p, seconds: s, bounds: bounds, maxZoom: 2, motors: [], senses: [], at: 0)!
    }

    func testFiveMusiciansBackAndForthArriveTogetherWithZoom() {
        let stage = [(-30.0, 2.0, 1.0), (-12, 5, 1.6), (4, 0, 2), (22, -6, 1.3), (45, 3, 1)]
            .map { GimbalPreset(name: "x", yaw: $0.0, pitch: $0.1, zoom: $0.2) }
        for k in [60.0, 120, 200] { for dead in [0.0, 0.03] { for seconds in [2.0, 5, 15] {
            var c = Cam(k: k, dead: dead), motors: [GimbalArrowDrive.Motor] = [], zoom = 1.0
            for p in stage + stage.reversed() {
                var t = 0.0
                var m = GimbalPresetMove(from: c.report, zoom: zoom, to: p, seconds: seconds, bounds: bounds, maxZoom: 2, motors: motors, senses: [], at: 0)!
                let out = run(&m, &c, 60, &t)
                let note = "\(k) \(dead) \(seconds)"
                XCTAssertEqual(m.phase, .arrived, note)
                XCTAssertEqual(c.yaw, p.yaw, accuracy: 1.5, note); XCTAssertEqual(c.pitch, p.pitch, accuracy: 1.5, note)
                XCTAssertLessThan(t, m.duration + 3.2, note)
                zoom = out.last!.zoom; XCTAssertEqual(zoom, p.zoom, accuracy: 0.01)
                for (a, b) in zip([GimbalPresetMove.Output()] + out, out.dropLast()) {
                    XCTAssertLessThan(abs(b.yaw - a.yaw), 0.05, note)
                }
                motors = m.motors
            }
        } } }
    }
    func testShortTimeIsStretchedToASafeRate() {
        XCTAssertGreaterThan(move(Cam(k: 120, dead: 0), to: .init(name: "", yaw: 200, pitch: 0, zoom: 1), 2).duration, 8)
    }
    func testAnAxisThatAnswersTheOtherWayIsTurnedRound() {
        var c = Cam(k: 120, dead: 0, sense: -1), t = 0.0
        var m = move(c, to: .init(name: "", yaw: 30, pitch: 0, zoom: 1), 5)
        _ = run(&m, &c, 20, &t)
        XCTAssertEqual(c.yaw, 30, accuracy: 0.8); XCTAssertEqual(m.senses[0], -1); XCTAssertEqual(m.phase, .arrived)
    }
    func testABlockedGimbalLetsGo() {
        var c = Cam(k: 120, dead: 0), t = 0.0
        c.stuck = true
        var m = move(c, to: .init(name: "", yaw: 40, pitch: 0, zoom: 1), 5)
        _ = run(&m, &c, 20, &t)
        XCTAssertEqual(m.phase, .failed); XCTAssertLessThan(t, 5)
    }
    func testStopEasesToRest() {
        var c = Cam(k: 120, dead: 0), t = 0.0
        var m = move(c, to: .init(name: "", yaw: 40, pitch: 0, zoom: 2), 4)
        _ = run(&m, &c, 2, &t); m.stop()
        XCTAssertLessThan(run(&m, &c, 5, &t).count, 25); XCTAssertEqual(m.phase, .failed); XCTAssertLessThan(c.yaw, 32)
    }
    func testRejectsAFramingOutOfRange() {
        XCTAssertNil(GimbalPresetMove(from: .init(yawDeg: 0, pitchDeg: 0, zoom: 1), zoom: 1, to: .init(name: "", yaw: -80, pitch: 0, zoom: 1), seconds: 3, bounds: bounds, maxZoom: 2, motors: [], senses: [], at: 0))
    }
}
