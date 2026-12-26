#if os(iOS)
    import MonitorPresentation
    import MonitorUI
    import Observation
    import OpenCineCameraVocabulary
    import OpenCineMotion
    import SwiftUI

    /// One hand on the gimbal at a time: starting an arrow ends a move to a saved position, and the
    /// other way round.
    @MainActor enum GimbalMoveOwner {
        private static var release: (() -> Void)?

        static func take(_ stop: @escaping () -> Void) {
            let previous = release
            release = nil
            previous?()
            release = stop
        }

        static func stopAll() {
            let previous = release
            release = nil
            previous?()
        }
    }

    /// The framing before the link was lost; outlives the live screen.
    @MainActor @Observable final class GimbalLastFraming {
        static let shared = GimbalLastFraming()
        private(set) var offer: GimbalPreset?
        @ObservationIgnored private var watch = GimbalReturnWatch()

        /// True when a new offer appeared.
        func note(_ live: GimbalWaypoint?, zoom: Double) -> Bool {
            watch.note(live, zoom: zoom, at: ProcessInfo.processInfo.systemUptime)
            guard offer != watch.offer else { return false }
            offer = watch.offer
            return offer != nil
        }

        func dismiss() {
            watch.dismiss()
            offer = nil
        }
    }

    /// Saved framings (gimbal and zoom) and the smooth move between them.
    @MainActor @Observable final class GimbalPresetController<Host: LiveChromeHost & GimbalArrowHost> {
        private(set) var presets: [GimbalPreset]
        /// The position the camera is moving to.
        private(set) var movingTo: UUID?
        /// The position the camera reached last.
        private(set) var current: UUID?
        @ObservationIgnored private weak var host: Host?
        @ObservationIgnored private var move: GimbalPresetMove?
        @ObservationIgnored private var pump: Task<Void, Never>?
        @ObservationIgnored private var zoomAnchor: Double?
        @ObservationIgnored private var beat = 0

        static var limit: Int { 9 }
        private var listKey: String { "GimbalPresets.list.v1" }
        private var motorsKey: String { "GimbalArrows.motors.v1" }
        private var sensesKey: String { "GimbalPresets.senses.v1" }
        private var now: Double { ProcessInfo.processInfo.systemUptime }
        /// DJI's controllable range of the Pocket 3.
        private var bounds: MotionBounds { MotionBounds(pan: -57...234, tilt: -118...69) }

        init() {
            let data = UserDefaults.standard.data(forKey: "GimbalPresets.list.v1")
            presets = data.flatMap { try? JSONDecoder().decode([GimbalPreset].self, from: $0) } ?? []
        }

        private func store() {
            if let data = try? JSONEncoder().encode(presets) { UserDefaults.standard.set(data, forKey: listKey) }
        }

        /// Saves where the camera points now. Nil when it does not report its position.
        func save(from host: Host) -> GimbalPreset? {
            guard presets.count < Self.limit, let live = host.overlayGimbalWaypoint else { return nil }
            let preset = GimbalPreset(name: "", yaw: live.yawDeg, pitch: live.pitchDeg, zoom: max(1, host.zoomGlideStart))
            presets.append(preset)
            current = preset.id
            store()
            return preset
        }

        func replace(_ id: UUID, from host: Host) -> Bool {
            guard let index = presets.firstIndex(where: { $0.id == id }), let live = host.overlayGimbalWaypoint
            else { return false }
            presets[index].yaw = live.yawDeg
            presets[index].pitch = live.pitchDeg
            presets[index].zoom = max(1, host.zoomGlideStart)
            current = id
            store()
            return true
        }

        func rename(_ id: UUID, to name: String) {
            guard let index = presets.firstIndex(where: { $0.id == id }) else { return }
            presets[index].name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20))
            store()
        }

        func delete(_ id: UUID) {
            if movingTo == id { stop() }
            presets.removeAll { $0.id == id }
            store()
        }

        /// Moves to a saved position in the given time. False when the camera cannot.
        func go(to id: UUID, seconds: Double, host: Host) -> Bool {
            guard let preset = presets.first(where: { $0.id == id }) else { return false }
            return go(to: preset, seconds: seconds, host: host)
        }

        func go(to preset: GimbalPreset, seconds: Double, host: Host) -> Bool {
            guard let live = host.overlayGimbalWaypoint else { return false }
            GimbalMoveOwner.take { [weak self] in self?.stop() }
            let zoom = max(1, host.zoomGlideStart)
            let store = UserDefaults.standard
            let motors = store.data(forKey: motorsKey)
                .flatMap { try? JSONDecoder().decode([GimbalArrowDrive.Motor].self, from: $0) } ?? []
            guard let next = GimbalPresetMove(
                from: live, zoom: zoom, to: preset, seconds: seconds, bounds: bounds, maxZoom: host.zoomStops.last ?? 1,
                motors: motors, senses: store.array(forKey: sensesKey) as? [Double] ?? [], at: now)
            else { return false }
            self.host = host
            move = next
            movingTo = preset.id
            current = nil
            beat = 0
            if abs(preset.zoom - zoom) > 0.02 {
                host.zoomPinchWillBegin()
                zoomAnchor = zoom
            }
            pump = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self, self.move != nil else { return }
                    self.tick()
                    do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                }
            }
            return true
        }

        /// Runs one axis nearly to its end of travel: gently off, gently to rest 5 degrees short,
        /// so the gimbal never meets the stop. Any arrow takes over at once.
        func goToEdge(_ arrow: GimbalArrowDrive.Arrow, host: Host) -> Bool {
            guard let live = host.overlayGimbalWaypoint else { return false }
            let senses = UserDefaults.standard.array(forKey: sensesKey) as? [Double] ?? []
            let mirrored = GimbalStick.liveInvertPan(
                poseInvert: host.gimbalPoseInvertPan, assistMirror: host.assistMirrorsHorizontally)
            let pan = (senses.count == 2 && senses[0] < 0) != mirrored
            let tilt = senses.count == 2 && senses[1] < 0
            var yaw = live.yawDeg, pitch = live.pitchDeg
            switch arrow {
            case .right: yaw = pan ? bounds.pan.lowerBound + 5 : bounds.pan.upperBound - 5
            case .left: yaw = pan ? bounds.pan.upperBound - 5 : bounds.pan.lowerBound + 5
            case .up: pitch = tilt ? bounds.tilt.lowerBound + 5 : bounds.tilt.upperBound - 5
            case .down: pitch = tilt ? bounds.tilt.upperBound - 5 : bounds.tilt.lowerBound + 5
            }
            return go(to: GimbalPreset(name: "", yaw: yaw, pitch: pitch, zoom: host.zoomGlideStart), seconds: 0, host: host)
        }

        /// Ends the move where the camera is now.
        func stop() { finish(arrived: false) }

        private func finish(arrived: Bool) {
            guard let done = move else { return }
            pump?.cancel()
            pump = nil
            move = nil
            if arrived {
                current = movingTo
                if let data = try? JSONEncoder().encode(done.motors) { UserDefaults.standard.set(data, forKey: motorsKey) }
                UserDefaults.standard.set(done.senses, forKey: sensesKey)
            }
            movingTo = nil
            host?.gimbalScreenHeld = false
            host?.endGimbalStick()
            if zoomAnchor != nil { host?.endZoomPinch() }
            zoomAnchor = nil
            host = nil
        }

        private func tick() {
            // No fresh position means no motion.
            guard let host, let live = host.overlayGimbalWaypoint, var running = move else { return stop() }
            let out = running.tick(at: now, live: live)
            move = running
            switch running.phase {
            case .arrived: return finish(arrived: true)
            case .failed:
                host.showControlNote("The gimbal cannot reach this position. Move stopped.")
                return stop()
            case .running: break
            }
            if !host.gimbalScreenHeld { host.gimbalScreenHeld = true }
            let mirrored = GimbalStick.liveInvertPan(
                poseInvert: host.gimbalPoseInvertPan, assistMirror: host.assistMirrorsHorizontally)
            host.updateGimbalStick(
                x: mirrored ? -out.yaw : out.yaw, y: out.pitch, mapping: GimbalStick.Mapping(deadzone: 0, curve: .linear))
            beat += 1
            if zoomAnchor != nil, beat % 2 == 0 { host.glideZoom(to: out.zoom) }
        }
    }

    /// The saved positions in one thin strip: tap a number to move there, plus to save the present
    /// framing, touch and hold for its name, update and delete. The first key folds the strip away
    /// and is the handle to drag it.
    struct LiveGimbalPresets<Host: LiveChromeHost & GimbalArrowHost, Palette: LiveChromePalette>: View {
        static var height: CGFloat { 52 }
        let host: Host
        let enabled: Bool
        let handle: AnyGesture<Void>
        @State private var control = GimbalPresetController<Host>()
        @AppStorage("GimbalPresets.seconds") private var seconds = 4
        @AppStorage("GimbalPresets.open") private var open = true
        @State private var last = GimbalLastFraming.shared
        @AppStorage("GimbalResumeFrame") private var resumes = true
        @State private var resume: Task<Void, Never>?
        @State private var countdown = 0
        @State private var naming: GimbalPreset?
        @State private var name = ""
        @Environment(\.scenePhase) private var scenePhase

        var body: some View {
            HStack(spacing: 6) {
                Image(systemName: open ? "person.2.fill" : "person.2")
                    .font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.text)
                    .frame(width: 36, height: 40).contentShape(Rectangle())
                    .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { open.toggle() } }
                    .gesture(handle)
                    .accessibilityLabel(Text(verbatim: "Positions"))
                if countdown > 0 {
                    resuming
                } else if open {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(control.presets.enumerated()), id: \.element.id) { index, preset in
                                chip(index + 1, preset)
                            }
                            if control.presets.count < GimbalPresetController<Host>.limit { add }
                        }
                    }
                    time
                }
            }
            .padding(.horizontal, 4)
            .frame(height: Self.height)
            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(enabled)
            .onChange(of: enabled) { _, on in
                if !on {
                    if countdown > 0 { cancelResume() }
                    control.stop()
                }
            }
            .onChange(of: scenePhase) { _, phase in if phase != .active { control.stop() } }
            .onDisappear { control.stop() }
            .task {
                while !Task.isCancelled {
                    let live = host.sessionRecovery == .idle ? host.overlayGimbalWaypoint : nil
                    if last.note(live, zoom: host.zoomGlideStart) {
                        if resumes, enabled, let offer = last.offer { startResume(offer) } else { last.dismiss() }
                    }
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                }
            }
            .alert(
                "Position name",
                isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming
            ) { preset in
                TextField("Singer, guitar…", text: $name)
                Button("Save") { control.rename(preset.id, to: name) }
                Button("Skip", role: .cancel) {}
            }
        }

        private func chip(_ number: Int, _ preset: GimbalPreset) -> some View {
            let moving = control.movingTo == preset.id
            let here = control.current == preset.id
            return Button {
                if moving { return control.stop() }
                if !control.go(to: preset.id, seconds: Double(seconds), host: host) {
                    host.showControlNote("Waiting for the gimbal position. Try again in a moment.")
                }
            } label: {
                HStack(spacing: 5) {
                    if moving {
                        Image(systemName: "stop.fill").font(.system(size: 13, weight: .bold))
                    } else {
                        Text(verbatim: "\(number)").font(.system(size: 17, weight: .bold))
                    }
                    if !preset.name.isEmpty {
                        Text(verbatim: preset.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    }
                }
                .foregroundStyle(moving || here ? Palette.onAccent : Palette.text)
                .padding(.horizontal, 10).frame(minWidth: 40, minHeight: 40)
                .background(
                    moving || here ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Color.white.opacity(0.14)),
                    in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Rename", systemImage: "pencil") { ask(preset) }
                Button("Save this framing here", systemImage: "viewfinder") {
                    if !control.replace(preset.id, from: host) {
                        host.showControlNote("Waiting for the gimbal position. Try again in a moment.")
                    }
                }
                Button("Delete", systemImage: "trash", role: .destructive) { control.delete(preset.id) }
            }
            .accessibilityLabel(Text(verbatim: "Position \(number) \(preset.name)"))
        }

        /// Resume frame: after a lost link the camera returns to its old framing by itself, unless
        /// the operator says no within three seconds or takes the arrows.
        private var resuming: some View {
            Button {
                cancelResume()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.uturn.backward").font(.system(size: 14, weight: .bold))
                    Text(verbatim: "RESUME FRAME \(countdown)").font(.system(size: 13, weight: .bold)).monospacedDigit()
                    Text(verbatim: "CANCEL").font(.system(size: 13, weight: .heavy)).foregroundStyle(Color.white)
                        .padding(.horizontal, 10).frame(height: 30)
                        .background(Color.black, in: RoundedRectangle(cornerRadius: 7))
                }
                .foregroundStyle(Color.black).padding(.horizontal, 8).frame(minHeight: 40).fixedSize()
                .background(Color.yellow, in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain).accessibilityLabel(Text(verbatim: "Cancel resume frame"))
        }

        private func cancelResume() {
            resume?.cancel()
            resume = nil
            countdown = 0
            last.dismiss()
        }

        private func startResume(_ offer: GimbalPreset) {
            // An arrow or another position takes over and ends the countdown.
            GimbalMoveOwner.take { cancelResume() }
            countdown = 3
            resume = Task { @MainActor in
                while countdown > 0 {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    countdown -= 1
                }
                guard !Task.isCancelled else { return }
                resume = nil
                last.dismiss()
                if !control.go(to: offer, seconds: Double(max(seconds, 3)), host: host) {
                    host.showControlNote("Could not resume the frame: no gimbal position.")
                }
            }
        }

        private var add: some View {
            Button {
                if let preset = control.save(from: host) { return ask(preset) }
                host.showControlNote("Waiting for the gimbal position. Try again in a moment.")
            } label: {
                Image(systemName: "plus").font(.system(size: 16, weight: .bold)).foregroundStyle(Palette.text)
                    .frame(width: 40, height: 40)
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.text.opacity(0.5), lineWidth: 1.5))
            }
            .buttonStyle(.plain).accessibilityLabel(Text(verbatim: "Save position"))
        }

        /// How long one move takes.
        private var time: some View {
            Menu {
                Toggle(isOn: $resumes) { Text(verbatim: "Resume frame after a lost link") }
                Divider()
                ForEach([2, 3, 4, 6, 8, 10, 15, 20, 30, 60], id: \.self) { value in
                    Button { seconds = value } label: {
                        if seconds == value { Label("\(value) s", systemImage: "checkmark") } else { Text(verbatim: "\(value) s") }
                    }
                }
            } label: {
                VStack(spacing: 1) {
                    Text(verbatim: "TIME").font(.system(size: 9, weight: .bold))
                    Text(verbatim: "\(seconds) s").font(.system(size: 14, weight: .bold))
                }
                .foregroundStyle(Palette.text).frame(width: 46, height: 40)
                .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
            }
        }

        private func ask(_ preset: GimbalPreset) {
            name = preset.name
            naming = preset
        }
    }
#endif
