/// The first Manual setting after Auto. The picture keeps its brightness: the shutter takes the
/// calm half-turn speed for the frame rate, and the ISO makes up for the change.
public struct ManualExposureStart: Equatable, Sendable {
    public var iso: IsoIndex
    public var shutterDenom: Int

    /// Shutter speeds a card shows: the usual ones the camera has, and the one in use.
    public static func shutters(available: [Int], current: Int) -> [Int] {
        let usual = [25, 30, 50, 60, 100, 120, 200, 250, 500, 1000]
        let shown = Set(available.filter(usual.contains) + (current > 0 ? [current] : []))
        return shown.sorted()
    }

    /// `iso` and `denom` are what Auto uses now. Nil when the camera offers no ISO.
    public init?(iso: Int, denom: Int, fps: Int, isos: [IsoIndex], denoms: [Int]) {
        let wanted = max(2 * fps, 50)
        let shutter = denoms.min { abs($0 - wanted) < abs($1 - wanted) } ?? wanted
        let start = iso > 0 ? iso : 400
        let even = denom > 0 ? Double(start) * Double(shutter) / Double(denom) : Double(start)
        guard let index = IsoIndex.nearest(to: Int(even.rounded()), available: isos) else { return nil }
        self.iso = index
        shutterDenom = shutter
    }
}
