import OpenCineCameraVocabulary
import Testing

@Suite struct CameraSoundFinderTests {
    @Test func onlyTheSettingThatFollowedAllThreeTimesIsFound() {
        let on: [UInt16: [UInt8]] = [1: [1], 2: [50], 3: [1, 2], 4: [0], 0x20: [1], 5: [7]]
        let off: [UInt16: [UInt8]] = [1: [0], 2: [49], 3: [0, 2], 4: [0], 0x20: [0], 5: [8]]
        let again: [UInt16: [UInt8]] = [1: [1], 2: [48], 3: [1, 2], 4: [0], 0x20: [1]]
        #expect(CameraSoundSetting.candidates(on: on, off: off, onAgain: again) == [.init(id: 1, on: 1, off: 0)])
    }
}
