#if os(iOS)
    import AVFoundation
    import SwiftUI

    /// Keeps the app and its camera link awake while the phone is locked or another app is in
    /// front. iOS suspends an app without running sound, and the link dies with it, so a silent
    /// loop plays from the moment a live app leaves the screen until it is back. Other sound on
    /// the phone goes on.
    @MainActor public final class MonitorBackgroundKeeper {
        private var player: AVAudioPlayer?
        /// Looks after the sound while the app is off the screen: a call, or an app that takes the
        /// sound for itself, stops the player, and without it iOS suspends this app.
        private var watch: Task<Void, Never>?
        /// The app's journal.
        public static var journal: (String) -> Void = { _ in }
        public init() {}

        public func update(live: Bool, active: Bool) {
            guard live, !active else { return stop() }
            start()
            guard watch == nil else { return }
            Self.journal("background: sound playing=\(player?.isPlaying == true ? 1 : 0)")
            watch = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard let self, self.player?.isPlaying != true else { continue }
                    self.start()
                    Self.journal("background: sound had stopped, playing=\(self.player?.isPlaying == true ? 1 : 0)")
                }
            }
        }

        private func start() {
            guard player?.isPlaying != true else { return }
            // Set first: the volume shutter gives its sound session back on the way out, and that
            // would end this one.
            MonitorAudioSession.heldOpen = true
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)
                let next = try player ?? AVAudioPlayer(data: Self.silence, fileTypeHint: AVFileType.wav.rawValue)
                next.numberOfLoops = -1
                player = next
                if !next.play() { player = nil }
            } catch {
                player = nil
                Self.journal("background: no sound, \(error.localizedDescription)")
            }
        }

        private func stop() {
            watch?.cancel()
            watch = nil
            MonitorAudioSession.heldOpen = false
            player?.stop()
            player = nil
        }

        /// One second of silence, 8 kHz mono 16 bit.
        static let silence: Data = {
            let rate: UInt32 = 8000, bytes = rate * 2
            var data = Data()
            func put(_ text: String) { data.append(contentsOf: text.utf8) }
            func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
            put("RIFF"); put(36 + bytes); put("WAVEfmt "); put(UInt32(16))
            put(UInt16(1)); put(UInt16(1)); put(rate); put(bytes); put(UInt16(2)); put(UInt16(16))
            put("data"); put(bytes)
            data.append(Data(count: Int(bytes)))
            return data
        }()
    }

    private struct MonitorBackgroundKeeperModifier: ViewModifier {
        let live: Bool
        @Environment(\.scenePhase) private var phase
        @State private var keeper = MonitorBackgroundKeeper()

        func body(content: Content) -> some View {
            content
                .onChange(of: phase) { _, next in keeper.update(live: live, active: next == .active) }
                .onChange(of: live) { _, next in keeper.update(live: next, active: phase == .active) }
        }
    }

    extension View {
        /// The camera link outlives the lock screen while `live`.
        public func keepsCameraLinkInBackground(live: Bool) -> some View {
            modifier(MonitorBackgroundKeeperModifier(live: live))
        }
    }
#endif
