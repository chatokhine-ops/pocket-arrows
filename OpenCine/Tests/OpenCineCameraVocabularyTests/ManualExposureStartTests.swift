import OpenCineCameraVocabulary
import Testing

@Suite struct ManualExposureStartTests {
    let isos: [IsoIndex] = [.auto, .iso100, .iso200, .iso400, .iso800, .iso1600]
    let denoms = [25, 30, 40, 50, 60, 100, 120, 200, 8000]
    @Test func brightnessStaysTheSame() {
        let start = ManualExposureStart(iso: 800, denom: 100, fps: 25, isos: isos, denoms: denoms)
        #expect(start?.shutterDenom == 50 && start?.iso == .iso400)
        let slow = ManualExposureStart(iso: 800, denom: 50, fps: 50, isos: isos, denoms: denoms)
        #expect(slow?.shutterDenom == 100 && slow?.iso == .iso1600)
    }
    @Test func unknownReadingsStillStart() {
        #expect(ManualExposureStart(iso: -1, denom: -1, fps: 0, isos: isos, denoms: [])?.iso == .iso400)
        #expect(ManualExposureStart(iso: 100, denom: 50, fps: 25, isos: [.auto], denoms: denoms) == nil)
    }
    @Test func theCardShowsUsualSpeedsAndTheOneInUse() {
        #expect(ManualExposureStart.shutters(available: denoms, current: 8000) == [25, 30, 50, 60, 100, 120, 200, 8000])
    }
}
