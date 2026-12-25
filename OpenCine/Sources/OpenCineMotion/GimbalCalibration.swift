import Foundation

/// The camera's own gimbal calibration, as Mimo starts and follows it on an Osmo Pocket 3
/// (captured 2026-12-25): `0x04/0x08` `00` is answered with a result byte, then `0x04/0x30`
/// repeats `percent, 1` while the gimbal works and ends with `100, 0`.
public struct GimbalCalibration: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case running(percent: Int)
        case finished
        case failed(String)
    }

    public private(set) var phase = Phase.idle
    private var heardAt = 0.0
    private var answered = false

    static let answerLimit = 5.0
    static let silenceLimit = 15.0

    public init() {}

    public var isRunning: Bool { if case .running = phase { true } else { false } }
    public var percent: Int { if case .running(let value) = phase { value } else { 0 } }

    public mutating func start(at now: Double) {
        phase = .running(percent: 0)
        heardAt = now
        answered = false
    }

    /// The camera's answer to the start command.
    public mutating func noteAnswer(_ payload: [UInt8], at now: Double) {
        guard isRunning, let result = payload.first else { return }
        heardAt = now
        answered = true
        if result != 0 { phase = .failed("The camera refused to calibrate (code \(result)).") }
    }

    /// One progress push. Pushes left over from an earlier run do not count before the answer.
    public mutating func noteProgress(_ payload: [UInt8], at now: Double) {
        guard isRunning, answered, payload.count >= 2 else { return }
        heardAt = now
        let value = min(100, Int(payload[0]))
        if payload[1] == 1 {
            phase = .running(percent: max(percent, value))
        } else {
            phase = value == 100 ? .finished : .failed("The camera stopped the calibration at \(value)%.")
        }
    }

    public mutating func tick(at now: Double) {
        guard isRunning else { return }
        if now - heardAt > (answered ? Self.silenceLimit : Self.answerLimit) {
            phase = .failed(answered ? "The camera stopped reporting the calibration." : "The camera did not answer.")
        }
    }

    public mutating func fail(_ reason: String) { if isRunning { phase = .failed(reason) } }
}
