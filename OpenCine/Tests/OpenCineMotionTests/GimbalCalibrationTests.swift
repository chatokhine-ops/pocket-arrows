import Testing
@testable import OpenCineMotion

@Suite struct GimbalCalibrationTests {
    /// The progress values of the captured Pocket 3 run.
    @Test func followsTheCapturedRun() {
        var run = GimbalCalibration()
        run.start(at: 0)
        run.noteProgress([0x64, 0], at: 0.1)
        #expect(run.phase == .running(percent: 0))
        run.noteAnswer([0], at: 0.2)
        for (index, value) in [0x0d, 0x0f, 0x14, 0x19, 0x1e, 0x28, 0x46, 0x50].enumerated() {
            run.noteProgress([UInt8(value), 1], at: Double(index))
            run.tick(at: Double(index) + 1)
            #expect(run.phase == .running(percent: value))
        }
        run.noteProgress([0x64, 0], at: 9)
        #expect(run.phase == .finished)
        run.noteProgress([0x64, 0], at: 9.1)
        #expect(run.phase == .finished)
    }

    @Test func refusalSilenceAndEarlyEndFail() {
        var refused = GimbalCalibration()
        refused.start(at: 0)
        refused.noteAnswer([0xE0], at: 1)
        #expect(!refused.isRunning)
        var silent = GimbalCalibration()
        silent.start(at: 0)
        silent.tick(at: 4)
        #expect(silent.isRunning)
        silent.tick(at: 6)
        #expect(silent.phase == .failed("The camera did not answer."))
        var early = GimbalCalibration()
        early.start(at: 0)
        early.noteAnswer([0], at: 1)
        early.noteProgress([40, 0], at: 2)
        #expect(early.phase == .failed("The camera stopped the calibration at 40%."))
    }
}
