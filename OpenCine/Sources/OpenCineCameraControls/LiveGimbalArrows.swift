#if os(iOS)
    import MonitorPresentation
    import MonitorUI
    import Observation
    import OpenCineCameraVocabulary
    import OpenCineMotion
    import SwiftUI

    /// Streams the arrow keys' absolute targets to the camera. Uses the same guarded target stream
    /// as Phone Control, so locks, stale video, limits and other inputs stop it the same way.
    @MainActor @Observable final class GimbalArrowController {
        private(set) var pressed: Set<GimbalArrowDrive.Arrow> = []
        @ObservationIgnored private weak var host: (any TeachRepeatHost)?
        @ObservationIgnored private var owner: ObjectIdentifier?
        @ObservationIgnored private var drive: GimbalArrowDrive?
        @ObservationIgnored private var token: UInt64?
        @ObservationIgnored private var pump: Task<Void, Never>?
        @ObservationIgnored private var last = 0.0
        @ObservationIgnored private var invertPan = false

        private var now: Double { ProcessInfo.processInfo.systemUptime }

        private static func invert(_ host: any TeachRepeatHost) -> Bool {
            guard let panel = host as? any GimbalPanelHost else { return false }
            return GimbalStick.liveInvertPan(
                poseInvert: panel.gimbalPoseInvertPan, assistMirror: panel.assistMirrorsHorizontally)
        }

        /// False when the camera cannot take exact targets now.
        func press(_ arrow: GimbalArrowDrive.Arrow, speed: GimbalArrowDrive.Speed, host: any TeachRepeatHost) -> Bool {
            if drive == nil || owner != host.teachSessionID {
                stop()
                host.teachController?.cancel()
                guard let id = host.teachSessionID, let bounds = host.motionCapabilities?.bounds,
                    let live = host.teachFeedback,
                    let fresh = GimbalArrowDrive(live: live, bounds: bounds, speed: speed),
                    let stream = host.beginTeachTargets(zoom: false)
                else { return false }
                self.host = host
                owner = id
                drive = fresh
                token = stream
                invertPan = Self.invert(host)
                last = now
                pump = Task { @MainActor [weak self] in
                    while !Task.isCancelled {
                        guard let self, self.drive != nil else { return }
                        self.tick()
                        do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                    }
                }
            }
            drive?.speed = speed
            drive?.press(arrow, at: now, invertPan: invertPan)
            pressed.insert(arrow)
            return true
        }

        func release(_ arrow: GimbalArrowDrive.Arrow) {
            pressed.remove(arrow)
            drive?.release(arrow)
        }

        func stop() {
            pump?.cancel()
            pump = nil
            if let token, let host, host.teachSessionID == owner { host.endTeachTargets(token: token) }
            token = nil
            drive = nil
            owner = nil
            host = nil
            if !pressed.isEmpty { pressed = [] }
        }

        private func tick() {
            let time = now
            // A lost picture, a lock, another input or a turned picture ends the move at once.
            guard let host, let token, host.teachSessionID == owner, host.teachFeedback != nil,
                Self.invert(host) == invertPan
            else { return stop() }
            guard let target = drive?.tick(at: time, dt: time - last, invertPan: invertPan) else { return stop() }
            last = time
            if !host.sendTeachTarget(target, zoom: nil, token: token) { stop() }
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
    struct LiveGimbalArrows<Host: LiveChromeHost, Palette: LiveChromePalette>: View {
        let host: Host
        let enabled: Bool
        let side: CGFloat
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
                if let motion = host as? any TeachRepeatHost,
                    control.press(arrow, speed: speed, host: motion) { return }
                host.showControlNote("Arrows need live view, Follow or Tilt Locked mode, and tracking off")
            } label: { down in
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(down ? Palette.onAccent : Palette.text)
                    .frame(width: side / 3 + 6, height: side / 3 + 6)
                    .background(
                        down ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Color.black.opacity(0.45)),
                        in: RoundedRectangle(cornerRadius: 9))
            }
        }
    }

    /// TURN SPEED and ZOOM SPEED, chosen before a move, and the two zoom keys.
    struct LiveMoveSpeedPanel<Host: LiveChromeHost, Palette: LiveChromePalette>: View {
        static var size: CGSize { CGSize(width: 190, height: 124) }
        let host: Host
        let enabled: Bool
        let showsZoom: Bool
        @AppStorage("GimbalArrows.turnSpeed") private var turnSpeed = 1
        @AppStorage("GimbalArrows.zoomSpeed") private var zoomSpeed = 1
        @State private var zooming: Task<Void, Never>?

        var body: some View {
            VStack(alignment: .trailing, spacing: 6) {
                row("TURN SPEED", $turnSpeed)
                if showsZoom {
                    row("ZOOM SPEED", $zoomSpeed)
                    HStack(spacing: 6) {
                        zoomKey("minus", "Zoom out", zoomIn: false)
                        zoomKey("plus", "Zoom in", zoomIn: true)
                    }
                }
            }
            .padding(6)
            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
            .allowsHitTesting(enabled)
            .onChange(of: enabled) { _, on in if !on { endZoom() } }
            .onDisappear { endZoom() }
        }

        private func row(_ title: String, _ value: Binding<Int>) -> some View {
            HStack(spacing: 4) {
                Text(verbatim: title)
                    .font(.system(size: 10, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(Palette.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
                if down, enabled { startZoom(zoomIn: zoomIn) } else { endZoom() }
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
            endZoom()
            let anchor = max(host.zoomFactor, 1)
            let limit = host.zoomStops.last ?? 1
            let speed = ZoomDrive.Speed(rawValue: zoomSpeed) ?? .one
            host.zoomPinchWillBegin()
            zooming = Task { @MainActor [weak host = host] in
                var factor = anchor
                var last = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                    guard let host else { return }
                    let time = ProcessInfo.processInfo.systemUptime
                    factor = ZoomDrive.next(factor, zoomIn: zoomIn, speed: speed, dt: time - last, max: limit)
                    last = time
                    host.updateZoomPinch(magnification: factor / anchor)
                }
            }
        }

        private func endZoom() {
            guard let task = zooming else { return }
            task.cancel()
            zooming = nil
            host.endZoomPinch()
        }
    }
#endif
