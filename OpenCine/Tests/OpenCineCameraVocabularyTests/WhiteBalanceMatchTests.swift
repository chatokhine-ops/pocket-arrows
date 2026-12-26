import Testing
@testable import OpenCineCameraVocabulary

@Suite struct WhiteBalanceMatchTests {
    /// A camera whose picture matches at `target`, 1 code bluer per 150 K below it.
    func run(from start: Int, target: Int) -> (WhiteBalanceMatch, Int) {
        var match = WhiteBalanceMatch(start: start), steps = 0
        while let _ = match.next(difference: Double(target - match.kelvin) / 150), steps < 10 { steps += 1 }
        return (match, steps)
    }
    @Test(arguments: [(4000, 5000), (5000, 5000), (5000, 4300), (5000, 5900)])
    func findsTheSameColorWithinFiveTries(start: Int, target: Int) {
        let (match, steps) = run(from: start, target: target)
        #expect(abs(match.kelvin - target) <= 150 && steps <= 4 && match.settled)
    }
    @Test func aBluerPictureAsksForMoreKelvin() {
        var match = WhiteBalanceMatch(start: 4000)
        #expect(match.next(difference: 5) == 4400)
    }
}
