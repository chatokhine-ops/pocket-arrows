#if os(iOS)
    import MonitorPresentation
    import MonitorUI
    import Observation
    import OpenCineCameraVocabulary
    import OpenCineMotion
    import SwiftUI

    typealias GimbalArrowHost = GimbalStickHost & GimbalPanelHost

    /// Turns arrow presses into joystick throws at the operator's speed, 25 times a second, with
    /// the camera's reported pose closing the loop. It uses the joystick's own path, so every lock,
    /// stale picture and end of travel is handled the way it is for the joystick.
    @MainActor @Observable final class GimbalArrowController {
        @ObservationIgnored private weak var host: (any GimbalArrowHost)?
        /// DJI's controllable range of the Pocket 3: 58 degrees one way, 235 the other; tilt -120 to 70.
        @ObservationIgnored private var drive = GimbalArrowDrive(
            bounds: MotionBounds(pan: -57...234, tilt: -118...69), speed: .one, motors: loadMotors())
        private static let motorsKey = "GimbalArrows.motors.v1"

        private static func loadMotors() -> [GimbalArrowDrive.Motor] {
            guard let data = UserDefaults.standard.data(forKey: motorsKey) else { return [] }
            return (try? JSONDecoder().decode([GimbalArrowDrive.Motor].self, from: data)) ?? []
        }

        private func saveMotors() {
            guard let data = try? JSONEncoder().encode(drive.motors) else { return }
            UserDefaults.standard.set(data, forKey: Self.motorsKey)
        }

        @ObservationIgnored private var pump: Task<Void, Never>?
        @ObservationIgnored private var last = 0.0
        /// Straight throw, no rest zone: the drive already shapes it.
        private static let mapping = GimbalStick.Mapping(deadzone: 0, curve: .linear)

        private var now: Double { ProcessInfo.processInfo.systemUptime }

        /// False when the camera does not report where it points.
        func press(_ arrow: GimbalArrowDrive.Arrow, speed: GimbalArrowDrive.Speed, host: any GimbalArrowHost) -> Bool {
            guard let live = host.overlayGimbalWaypoint else { stop(); return false }
            if pump == nil { GimbalMoveOwner.take { [weak self] in self?.stop() } }
            self.host = host
            drive.speed = speed
            drive.press(arrow, at: now, live: live)
            guard pump == nil else { return true }
            last = now
            pump = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self, self.pump != nil else { return }
                    self.tick()
                    do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                }
            }
            return true
        }

        func release(_ arrow: GimbalArrowDrive.Arrow) { drive.release(arrow) }

        func stop() {
            guard pump != nil else { return }
            pump?.cancel()
            pump = nil
            drive.cancel()
            saveMotors()
            host?.gimbalScreenHeld = false
            host?.endGimbalStick()
            host = nil
        }

        private func tick() {
            let time = now
            // No fresh pose means no motion.
            guard let host, let live = host.overlayGimbalWaypoint else { return stop() }
            let out = drive.tick(at: time, dt: time - last, live: live)
            last = time
            if drive.isIdle { return stop() }
            if !host.gimbalScreenHeld { host.gimbalScreenHeld = true }
            host.updateGimbalStick(x: out.x, y: out.y, mapping: Self.mapping)
        }
    }

    /// Lets the operator drag a panel anywhere on the screen by its handle. The place is kept
    /// separately for portrait and landscape.
    struct MovablePanel<Content: View>: View {
        typealias Handle = AnyGesture<Void>
        let base: CGRect
        let viewport: CGSize
        @AppStorage private var stored: String
        @State private var drag = CGSize.zero
        private let content: (Handle) -> Content

        init(name: String, base: CGRect, viewport: CGSize, @ViewBuilder content: @escaping (Handle) -> Content) {
            self.base = base
            self.viewport = viewport
            self.content = content
            let side = viewport.height > viewport.width ? "portrait" : "landscape"
            _stored = AppStorage(wrappedValue: "", "MovablePanel.\(name).\(side)")
        }

        /// The saved center as a share of the screen, else the default place.
        private var home: CGPoint {
            let parts = stored.split(separator: " ").compactMap { Double($0) }
            guard parts.count == 2 else { return CGPoint(x: base.midX, y: base.midY) }
            return CGPoint(x: parts[0] * viewport.width, y: parts[1] * viewport.height)
        }

        private var place: CGPoint {
            func inside(_ value: CGFloat, _ half: CGFloat, _ limit: CGFloat) -> CGFloat {
                max(half + 4, min(value, limit - half - 4))
            }
            return CGPoint(
                x: inside(home.x + drag.width, base.width / 2, viewport.width),
                y: inside(home.y + drag.height, base.height / 2, viewport.height))
        }

        var body: some View {
            content(AnyGesture(gesture.map { _ in () }))
                .frame(width: base.width, height: base.height)
                .scaleEffect(drag == .zero ? 1 : 1.04)
                .position(place)
        }

        private var gesture: some Gesture<DragGesture.Value> {
            DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { drag = $0.translation }
                .onEnded { _ in
                    let end = place
                    if viewport.width > 0, viewport.height > 0 {
                        stored = "\(Double(end.x / viewport.width)) \(Double(end.y / viewport.height))"
                    }
                    drag = .zero
                }
        }
    }

    /// Reports finger down and finger up, and up again when the system cancels the touch.
    private struct HoldKey<Label: View>: View {
        let title: String
        let onChange: (Bool) -> Void
        @ViewBuilder let label: (Bool) -> Label
        @GestureState private var down = false

        var body: some View {
            label(down)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).updating($down) { _, state, _ in state = true })
                .onChange(of: down) { _, value in onChange(value) }
                .sensoryFeedback(.impact(weight: .light), trigger: down) { _, new in new }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: title))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    onChange(true)
                    onChange(false)
                }
        }
    }

    /// Four arrows in place of the on-screen joystick: tap for one step, hold to turn.
    struct LiveGimbalArrows<Host: LiveChromeHost & GimbalArrowHost, Palette: LiveChromePalette>: View {
        let host: Host
        let enabled: Bool
        let side: CGFloat
        let handle: AnyGesture<Void>
        @AppStorage("GimbalArrows.turnSpeed") private var turnSpeed = 1
        @State private var control = GimbalArrowController()
        @Environment(\.scenePhase) private var scenePhase

        private var speed: GimbalArrowDrive.Speed { .init(rawValue: turnSpeed) ?? .one }

        var body: some View {
            let third = side / 3
            ZStack {
                key(.up, "chevron.up", "Up").offset(y: -third)
                key(.down, "chevron.down", "Down").offset(y: third)
                key(.left, "chevron.left", "Left").offset(x: -third)
                key(.right, "chevron.right", "Right").offset(x: third)
                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.text.opacity(0.7))
                    .frame(width: third, height: third)
                    .contentShape(Rectangle())
                    .gesture(handle)
                    .accessibilityLabel(Text(verbatim: "Move arrows"))
            }
            .frame(width: side, height: side)
            .allowsHitTesting(enabled)
            .onChange(of: enabled) { _, on in if !on { control.stop() } }
            .onChange(of: scenePhase) { _, phase in if phase != .active { control.stop() } }
            .onDisappear { control.stop() }
        }

        private func key(_ arrow: GimbalArrowDrive.Arrow, _ symbol: String, _ title: String) -> some View {
            HoldKey(title: title) { down in
                guard down else { return control.release(arrow) }
                guard enabled else { return }
                if control.press(arrow, speed: speed, host: host) { return }
                host.showControlNote("Waiting for the gimbal position. Try again in a moment.")
            } label: { down in
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(down ? Palette.onAccent : Palette.text)
                    .frame(width: side / 3, height: side / 3)
                    .background(
                        down ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Color.black.opacity(0.45)),
                        in: RoundedRectangle(cornerRadius: 9))
            }
        }
    }

    /// Whether a zoom key is down, shared with the running zoom.
    @MainActor private final class ZoomHold { var down = false }

    /// TURN SPEED and ZOOM SPEED, chosen before a move, and the two zoom keys.
    struct LiveMoveSpeedPanel<Host: LiveChromeHost & GimbalArrowHost, Palette: LiveChromePalette>: View {
        static var size: CGSize { CGSize(width: 232, height: 124) }
        let host: Host
        let enabled: Bool
        let showsZoom: Bool
        let handle: AnyGesture<Void>
        @AppStorage("GimbalArrows.turnSpeed") private var turnSpeed = 1
        @AppStorage("GimbalArrows.zoomSpeed") private var zoomSpeed = 1
        @State private var zooming: Task<Void, Never>?
        @State private var zoomHeld = ZoomHold()
        @State private var zoomDirection = true

        var body: some View {
            VStack(alignment: .trailing, spacing: 6) {
                row("TURN SPEED", $turnSpeed)
                if showsZoom { row("ZOOM SPEED", $zoomSpeed) }
                HStack(spacing: 6) {
                    if showsZoom {
                        zoomKey("minus", "Zoom out", zoomIn: false)
                        zoomKey("plus", "Zoom in", zoomIn: true)
                    }
                    if showsZoom {
                        Button { endZoom(); GimbalMoveOwner.stopAll(); host.cycleZoom(to: 1) } label: {
                            Text(verbatim: "1×")
                                .font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.text)
                                .frame(width: 38, height: 36)
                                .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain).accessibilityLabel(Text(verbatim: "Zoom to 1×"))
                    }
                    // Whole-body moves by the camera itself. While recording each takes a longer press,
                    // so a stray touch cannot spoil the shot.
                    bodyMove("Turn around 180°", hint: "Recording: hold to turn around") {
                        Text(verbatim: "180°").font(.system(size: 13, weight: .bold))
                    } move: { host.flipGimbal() }
                    bodyMove("Recenter", hint: "Recording: hold to recenter") {
                        Image(systemName: "scope").font(.system(size: 16, weight: .bold))
                    } move: { host.performGimbalDoubleTap() }
                }
            }
            .padding(6)
            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
            .allowsHitTesting(enabled)
            .onChange(of: enabled) { _, on in if !on { endZoom() } }
            .onDisappear { endZoom() }
        }

        private func bodyMove(
            _ title: String, hint: String, @ViewBuilder label: () -> some View,
            move: @escaping @MainActor () -> Void
        ) -> some View {
            Button {
                if host.cameraStatus.isRecording { return host.showControlNote(hint) }
                GimbalMoveOwner.stopAll()
                move()
            } label: {
                label()
                    .foregroundStyle(Palette.text)
                    .frame(width: 42, height: 36)
                    .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.7).onEnded { _ in
                guard host.cameraStatus.isRecording else { return }
                GimbalMoveOwner.stopAll()
                move()
            })
            .accessibilityLabel(Text(verbatim: title))
        }

        private func row(_ title: String, _ value: Binding<Int>) -> some View {
            HStack(spacing: 4) {
                Text(verbatim: title)
                    .font(.system(size: 10, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(Palette.text)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    .contentShape(Rectangle())
                    .gesture(handle)
                ForEach(1...3, id: \.self) { level in
                    let on = value.wrappedValue == level
                    Button { value.wrappedValue = level } label: {
                        Text(verbatim: "\(level)")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(on ? Palette.onAccent : Palette.text)
                            .frame(width: 32, height: 32)
                            .background(
                                on ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Color.white.opacity(0.14)),
                                in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: "\(title) \(level)"))
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }

        private func zoomKey(_ symbol: String, _ title: String, zoomIn: Bool) -> some View {
            HoldKey(title: title) { down in
                if down, enabled { startZoom(zoomIn: zoomIn) } else if zoomDirection == zoomIn { releaseZoom() }
            } label: { down in
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(down ? Palette.onAccent : Palette.text)
                    .frame(maxWidth: .infinity).frame(height: 36)
                    .background(
                        down ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Color.white.opacity(0.14)),
                        in: RoundedRectangle(cornerRadius: 7))
            }
        }

        private func startZoom(zoomIn: Bool) {
            // The same key again while the zoom still breathes out: it gathers speed from there.
            if zooming != nil, zoomDirection == zoomIn { zoomHeld.down = true; return }
            endZoom()
            GimbalMoveOwner.stopAll()
            let anchor = max(host.zoomFactor, 1)
            let limit = host.zoomStops.last ?? 1
            let held = zoomHeld
            held.down = true
            zoomDirection = zoomIn
            host.zoomPinchWillBegin()
            zooming = Task { @MainActor [weak host = host] in
                var glide = ZoomGlide(from: anchor, zoomIn: zoomIn, max: limit)
                var last = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled, !glide.finished {
                    do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                    guard let host else { return }
                    let time = ProcessInfo.processInfo.systemUptime
                    let speed = ZoomDrive.Speed(rawValue: zoomSpeed) ?? .one
                    let factor = glide.tick(dt: time - last, held: held.down, speed: speed)
                    last = time
                    host.updateZoomPinch(magnification: factor / anchor)
                }
                guard !Task.isCancelled else { return }
                endZoom()
            }
        }

        /// The key is up: the zoom slows down by itself.
        private func releaseZoom() { zoomHeld.down = false }

        private func endZoom() {
            guard let task = zooming else { return }
            task.cancel()
            zooming = nil
            host.endZoomPinch()
        }
    }
#endif
