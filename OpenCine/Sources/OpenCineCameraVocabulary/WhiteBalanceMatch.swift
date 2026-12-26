import Foundation

/// Finds the Custom Kelvin that gives the same picture as before. A higher Kelvin makes the
/// picture warmer, so a picture that turned bluer needs more.
public struct WhiteBalanceMatch: Equatable, Sendable {
    /// Closer than this, in codes of the 8-bit color difference, nobody sees a change.
    public static let tolerance = 1.0

    public private(set) var kelvin: Int
    public private(set) var settled = false
    private var bluer: (kelvin: Int, by: Double)?
    private var warmer: (kelvin: Int, by: Double)?

    public init(start: Int) { kelvin = start }

    /// `difference` is how much bluer the picture is than it was. The next Kelvin to try, or nil
    /// when this one stays.
    public mutating func next(difference: Double) -> Int? {
        if abs(difference) <= Self.tolerance { settled = true; return nil }
        if difference > 0 { bluer = (kelvin, difference) } else { warmer = (kelvin, -difference) }
        let wanted: Double
        if let bluer, let warmer {
            // Between a value too blue and one too warm, by their distances.
            let share = bluer.by / (bluer.by + warmer.by)
            wanted = Double(bluer.kelvin) + Double(warmer.kelvin - bluer.kelvin) * share
        } else {
            wanted = Double(kelvin) + (difference > 0 ? 400 : -400)
        }
        let rounded = min(10_000, max(2_000, Int((wanted / 100).rounded()) * 100))
        guard rounded != kelvin, rounded != bluer?.kelvin, rounded != warmer?.kelvin else {
            settled = true
            return nil
        }
        kelvin = rounded
        return rounded
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.kelvin == b.kelvin && a.settled == b.settled && a.bluer?.kelvin == b.bluer?.kelvin
            && a.warmer?.kelvin == b.warmer?.kelvin
    }
}
