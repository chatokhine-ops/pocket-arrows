#if canImport(UIKit) && canImport(VideoToolbox)
    import Foundation
    @testable import OpenCineApple
    import OpenCineMedia
    import Testing
    import VideoToolbox

    /// SIMULATED native damage through the shared live runtime that Pocket and Insta subclass.
    /// Real VideoToolbox callbacks; polls wait for native completion, not a policy clock.
    /// Evidence (parity F08 evidence 10, 11, 15, 17): after one damaged reference picture, macOS
    /// VideoToolbox fails every later dependent picture with no output until an IRAP; the iOS
    /// simulator decoder used here conceals instead. Only an IRAP repairs either.
    @MainActor @Suite(.serialized) struct MonitorLiveVideoRuntimeDamageTests {
        /// QUARANTINE (docs/testing/CI.md, #317): in full iOS simulator runs the first decode
        /// error is sometimes attributed to a later access unit (irapAge 3 or more); alone it
        /// passes.
        @Test(
            .disabled("Quarantined: irapAge flakes in full simulator runs (#317)"),
            .bug("https://github.com/erik-sutton95/OpenCine/issues/317"))
        func nativeBadDataOnAReferencePictureIsKnownReferenceLossAtOnce() async throws {
            let gop = try SyntheticHevcGOP.encode()
            let runtime = try await establishedRuntime(gop)
            let source = runtime.sourceToken
            let damaged = annexB(try gop.damagedPicture(at: 4))
            #expect(runtime.decode(accessUnit: damaged, source: source))
            try await waitUntil { runtime.decoderErrors > 0 }
            #expect(runtime.lastDecodeStatus == kVTVideoDecoderBadDataErr)
            // The incident keeps the failing unit's bitstream facts, never its bytes.
            let first = try #require(runtime.firstDecodeError)
            #expect(first.status == kVTVideoDecoderBadDataErr)
            #expect(first.nalTypes == [Hevc.nalType(gop.pictures[4][0][0])])
            #expect(first.accessUnitBytes == damaged.count)
            #expect(first.irapAge.map { $0 >= 0 && $0 < 3 } == true)
            #expect(first.parameterSetChangeAge == nil)
            #expect(first.inputHz >= 1)
            #expect(runtime.incidentDecoder().firstError == first)
            // The repair owner reads this on its next tick instead of after 2 s of output silence.
            #expect(runtime.referenceRecoveryNeeded)
            #expect(runtime.awaitingIDR)
            // Dependents of the lost reference are held, not submitted.
            let submitted = runtime.nativeDecodeTotals.submitted
            for index in 5..<8 {
                #expect(!runtime.decode(accessUnit: annexB(gop.pictures[index]), source: source))
            }
            #expect(runtime.nativeDecodeTotals.submitted == submitted)
            // The shared repair spends its rebuild, and the next IRAP restores native output.
            #expect(runtime.rebuildPresentationIfNeeded(referenceLossOnly: true))
            let output = runtime.nativeDecodeTotals.output
            try feed(gop, through: 3, to: runtime)
            try await waitUntil { runtime.nativeDecodeTotals.output >= output + 4 }
            #expect(!runtime.referenceRecoveryNeeded)
            #expect(!runtime.awaitingIDR)
        }

        /// SIMULATED native return with deliberately no output callback, through the actual runtime.
        @Test func synchronousBadDataWithoutAnOutputCallbackImmediatelyHoldsDependentPictures() async throws {
            let gop = try SyntheticHevcGOP.encode()
            let runtime = try await establishedRuntime(gop)
            defer { runtime.close() }
            let source = runtime.sourceToken
            let before = runtime.nativeDecodeTotals
            var nativeCalls = 0
            var native: VideoToolboxDecoder?
            runtime.nativeSubmission = { decoder, _, _, _, _ in
                native = decoder
                nativeCalls += 1
                return kVTVideoDecoderBadDataErr
            }
            #expect(!runtime.decode(accessUnit: annexB(gop.pictures[4]), source: source))
            #expect(nativeCalls == 1)
            #expect(runtime.lastDecodeStatus == kVTVideoDecoderBadDataErr)
            #expect(runtime.lastDecodeOrigin == "submit")
            #expect(runtime.firstDecodeError?.status == kVTVideoDecoderBadDataErr)
            #expect(runtime.nativeDecodeTotals.submitted == before.submitted + 1)
            #expect(runtime.nativeDecodeTotals.accepted == before.accepted)
            #expect(runtime.nativeDecodeTotals.output == before.output, "There was no output callback")
            #expect(runtime.referenceRecoveryNeeded && runtime.awaitingIDR)
            #expect(native?.sessionFailed == false, "BadData preserves the configured rebuild policy")
            #expect(!runtime.decode(accessUnit: annexB(gop.pictures[5]), source: source))
            #expect(nativeCalls == 1, "Dependent pictures never reach the retired reference chain")
        }

        /// SIMULATED submit return after a reentrant, genuinely accepted successor IRAP.
        @Test func synchronousBadDataCannotRetireReferencesFromANewerAcceptedIrap() async throws {
            let gop = try SyntheticHevcGOP.encode()
            let runtime = try await establishedRuntime(gop)
            defer { runtime.close() }
            let source = runtime.sourceToken, rebuilds = runtime.vtRebuildCount
            runtime.nativeSubmission = { _, _, _, _, _ in
                runtime.nativeSubmission = nil
                #expect(runtime.decode(accessUnit: annexB(gop.pictures[0]), source: source))
                return kVTVideoDecoderBadDataErr
            }
            #expect(!runtime.decode(accessUnit: annexB(gop.pictures[4]), source: source))
            #expect(!runtime.referenceRecoveryNeeded && !runtime.awaitingIDR)
            #expect(runtime.canReleaseIDRHold)
            #expect(runtime.vtRebuildCount == rebuilds, "Sequence admission never invents a rebuild")
        }

        @Test func cleanReferenceUsesTheCurrentDecodedSource() async throws {
            let runtime = MonitorLiveVideoRuntime()
            let original = try #require(runtime.sourceToken)
            defer { runtime.close() }
            runtime.preparePixelBufferSource(transfer: .rec709)

            var pixels: CVPixelBuffer?
            try #require(CVPixelBufferCreate(
                kCFAllocatorDefault, 80, 48, kCVPixelFormatType_32BGRA,
                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixels) == kCVReturnSuccess)
            let buffer = try #require(pixels)
            runtime.submitDecodedFrame(buffer, source: original)
            try await waitUntil { runtime.sourcePresentations > 0 }
            // An app without a reference keeps no clean picture for one (opt-in).
            #expect(await runtime.referenceFrame() == nil)

            runtime.referenceCaptureEnabled = true
            let presented = runtime.sourcePresentations
            runtime.submitDecodedFrame(buffer, source: original)
            try await waitUntil { runtime.sourcePresentations > presented }
            let frame = try #require(await runtime.referenceFrame())
            #expect(frame.width == 80 && frame.height == 48)

            runtime.reset()
            runtime.submitDecodedFrame(buffer, source: original)
            #expect(await runtime.referenceFrame() == nil)
        }

        /// SIMULATED source replacement while native submission returns its old error.
        @Test func synchronousBadDataCannotPublishIntoAReplacementSource() async throws {
            let gop = try SyntheticHevcGOP.encode()
            let runtime = try await establishedRuntime(gop)
            defer { runtime.close() }
            let source = runtime.sourceToken
            runtime.nativeSubmission = { _, _, _, _, _ in
                runtime.reset()
                return kVTVideoDecoderBadDataErr
            }
            #expect(!runtime.decode(accessUnit: annexB(gop.pictures[4]), source: source))
            #expect(runtime.sourceToken != source)
            #expect(runtime.decoderErrors == 0 && runtime.firstDecodeError == nil)
            #expect(!runtime.referenceRecoveryNeeded && !runtime.awaitingIDR)
            #expect(runtime.nativeDecodeTotals.submitted == 0)
        }

        /// SIMULATED kVTInvalidSessionErr on the first IRAP after a long gallery visit (physical-C
        /// C5b, 2026-10-19). Nothing else rebuilds the session while a media return owns repair,
        /// so the next random-access unit must start a fresh one instead of being rejected.
        @Test func invalidSessionIsRebuiltByTheNextRandomAccessUnit() async throws {
            let gop = try SyntheticHevcGOP.encode()
            let runtime = try await establishedRuntime(gop)
            defer { runtime.close() }
            let source = runtime.sourceToken
            var native: VideoToolboxDecoder?
            runtime.nativeSubmission = { decoder, _, _, _, _ in
                native = decoder
                runtime.nativeSubmission = nil
                return kVTInvalidSessionErr
            }
            #expect(!runtime.decode(
                accessUnit: annexB([gop.vps, gop.sps, gop.pps] + gop.pictures[0]), source: source))
            #expect(native?.sessionFailed == true)
            #expect(!runtime.decode(accessUnit: annexB(gop.pictures[1]), source: source))
            let rebuilds = runtime.vtRebuildCount, output = runtime.nativeDecodeTotals.output
            try feed(gop, through: 3, to: runtime)
            #expect(runtime.vtRebuildCount == rebuilds + 1)
            try await waitUntil { runtime.nativeDecodeTotals.output >= output + 4 }
            #expect(runtime.canReleaseIDRHold)
        }

        /// The app leaves the screen: iOS ends the native session and the camera sends no new
        /// keyframe. The pictures kept since the last one bring the live view back.
        @Test func keptPicturesRestoreTheLiveViewAfterTheBackground() async throws {
            let gop = try SyntheticHevcGOP.encode()
            let runtime = try await establishedRuntime(gop)
            defer { runtime.close() }
            let source = runtime.sourceToken
            #expect(runtime.keepsPicture)
            #expect(runtime.pauseForBackground())
            // Off the screen: kept, not decoded.
            let submitted = runtime.nativeDecodeTotals.submitted
            for index in 4...9 { #expect(!runtime.decode(accessUnit: annexB(gop.pictures[index]), source: source)) }
            #expect(runtime.nativeDecodeTotals.submitted == submitted && runtime.keepsPicture)
            let presented = runtime.sourcePresentations
            #expect(runtime.resumeFromBackground())
            // A picture that arrives during the replay waits for its turn.
            #expect(!runtime.decode(accessUnit: annexB(gop.pictures[10]), source: source))
            try await waitUntil { !runtime.isReplaying && runtime.sourcePresentations > presented }
            #expect(runtime.decoderErrors == 0 && !runtime.referenceRecoveryNeeded && !runtime.awaitingIDR)
            let output = runtime.nativeDecodeTotals.output
            #expect(runtime.decode(accessUnit: annexB(gop.pictures[11]), source: source))
            try await waitUntil { runtime.nativeDecodeTotals.output > output }
            #expect(runtime.decoderErrors == 0)
        }

        /// A gap in the kept pictures cannot be replayed: only a new keyframe helps then.
        @Test func aGapLeavesNothingToReplayUntilTheNextKeyframe() async throws {
            let gop = try SyntheticHevcGOP.encode()
            let runtime = try await establishedRuntime(gop)
            defer { runtime.close() }
            #expect(runtime.pauseForBackground())
            runtime.noteCompressedDiscontinuity()
            #expect(!runtime.keepsPicture)
            #expect(!runtime.resumeFromBackground())
            #expect(runtime.awaitingIDR && runtime.referenceRecoveryNeeded)
            let output = runtime.nativeDecodeTotals.output
            try feed(gop, through: 3, to: runtime)
            try await waitUntil { runtime.nativeDecodeTotals.output >= output + 4 }
        }

        /// The keyframe of a session renewed off the screen starts a new record.
        @Test func aKeyframeOffTheScreenIsKeptAndReplayed() async throws {
            let gop = try SyntheticHevcGOP.encode()
            let runtime = try await establishedRuntime(gop)
            defer { runtime.close() }
            let source = runtime.sourceToken
            #expect(runtime.pauseForBackground())
            runtime.flushForRecovery()
            #expect(!runtime.keepsPicture)
            #expect(!runtime.decode(accessUnit: annexB(gop.pictures[5]), source: source))
            #expect(!runtime.keepsPicture)
            #expect(!runtime.decode(accessUnit: annexB([gop.vps, gop.sps, gop.pps] + gop.pictures[0]), source: source))
            #expect(runtime.keepsPicture)
            for index in 1...3 { #expect(!runtime.decode(accessUnit: annexB(gop.pictures[index]), source: source)) }
            let presented = runtime.sourcePresentations
            #expect(runtime.resumeFromBackground())
            try await waitUntil { !runtime.isReplaying && runtime.sourcePresentations > presented }
            #expect(runtime.decoderErrors == 0)
        }

        /// The keyframe is long gone, as an hour into a concert: the last decoded picture opens the
        /// new decoder, and what follows is the same picture as without the interruption.
        @Test func theLastPictureGoesOnWithoutAKeyframe() async throws {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/camera-like-avc.h264")
            let nals = Hevc.nalUnits([UInt8](try Data(contentsOf: url)))
            var units: [[[UInt8]]] = [[]]
            for nal in nals {
                if Avc.isVCL(Avc.nalType(nal[0])), units.last?.contains(where: { Avc.isVCL(Avc.nalType($0[0])) }) == true {
                    units.append([])
                }
                units[units.count - 1].append(nal)
            }
            try #require(units.count == 60)
            func start() -> MonitorLiveVideoRuntime {
                let runtime = MonitorLiveVideoRuntime()
                runtime.demand = MonitorVideoDemand(decodedSource: true)
                runtime.unlockHardwareDecoder()
                return runtime
            }
            func feed(_ range: Range<Int>, to runtime: MonitorLiveVideoRuntime, shown: Bool = true) async throws {
                for index in range {
                    let output = runtime.nativeDecodeTotals.output
                    #expect(runtime.decode(accessUnit: annexB(units[index]), source: runtime.sourceToken) == shown)
                    if shown { try await waitUntil { runtime.nativeDecodeTotals.output > output } }
                }
            }
            let control = start(), runtime = start()
            defer { control.close(); runtime.close() }
            try await feed(0..<60, to: control)
            try await feed(0..<20, to: runtime)
            for round in 0..<2 {
                runtime.dropKeptUnits()
                #expect(runtime.keepsPicture)
                #expect(runtime.pauseForBackground())
                try await feed(20 + round * 15..<30 + round * 15, to: runtime, shown: false)
                #expect(runtime.resumeFromBackground())
                try await waitUntil { !runtime.isReplaying }
                try await feed(30 + round * 15..<35 + round * 15, to: runtime)
                #expect(runtime.decoderErrors == 0 && !runtime.referenceRecoveryNeeded && !runtime.awaitingIDR)
            }
            try await feed(50..<60, to: runtime)
            #expect(runtime.decoderErrors == 0)
            try await waitUntil { runtime.lastDecodedBuffer != nil && control.lastDecodedBuffer != nil }
            try await Task.sleep(for: .milliseconds(300))
            let wanted = try luma(#require(control.lastDecodedBuffer)), got = try luma(#require(runtime.lastDecodedBuffer))
            let worst = zip(wanted, got).map { abs(Int($0) - Int($1)) }.max() ?? 255
            #expect(wanted.count == got.count && worst <= 1, "largest difference \(worst)")
        }

        /// Pictures lost on the way, on the screen and off it: the live view goes on at once.
        @Test func aLostPictureDoesNotStopTheLiveView() async throws {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/camera-like-avc.h264")
            var units: [[[UInt8]]] = [[]]
            for nal in Hevc.nalUnits([UInt8](try Data(contentsOf: url))) {
                if Avc.isVCL(Avc.nalType(nal[0])), units.last?.contains(where: { Avc.isVCL(Avc.nalType($0[0])) }) == true {
                    units.append([])
                }
                units[units.count - 1].append(nal)
            }
            let runtime = MonitorLiveVideoRuntime()
            runtime.demand = MonitorVideoDemand(decodedSource: true)
            runtime.unlockHardwareDecoder()
            defer { runtime.close() }
            func feed(_ range: Range<Int>, shown: Bool = true) async throws {
                for index in range {
                    let output = runtime.nativeDecodeTotals.output
                    #expect(runtime.decode(accessUnit: annexB(units[index]), source: runtime.sourceToken) == shown)
                    if shown { try await waitUntil { runtime.nativeDecodeTotals.output > output } }
                }
            }
            try await feed(0..<15)
            runtime.noteCompressedDiscontinuity()
            try await feed(17..<25)
            #expect(runtime.decoderErrors == 0 && !runtime.awaitingIDR && !runtime.referenceRecoveryNeeded)
            runtime.dropKeptUnits()
            #expect(runtime.pauseForBackground())
            try await feed(25..<30, shown: false)
            runtime.noteCompressedDiscontinuity()
            try await feed(33..<40, shown: false)
            #expect(runtime.keepsPicture)
            #expect(runtime.resumeFromBackground())
            try await waitUntil { !runtime.isReplaying }
            try await feed(40..<60)
            #expect(runtime.decoderErrors == 0 && !runtime.awaitingIDR && !runtime.referenceRecoveryNeeded)
        }

        private func luma(_ buffer: CVPixelBuffer) throws -> [UInt8] {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0)).assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), width = CVPixelBufferGetWidthOfPlane(buffer, 0)
            return (0..<CVPixelBufferGetHeightOfPlane(buffer, 0)).flatMap { y in
                Array(UnsafeBufferPointer(start: base + y * stride, count: width))
            }
        }

        /// Pictures 0 to 3 decoded natively through the VT path the apps use for assists.
        private func establishedRuntime(_ gop: SyntheticHevcGOP) async throws
            -> MonitorLiveVideoRuntime
        {
            let runtime = MonitorLiveVideoRuntime()
            runtime.demand = MonitorVideoDemand(decodedSource: true)
            runtime.unlockHardwareDecoder()
            try feed(gop, through: 3, to: runtime)
            try await waitUntil { runtime.nativeDecodeTotals.output >= 4 }
            try #require(runtime.decoderErrors == 0 && runtime.canReleaseIDRHold)
            try #require(!runtime.referenceRecoveryNeeded && !runtime.awaitingIDR)
            return runtime
        }

        private func feed(
            _ gop: SyntheticHevcGOP, through last: Int, to runtime: MonitorLiveVideoRuntime
        ) throws {
            let source = runtime.sourceToken
            try #require(
                runtime.decode(
                    accessUnit: annexB([gop.vps, gop.sps, gop.pps] + gop.pictures[0]),
                    source: source))
            for index in 1...last {
                try #require(
                    runtime.decode(accessUnit: annexB(gop.pictures[index]), source: source))
            }
        }

        private func annexB(_ nals: [[UInt8]]) -> [UInt8] {
            nals.flatMap { [0, 0, 0, 1] + $0 }
        }

        private func waitUntil(_ condition: () -> Bool) async throws {
            let end = ContinuousClock.now.advanced(by: .seconds(3))
            while !condition(), ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(condition(), "Native decode did not complete in time")
        }
    }
#endif
