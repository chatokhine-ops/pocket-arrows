import Testing
@testable import OpenCineMotion

@Suite struct GimbalReturnWatchTests {
    func at(_ yaw: Double, _ pitch: Double = 1) -> GimbalWaypoint { GimbalWaypoint(yawDeg: yaw, pitchDeg: pitch, zoom: 1) }
    func run(back: Double, pause: Double) -> GimbalReturnWatch {
        var w = GimbalReturnWatch()
        for i in 0..<20 { w.note(at(80), zoom: 2, at: Double(i) * 0.5) }
        w.note(nil, zoom: 1, at: 10)
        for i in 0..<10 { w.note(at(back), zoom: 1, at: 10 + pause + Double(i) * 0.5) }
        return w
    }
    @Test func offersTheOldFramingAfterARestart() {
        let w = run(back: 0, pause: 20)
        #expect(w.offer?.yaw == 80 && w.offer?.zoom == 2 && w.offer?.pitch == 1)
    }
    @Test func staysQuietOtherwise() {
        #expect(run(back: 81, pause: 20).offer == nil)
        // Carried or turned by hand meanwhile: not a restart.
        #expect(run(back: 40, pause: 20).offer == nil)
        #expect(run(back: 0, pause: 900).offer == nil)
        var w = GimbalReturnWatch()
        for i in 0..<100 { w.note(at(Double(i)), zoom: 1, at: Double(i) * 0.5) }
        #expect(w.offer == nil)
        w = run(back: 0, pause: 20)
        w.note(at(0), zoom: 1, at: 300)
        #expect(w.offer == nil)
    }
}
