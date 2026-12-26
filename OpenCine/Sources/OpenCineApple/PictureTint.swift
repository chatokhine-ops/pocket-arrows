#if canImport(CoreVideo)
    import CoreVideo

    /// The mean color of a decoded picture, for comparing two pictures of the same scene.
    public struct PictureTint: Equatable, Sendable {
        public let luma: Double
        /// Mean Cb minus mean Cr: larger is bluer, smaller is warmer.
        public let blueness: Double

        /// Another framing or another light cannot be compared.
        public func sameScene(as other: Self) -> Bool { abs(luma - other.luma) < 12 }

        /// Nil without an 8-bit two-plane picture, which is what the live decoder gives.
        public static func measure(_ buffer: CVPixelBuffer?) -> Self? {
            guard let buffer, CVPixelBufferGetPlaneCount(buffer) == 2,
                [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
                    .contains(CVPixelBufferGetPixelFormatType(buffer)),
                CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
            else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self),
                let c = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)?.assumingMemoryBound(to: UInt8.self)
            else { return nil }
            let rows = CVPixelBufferGetHeightOfPlane(buffer, 1), columns = CVPixelBufferGetWidthOfPlane(buffer, 1)
            let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), cStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            var luma = 0, blue = 0, red = 0, count = 0
            for row in stride(from: 0, to: rows, by: 8) {
                for column in stride(from: 0, to: columns, by: 8) {
                    let light = Int(y[row * 2 * yStride + column * 2])
                    // Black and clipped parts carry no color of the light.
                    guard (24...230).contains(light) else { continue }
                    luma += light
                    blue += Int(c[row * cStride + column * 2])
                    red += Int(c[row * cStride + column * 2 + 1])
                    count += 1
                }
            }
            guard count > 200 else { return nil }
            return .init(luma: Double(luma) / Double(count), blueness: Double(blue - red) / Double(count))
        }
    }
#endif
