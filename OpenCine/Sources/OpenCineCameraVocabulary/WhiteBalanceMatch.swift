import Foundation

/// Finds the Custom Kelvin that gives the same picture as Auto did. A higher Kelvin makes the
/// picture warmer, so a picture that turned bluer needs more. Works in mireds (a million divided
/// by the Kelvin): 100 K is a big step at 3000 K and a small one at 6000 K.
public struct WhiteBalanceMatch: Equatable, Sendable {
    /// Closer than this, in codes of the 8-bit color difference, nobody sees a change.
    public static let tolerance = 1.0
    /// Codes for one mired, measured on a Pocket 3: 2600 K instead of 3000 K was 13 codes bluer.
    static let slope = 0.26

    public struct Try: Equatable, Sendable {
        public let kelvin: Int
        public let difference: Double
    }

    public private(set) var kelvin: Int
    /// The closest setting seen, which is the one that stays.
    public private(set) var best: Try?
    private var tried: [Try] = []
    public private(set) var isFinished = false

    public init(start: Int) { kelvin = start }

    /// `difference` is how much bluer the picture is than it was. The next Kelvin to set, or nil
    /// when the present one stays.
    public mutating func next(difference: Double) -> Int? {
        guard !isFinished else { return nil }
        let now = Try(kelvin: kelvin, difference: difference)
        tried.append(now)
        if best.map({ abs(difference) < abs($0.difference) }) ?? true { best = now }
        guard abs(difference) > Self.tolerance, tried.count < 5 else { return finish() }
        // How strongly this light answers, from the last two settings when they tell it.
        var slope = Self.slope
        if tried.count > 1 {
            let last = tried[tried.count - 2]
            let measured = (difference - last.difference) / (Self.mired(kelvin) - Self.mired(last.kelvin))
            if measured > Self.slope / 3, measured < Self.slope * 3 { slope = measured }
        }
        let change = min(80, max(-80, difference / slope))
        let wanted = 1_000_000 / max(80, Self.mired(kelvin) - change)
        let target = min(10_000, max(2_000, Int((wanted / 100).rounded()) * 100))
        guard !tried.contains(where: { $0.kelvin == target }) else { return finish() }
        kelvin = target
        return target
    }

    /// Goes back to the closest setting when the present one is not it.
    private mutating func finish() -> Int? {
        isFinished = true
        guard let best, best.kelvin != kelvin else { return nil }
        kelvin = best.kelvin
        return best.kelvin
    }

    private static func mired(_ kelvin: Int) -> Double { 1_000_000 / Double(kelvin) }
}

/// What the Kelvin a Pocket 3 reports in Auto is in Custom. The two agree in warm light and drift
/// apart in cooler light, so one ratio for all lights starts the search with a wrong color. Every
/// lock adds what it found, for lights like that one.
public struct AutoKelvinTable: Equatable, Sendable {
    /// Reported Kelvin, rounded to 200, to the Custom Kelvin that looked the same.
    public private(set) var learned: [Int: Int]

    public init(learned: [Int: Int] = [:]) { self.learned = learned }

    public mutating func learn(reported: Int, custom: Int) { learned[Self.key(reported)] = custom }

    public func custom(for reported: Int) -> Int {
        let nearest = learned.min { abs($0.key - reported) < abs($1.key - reported) }
        let ratio: Double
        if let nearest, abs(nearest.key - reported) <= 300 {
            ratio = Double(nearest.value) / Double(nearest.key)
        } else {
            // Seen on his camera: 3000 K reported looked like 3000 K, 4000 K like 5000 K.
            ratio = 1 + 0.25 * min(1, max(0, Double(reported - 3000) / 1000))
        }
        return min(10_000, max(2_000, Int((Double(reported) * ratio / 100).rounded()) * 100))
    }

    private static func key(_ kelvin: Int) -> Int { Int((Double(kelvin) / 200).rounded()) * 200 }
}
