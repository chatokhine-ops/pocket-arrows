import Foundation

/// Finds which of the camera's own settings holds its sounds. The operator switches the sounds on
/// the camera itself, on, off and on again; the setting that followed all three times is the one.
/// It is only ever written with the two values the camera itself reported.
public struct CameraSoundSetting: Codable, Equatable, Sendable {
    public var id: UInt16
    public var on: UInt8
    public var off: UInt8

    public init(id: UInt16, on: UInt8, off: UInt8) {
        self.id = id
        self.on = on
        self.off = off
    }

    /// Settings this app already knows by another meaning.
    static let taken: Set<UInt16> = [0x0009, 0x000F, 0x001A, 0x0020, 0x0038, 0x0039, 0x003B, 0x0044, 0x004C]

    public static func candidates(
        on first: [UInt16: [UInt8]], off: [UInt16: [UInt8]], onAgain: [UInt16: [UInt8]]
    ) -> [CameraSoundSetting] {
        first.keys.sorted().compactMap { id in
            guard !taken.contains(id), let a = first[id], let b = off[id], let c = onAgain[id],
                a.count == 1, b.count == 1, a == c, a != b
            else { return nil }
            return CameraSoundSetting(id: id, on: a[0], off: b[0])
        }
    }

    /// Every setting that differs between two readings, for the diagnostics.
    public static func differences(_ a: [UInt16: [UInt8]], _ b: [UInt16: [UInt8]]) -> [String] {
        a.keys.sorted().compactMap { id in
            guard let x = a[id], let y = b[id], x != y else { return nil }
            func hex(_ v: [UInt8]) -> String { v.prefix(16).map { String(format: "%02X", $0) }.joined() }
            return String(format: "%04X:", id) + hex(x) + ">" + hex(y)
        }
    }
}
