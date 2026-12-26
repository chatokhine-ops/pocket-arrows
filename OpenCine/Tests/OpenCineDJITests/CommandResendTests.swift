import Testing
@testable import OpenCineDJI

@Suite struct CommandResendTests {
    @Test func aTakenCommandIsForgottenAndNothingIsRepeated() {
        var link = CommandResend()
        for i in 0..<20 {
            let now = Double(i) * 0.3
            link.note(seq: UInt16(i * 8), bytes: [UInt8(i)], now: now)
            link.reported(cursor: UInt16(i * 8), now: now + 0.05)
            #expect(link.due(now: now + 0.29).isEmpty && link.waiting == 0)
        }
    }
    @Test func aLostCommandAndThoseAfterItGoAgainInOrder() {
        var link = CommandResend()
        for i in 0..<3 { link.note(seq: 0xFFF0 &+ UInt16(i * 8), bytes: [UInt8(i)], now: 0) }
        link.reported(cursor: 0xFFF0, now: 0.2)
        #expect(link.due(now: 0.3).isEmpty)
        link.reported(cursor: 0xFFF0, now: 0.44)
        #expect(link.due(now: 0.46) == [[1], [2]])
        #expect(link.due(now: 0.5).isEmpty)
        link.reported(cursor: 0x0000, now: 0.55)
        #expect(link.waiting == 0 && !link.isStuck(now: 10))
    }
    @Test func withoutAReportNothingIsRepeated() {
        var link = CommandResend()
        link.note(seq: 8, bytes: [1], now: 0)
        #expect(link.due(now: 2).isEmpty && !link.isStuck(now: 9))
    }
    @Test func aCameraThatTakesNothingIsStuckAndOldCommandsAreNotRepeated() {
        var link = CommandResend()
        link.note(seq: 8, bytes: [1], now: 0)
        var count = 0
        for step in 1...80 {
            let now = Double(step) * 0.05
            link.reported(cursor: 0, now: now)
            count += link.due(now: now).count
            #expect(link.isStuck(now: now) == (now >= 3))
        }
        #expect(count >= 8 && count <= 12)
    }
}
