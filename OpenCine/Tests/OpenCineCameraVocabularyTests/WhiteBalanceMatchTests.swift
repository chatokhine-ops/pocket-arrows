import Testing
@testable import OpenCineCameraVocabulary

@Suite struct WhiteBalanceMatchTests {
    /// A camera whose picture equals Auto's at `goal`.
    func run(_ start: Int, goal: Double, gain: Double = 1) -> (match: WhiteBalanceMatch, set: [Int]) {
        var match = WhiteBalanceMatch(start: start), set = [start]
        while set.count < 12 {
            let bluer = gain * 0.26 * (1_000_000 / Double(match.kelvin) - 1_000_000 / goal)
            guard let next = match.next(difference: bluer) else { break }
            set.append(next)
        }
        return (match, set)
    }
    @Test(arguments: [(3000, 3000.0), (3000, 2960.0), (2600, 3000.0), (4000, 5000.0), (5000, 4300.0), (6500, 5200.0)],
        [0.6, 1.0, 1.7])
    func endsAtTheClosestStep(_ c: (Int, Double), gain: Double) {
        let (match, set) = run(c.0, goal: c.1, gain: gain)
        #expect(abs(Double(match.kelvin) - c.1) <= 160, "\(set)")
        #expect(set.count <= 6, "\(set)")
        #expect(match.kelvin == match.best?.kelvin)
    }
    /// The log of 26 Dec 2026: 1.5 codes too warm at 3000 K made the old search jump to 2600 K.
    @Test func aSmallErrorMakesNoLargeStep() {
        var match = WhiteBalanceMatch(start: 3000)
        #expect(match.next(difference: -1.46) == 2900 || match.kelvin == 3000)
    }
    @Test func aStepThatMadeItWorseIsTakenBack() {
        var match = WhiteBalanceMatch(start: 3000)
        #expect(match.next(difference: -1.8) == 2900)
        #expect(match.next(difference: 2.4) == 3000)
        #expect(match.next(difference: -1.8) == nil && match.kelvin == 3000)
    }
    @Test func theTableStartsNearTheAnswerInEachLight() {
        var table = AutoKelvinTable()
        #expect(table.custom(for: 2900) == 2900 && table.custom(for: 4000) == 5000)
        table.learn(reported: 4000, custom: 4600)
        #expect(table.custom(for: 4100) == 4700 && table.custom(for: 3000) == 3000)
    }
}
