import Foundation

/// Lets a new H.264 decoder go on from a picture the last one had decoded, without a keyframe from
/// the camera. The picture is written as an intra picture of raw samples (I_PCM), without loss,
/// under the camera's own parameter sets; the pictures that follow it get their numbers counted
/// from it. Nil wherever the stream has something this does not know.
public struct AvcPictureSeed: Sendable, Equatable {
    fileprivate let sps: SPS
    private let pps: PPS
    /// Of the picture the decoder goes on from.
    private let frameNum: Int
    private let pocLsb: Int

    /// The coded size, without cropping.
    public var width: Int { sps.mbWidth * 16 }
    public var height: Int { sps.mbHeight * 16 }
    /// The stream's samples use 0-255; a decoder may hand them out as 16-235.
    public var fullRange: Bool { sps.fullRange }

    /// `slice` is the first slice NAL of the picture the decoder goes on from.
    public init?(sps spsNAL: [UInt8], pps ppsNAL: [UInt8], slice: [UInt8]) {
        guard let sps = SPS(spsNAL), let pps = PPS(ppsNAL), let header = SliceStart(slice, sps: sps),
            slice[0] & 0x60 != 0, header.pps == pps.id
        else { return nil }
        self.sps = sps
        self.pps = pps
        frameNum = header.frameNum
        pocLsb = header.pocLsb ?? 0
    }

    /// The count of the pictures that follow the seed.
    public var numbering: AvcNumbering { AvcNumbering(sps: sps, frame: frameNum, poc: pocLsb) }

    /// The seed picture as one IDR slice NAL. `luma` has width x height samples, `chroma` the two
    /// colors interleaved at half size each way (NV12), both without padding.
    public func intraPicture(luma: [UInt8], chroma: [UInt8]) -> [UInt8]? {
        guard luma.count == width * height, chroma.count == width * height / 2 else { return nil }
        var out = BitWriter(capacity: width * height * 3 / 2 + sps.mbWidth * sps.mbHeight * 8 + 64)
        out.put(0x65, 8)
        out.ue(0)
        out.ue(7)
        out.ue(pps.id)
        out.put(0, sps.frameNumBits)
        out.ue(0)
        if sps.pocType == 0 {
            out.put(0, sps.pocBits)
            if pps.pocPresent { out.se(0) }
        } else if sps.pocType == 1, !sps.deltaPocAlwaysZero {
            out.se(0)
            if pps.pocPresent { out.se(0) }
        }
        if pps.redundantPresent { out.ue(0) }
        out.put(0, 2)
        out.se(0)
        if pps.deblockingPresent { out.ue(1) }

        var cabac = Cabac(qp: 26 + pps.initQP)
        if pps.cabac { out.align(1) }
        let count = sps.mbWidth * sps.mbHeight
        for mb in 0..<count {
            let column = mb % sps.mbWidth, row = mb / sps.mbWidth
            if pps.cabac {
                cabac.encode(1, context: (column > 0 ? 1 : 0) + (row > 0 ? 1 : 0), to: &out)
                cabac.terminate(true, to: &out)
            } else {
                out.ue(25)
            }
            out.align(0)
            for y in 0..<16 {
                let from = (row * 16 + y) * width + column * 16
                out.append(luma[from..<from + 16])
            }
            for plane in 0..<2 {
                for y in 0..<8 {
                    let from = (row * 8 + y) * width + column * 16 + plane
                    for x in 0..<8 { out.append(byte: chroma[from + x * 2]) }
                }
            }
            if pps.cabac {
                cabac.restart()
                cabac.terminate(mb == count - 1, to: &out)
            }
        }
        // With CABAC the last bit written above is the stop bit.
        if !pps.cabac { out.put(1, 1) }
        out.align(0)
        return Self.escaped(out.bytes)
    }

    // MARK: Bits

    fileprivate static func put(_ value: Int, _ count: Int, at bit: Int, in bytes: inout [UInt8]) {
        for i in 0..<count {
            let at = bit + i, mask = UInt8(0x80 >> (at & 7))
            if value >> (count - 1 - i) & 1 == 1 { bytes[at >> 3] |= mask } else { bytes[at >> 3] &= ~mask }
        }
    }

    static func unescaped(_ nal: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(nal.count)
        var zeros = 0
        for byte in nal {
            if zeros >= 2, byte == 3 { zeros = 0; continue }
            zeros = byte == 0 ? zeros + 1 : 0
            out.append(byte)
        }
        return out
    }

    static func escaped(_ rbsp: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(rbsp.count + rbsp.count / 128 + 4)
        var zeros = 0
        for byte in rbsp {
            if zeros >= 2, byte <= 3 { out.append(3); zeros = 0 }
            zeros = byte == 0 ? zeros + 1 : 0
            out.append(byte)
        }
        return out
    }

    private struct BitReader {
        let bytes: [UInt8]
        var at = 0
        var failed = false
        init(_ bytes: [UInt8], from: Int) { self.bytes = bytes; at = from }
        mutating func u(_ count: Int) -> Int {
            var value = 0
            for _ in 0..<count {
                guard at >> 3 < bytes.count else { failed = true; return 0 }
                value = value << 1 | Int(bytes[at >> 3] >> (7 - at & 7) & 1)
                at += 1
            }
            return value
        }
        mutating func flag() -> Bool { u(1) == 1 }
        mutating func ue() -> Int {
            var zeros = 0
            while u(1) == 0 {
                zeros += 1
                if failed || zeros > 31 { failed = true; return 0 }
            }
            return (1 << zeros) - 1 + u(zeros)
        }
        mutating func se() -> Int {
            let k = ue()
            return k & 1 == 1 ? (k + 1) / 2 : -(k / 2)
        }
    }

    private struct BitWriter {
        private(set) var bytes: [UInt8] = []
        private var part = 0
        private var used = 0
        init(capacity: Int) { bytes.reserveCapacity(capacity) }
        mutating func bit(_ value: Int) {
            part = part << 1 | value
            used += 1
            if used == 8 { bytes.append(UInt8(part)); part = 0; used = 0 }
        }
        mutating func put(_ value: Int, _ count: Int) {
            for i in (0..<count).reversed() { bit(value >> i & 1) }
        }
        mutating func ue(_ value: Int) {
            let code = value + 1, length = Int.bitWidth - code.leadingZeroBitCount
            put(0, length - 1)
            put(code, length)
        }
        mutating func se(_ value: Int) { ue(value > 0 ? 2 * value - 1 : -2 * value) }
        mutating func align(_ value: Int) { while used != 0 { bit(value) } }
        mutating func append(_ slice: ArraySlice<UInt8>) { bytes.append(contentsOf: slice) }
        mutating func append(byte: UInt8) { bytes.append(byte) }
    }

    // MARK: Parameter sets and slice headers

    fileprivate struct SPS: Equatable, Sendable {
        var frameNumBits = 0
        var pocType = 0
        var pocBits = 0
        var deltaPocAlwaysZero = false
        var mbWidth = 0
        var mbHeight = 0
        var fullRange = false

        init?(_ nal: [UInt8]) {
            guard let first = nal.first, Avc.nalType(first) == Avc.sps, nal.count > 4 else { return nil }
            var r = BitReader(AvcPictureSeed.unescaped(nal), from: 8)
            let profile = r.u(8)
            _ = r.u(16)
            _ = r.ue()
            if [100, 110, 122, 244, 44, 83, 86, 118, 128].contains(profile) {
                guard r.ue() == 1, r.ue() == 0, r.ue() == 0, !r.flag() else { return nil }  // 4:2:0, 8 bit
                if r.flag() {
                    for list in 0..<8 where r.flag() {
                        var last = 8, next = 8
                        for _ in 0..<(list < 6 ? 16 : 64) {
                            if next != 0 { next = (last + r.se() + 256) % 256 }
                            if next != 0 { last = next }
                        }
                    }
                }
            }
            frameNumBits = r.ue() + 4
            pocType = r.ue()
            switch pocType {
            case 0: pocBits = r.ue() + 4
            case 1:
                deltaPocAlwaysZero = r.flag()
                _ = r.se()
                _ = r.se()
                let cycle = r.ue()
                guard cycle < 256 else { return nil }
                for _ in 0..<cycle { _ = r.se() }
            case 2: break
            default: return nil
            }
            _ = r.ue()
            _ = r.flag()
            mbWidth = r.ue() + 1
            mbHeight = r.ue() + 1
            guard r.flag() else { return nil }  // whole frames only
            _ = r.flag()
            if r.flag() { for _ in 0..<4 { _ = r.ue() } }
            if r.flag() {
                if r.flag(), r.u(8) == 255 { _ = r.u(32) }
                if r.flag() { _ = r.flag() }
                if r.flag() {
                    _ = r.u(3)
                    fullRange = r.flag()
                }
            }
            guard !r.failed, frameNumBits <= 16, pocBits <= 16, (1...256).contains(mbWidth), (1...256).contains(mbHeight)
            else { return nil }
        }
    }

    private struct PPS: Equatable, Sendable {
        var id = 0
        var cabac = false
        var pocPresent = false
        var initQP = 0
        var deblockingPresent = false
        var redundantPresent = false

        init?(_ nal: [UInt8]) {
            guard let first = nal.first, Avc.nalType(first) == Avc.pps else { return nil }
            var r = BitReader(AvcPictureSeed.unescaped(nal), from: 8)
            id = r.ue()
            _ = r.ue()
            cabac = r.flag()
            pocPresent = r.flag()
            guard r.ue() == 0 else { return nil }  // one slice group
            _ = r.ue()
            _ = r.ue()
            _ = r.u(3)
            initQP = r.se()
            _ = r.se()
            _ = r.se()
            deblockingPresent = r.flag()
            _ = r.flag()
            redundantPresent = r.flag()
            guard !r.failed else { return nil }
        }
    }

    fileprivate struct SliceStart {
        let pps: Int
        let frameNum: Int
        let frameNumAt: Int
        let pocLsb: Int?
        let pocAt: Int

        init?(_ nal: [UInt8], sps: SPS) {
            guard let first = nal.first, [Avc.nonIdr, Avc.idr].contains(Avc.nalType(first)) else { return nil }
            // The numbers stand in the first bytes.
            var r = BitReader(AvcPictureSeed.unescaped(Array(nal.prefix(64))), from: 8)
            _ = r.ue()
            _ = r.ue()
            pps = r.ue()
            frameNumAt = r.at
            frameNum = r.u(sps.frameNumBits)
            if Avc.nalType(first) == Avc.idr { _ = r.ue() }
            pocAt = r.at
            pocLsb = sps.pocType == 0 ? r.u(sps.pocBits) : nil
            guard !r.failed else { return nil }
        }
    }

    // MARK: CABAC, only what a raw macroblock needs (H.264, 9.3.4)

    private struct Cabac {
        private var low = 0
        private var range = 510
        private var outstanding = 0
        private var first = true
        private var states: [(state: Int, mps: Int)]

        init(qp: Int) {
            states = [(20, -15), (2, 54), (3, 74)].map { m, n in
                let pre = min(126, max(1, (m * min(51, max(0, qp))) >> 4 + n))
                return pre <= 63 ? (63 - pre, 0) : (pre - 64, 1)
            }
        }

        mutating func restart() {
            low = 0
            range = 510
            outstanding = 0
            first = true
        }

        mutating func encode(_ bin: Int, context: Int, to out: inout BitWriter) {
            let (state, mps) = states[context]
            let lps = Self.lps[state][range >> 6 & 3]
            range -= lps
            if bin != mps {
                low += range
                range = lps
                states[context] = (Self.nextLPS[state], state == 0 ? 1 - mps : mps)
            } else {
                states[context] = (min(state + 1, 62), mps)
            }
            renormalize(&out)
        }

        mutating func terminate(_ end: Bool, to out: inout BitWriter) {
            range -= 2
            guard end else { return renormalize(&out) }
            low += range
            range = 2
            renormalize(&out)
            put(low >> 9 & 1, &out)
            out.put(low >> 7 & 3 | 1, 2)
        }

        private mutating func renormalize(_ out: inout BitWriter) {
            while range < 256 {
                if low < 256 {
                    put(0, &out)
                } else if low >= 512 {
                    low -= 512
                    put(1, &out)
                } else {
                    low -= 256
                    outstanding += 1
                }
                range <<= 1
                low <<= 1
            }
        }

        private mutating func put(_ bit: Int, _ out: inout BitWriter) {
            if first { first = false } else { out.bit(bit) }
            while outstanding > 0 {
                out.bit(1 - bit)
                outstanding -= 1
            }
        }

        private static let nextLPS = [
            0, 0, 1, 2, 2, 4, 4, 5, 6, 7, 8, 9, 9, 11, 11, 12, 13, 13, 15, 15, 16, 16, 18, 18, 19, 19, 21, 21, 22, 22,
            23, 24, 24, 25, 26, 26, 27, 27, 28, 29, 29, 30, 30, 30, 31, 32, 32, 33, 33, 33, 34, 34, 35, 35, 35, 36, 36,
            36, 37, 37, 37, 38, 38, 63,
        ]
        private static let lps: [[Int]] = [
            [128, 176, 208, 240], [128, 167, 197, 227], [128, 158, 187, 216], [123, 150, 178, 205], [116, 142, 169, 195],
            [111, 135, 160, 185], [105, 128, 152, 175], [100, 122, 144, 166], [95, 116, 137, 158], [90, 110, 130, 150],
            [85, 104, 123, 142], [81, 99, 117, 135], [77, 94, 111, 128], [73, 89, 105, 122], [69, 85, 100, 116],
            [66, 80, 95, 110], [62, 76, 90, 104], [59, 72, 86, 99], [56, 69, 81, 94], [53, 65, 77, 89], [51, 62, 73, 85],
            [48, 59, 69, 80], [46, 56, 66, 76], [43, 53, 63, 72], [41, 50, 59, 69], [39, 48, 56, 65], [37, 45, 54, 62],
            [35, 43, 51, 59], [33, 41, 48, 56], [32, 39, 46, 53], [30, 37, 43, 50], [29, 35, 41, 48], [27, 33, 39, 45],
            [26, 31, 37, 43], [24, 30, 35, 41], [23, 28, 33, 39], [22, 27, 32, 37], [21, 26, 30, 35], [20, 24, 29, 33],
            [19, 23, 27, 31], [18, 22, 26, 30], [17, 21, 25, 28], [16, 20, 23, 27], [15, 19, 22, 25], [14, 18, 21, 24],
            [14, 17, 20, 23], [13, 16, 19, 22], [12, 15, 18, 21], [12, 14, 17, 20], [11, 14, 16, 19], [11, 13, 15, 18],
            [10, 12, 15, 17], [10, 12, 14, 16], [9, 11, 13, 15], [9, 11, 12, 14], [8, 10, 12, 14], [8, 9, 11, 13],
            [7, 9, 11, 12], [7, 9, 10, 12], [7, 8, 10, 11], [6, 8, 9, 11], [6, 7, 9, 10], [6, 7, 8, 9], [2, 2, 2, 2],
        ]

    }
}

/// The numbers a decoder sees in the pictures it is given. They count on without a hole after a
/// picture was lost on the way: the next one is then drawn over the last one received. The
/// picture stays, with a small trace of the loss at most, instead of a wait for a keyframe.
public struct AvcNumbering: Sendable, Equatable {
    private let sps: AvcPictureSeed.SPS
    private var frameBase: Int
    private var pocBase: Int
    private var last: Int
    private var lastIsReference = true

    /// From a keyframe on.
    public init?(sps nal: [UInt8]) {
        guard let sps = AvcPictureSeed.SPS(nal) else { return nil }
        self.init(sps: sps, frame: 0, poc: 0)
    }

    fileprivate init(sps: AvcPictureSeed.SPS, frame: Int, poc: Int) {
        self.sps = sps
        frameBase = frame
        pocBase = poc
        last = frame
    }

    /// The slices of the next picture. Nil when they cannot be read.
    public mutating func next(_ slices: [[UInt8]], afterLoss: Bool) -> [[UInt8]]? {
        guard let first = slices.first, let head = AvcPictureSeed.SliceStart(first, sps: sps) else { return nil }
        let frames = 1 << sps.frameNumBits
        if Avc.nalType(first[0]) == Avc.idr {
            self = AvcNumbering(sps: sps, frame: 0, poc: 0)
            return slices
        }
        if afterLoss {
            let expected = last + (lastIsReference ? 1 : 0)
            frameBase = ((frameBase + head.frameNum - expected) % frames + frames) % frames
        }
        last = head.frameNum
        lastIsReference = first[0] & 0x60 != 0
        guard frameBase != 0 || pocBase != 0 else { return slices }
        var out: [[UInt8]] = []
        for slice in slices {
            guard Avc.nalType(slice[0]) == Avc.nonIdr, let header = AvcPictureSeed.SliceStart(slice, sps: sps)
            else { return nil }
            var bytes = AvcPictureSeed.unescaped(slice)
            AvcPictureSeed.put((header.frameNum - frameBase + frames) % frames, sps.frameNumBits, at: header.frameNumAt, in: &bytes)
            if let lsb = header.pocLsb {
                let span = 1 << sps.pocBits
                AvcPictureSeed.put((lsb - pocBase + span) % span, sps.pocBits, at: header.pocAt, in: &bytes)
            }
            out.append(AvcPictureSeed.escaped(bytes))
        }
        return out
    }
}
