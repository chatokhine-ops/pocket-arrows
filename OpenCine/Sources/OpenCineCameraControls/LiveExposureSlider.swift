#if os(iOS)
    import MonitorPresentation
    import MonitorUI
    import OpenCineCameraVocabulary
    import OpenCineMedia
    import SwiftUI

    /// The exposure scale with a sun the finger moves: up is brighter, down is darker. In Auto it
    /// sets the exposure compensation, the same value as the EV wheel. In Manual the scale is the
    /// ISO and the sun moves only under the finger; the shutter stays. The small arrow beside the
    /// scale is the camera's meter: the ISO at which the picture would be neither light nor dark.
    /// The number on top is the handle that moves the whole scale.
    struct LiveExposureSlider<Host: LiveChromeHost & GimbalArrowHost, Palette: LiveChromePalette>: View {
        static var width: CGFloat { 60 }
        /// Long enough for a thumb; in landscape as long as the screen lets it.
        static func height(in viewport: CGSize) -> CGFloat {
            viewport.height > viewport.width ? 280 : max(180, min(290, viewport.height - 90))
        }

        private enum Start: Equatable {
            case compensation(EvComp)
            case iso(IsoIndex, neutral: Double?)
        }

        let host: Host
        let enabled: Bool
        /// Under the screen lock the sun answers only to a long press, for one move.
        var locked = false
        let handle: AnyGesture<Void>
        @State private var opened = false
        @State private var start: Start?
        @State private var refused = false
        /// Where the finger holds the sun; it follows without steps.
        @State private var chosen: Double?
        /// The step sent last; the camera takes thirds of a stop, or whole ISO stops.
        @State private var sent: Double?

        private var status: CameraStatus { host.cameraStatus }
        private var manual: Bool { status.expoMode == .manual }

        /// Auto: the chosen compensation, else what the camera meters.
        private var stops: Double? {
            if let value = status.evComp { return Double(value.thirds) / 3 }
            return metered
        }
        private var metered: Double? { status.meteredEv.map { Double($0.thirds) / 3 } }

        /// Manual: where the ISO in force stands among the ISO steps, each one stop from the next.
        private var isoStep: Int? {
            let steps = isoSteps
            let set = status.isoIndex.flatMap { $0 == .auto ? nil : $0 }
                ?? IsoIndex.nearest(to: status.iso > 0 ? status.iso : 400, available: steps)
            return set.flatMap { steps.firstIndex(of: $0) }
        }

        /// The step at which the camera's meter would read 0. It stays while the finger moves the
        /// sun: the meter follows a new ISO only a moment later.
        private var neutralStep: Double? {
            if case .iso(_, let neutral)? = start { return neutral }
            guard let isoStep, let metered else { return nil }
            return Double(isoStep) - metered
        }

        private var span: Double { manual ? Double(max(1, isoSteps.count - 1)) : 6 }
        /// The sun's place on the scale, from 0 at the bottom.
        private var place: Double? {
            if manual { return chosen ?? isoStep.map(Double.init) }
            return (chosen ?? stops).map { $0 + 3 }
        }
        private var figure: String {
            guard manual else { return (sent ?? stops).map(ExposureCompensation.label(stops:)) ?? "\u{2014}" }
            let steps = isoSteps
            guard let step = sent.map({ Int($0) }) ?? isoStep, steps.indices.contains(step) else { return "\u{2014}" }
            return steps[step].label
        }

        private var isoSteps: [IsoIndex] {
            CaptureLists.isoIndices(from: status).filter { $0 != .auto }
                .sorted { ($0.isoValue ?? 0) < ($1.isoValue ?? 0) }
        }

        var body: some View {
            VStack(spacing: 2) {
                VStack(spacing: 0) {
                    Text(verbatim: figure)
                        .font(.system(size: 16, weight: .bold)).monospacedDigit().lineLimit(1)
                    Text(verbatim: manual ? "ISO" : "EV")
                        .font(.system(size: 10, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                }
                .foregroundStyle(Palette.text)
                .frame(width: Self.width, height: 38).contentShape(Rectangle())
                .gesture(handle).allowsHitTesting(!locked)
                GeometryReader { proxy in
                    track(proxy.size)
                        .contentShape(Rectangle())
                        .gesture(locked ? guarded(proxy.size.height) : free(proxy.size.height))
                }
                if manual {
                    HStack(spacing: 3) {
                        MeterArrow().fill(Palette.text).frame(width: 6, height: 9)
                        Text(verbatim: metered.map(ExposureCompensation.label(stops:)) ?? "\u{2014}")
                            .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(Palette.text)
                    }
                    .frame(width: Self.width, height: 24).allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: "Light meter"))
                    .accessibilityValue(Text(verbatim: metered.map(ExposureCompensation.label(stops:)) ?? "Unknown"))
                } else {
                    Button { host.facePriorityExposureEnabled.toggle() } label: {
                        VStack(spacing: 0) {
                            Image(systemName: "face.smiling").font(.system(size: 17, weight: .bold))
                            Text(verbatim: "FACE").font(.system(size: 9, weight: .bold))
                        }
                        .foregroundStyle(host.facePriorityExposureEnabled ? Palette.onAccent : Palette.text)
                        .frame(width: Self.width - 10, height: 36)
                        .background(
                            host.facePriorityExposureEnabled
                                ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Color.white.opacity(0.14)),
                            in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain).padding(.bottom, 5).allowsHitTesting(!locked)
                    .accessibilityLabel(Text(verbatim: "Face priority"))
                    .accessibilityAddTraits(host.facePriorityExposureEnabled ? .isSelected : [])
                }
            }
            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
            .opacity(locked && !opened ? 0.4 : 1)
            .allowsHitTesting(enabled)
            .sensoryFeedback(.impact(weight: .medium), trigger: opened) { _, on in on }
            .onChange(of: locked) { _, _ in opened = false }
            .onChange(of: enabled) { _, on in
                if !on {
                    start = nil
                    chosen = nil
                    sent = nil
                    refused = false
                }
            }
            .sensoryFeedback(.selection, trigger: sent)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: "Exposure"))
            .accessibilityValue(Text(verbatim: figure))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: move(by: 1, length: 6)
                case .decrement: move(by: -1, length: 6)
                @unknown default: break
                }
                start = nil
                chosen = nil
                sent = nil
                refused = false
            }
        }

        private func finish() {
            start = nil
            chosen = nil
            sent = nil
            refused = false
            opened = false
        }

        private func free(_ height: CGFloat) -> AnyGesture<Void> {
            AnyGesture(DragGesture(minimumDistance: 2)
                .onChanged { move(by: -$0.translation.height, length: Self.travel(height)) }
                .onEnded { _ in finish() }.map { _ in () })
        }

        private func guarded(_ height: CGFloat) -> AnyGesture<Void> {
            AnyGesture(LongPressGesture(minimumDuration: 0.5).sequenced(before: DragGesture(minimumDistance: 0))
                .onChanged { value in
                    guard case .second(true, let drag) = value else { return }
                    opened = true
                    if let drag, abs(drag.translation.height) > 2 || start != nil {
                        move(by: -drag.translation.height, length: Self.travel(height))
                    }
                }
                .onEnded { _ in finish() }.map { _ in () })
        }

        private static func travel(_ height: CGFloat) -> CGFloat { max(1, height - 52) }

        private func track(_ size: CGSize) -> some View {
            let length = Self.travel(size.height)
            let x = size.width / 2
            let steps = isoSteps
            let marks = manual ? steps.count : 7
            func y(_ place: Double) -> CGFloat { 26 + length * CGFloat(1 - min(span, max(0, place)) / span) }
            func end(_ text: String, _ at: CGFloat) -> some View {
                Text(verbatim: text).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(Palette.text).position(x: x, y: at)
            }
            return ZStack {
                Capsule().fill(Palette.text.opacity(0.55)).frame(width: 3, height: length)
                    .position(x: x, y: 26 + length / 2)
                ForEach(0..<marks, id: \.self) { mark in
                    let zero = !manual && mark == 3
                    Rectangle().fill(Palette.text.opacity(zero ? 1 : 0.55))
                        .frame(width: zero ? 20 : 10, height: 2)
                        .position(x: x, y: y(Double(mark)))
                }
                end(manual ? steps.last?.label ?? "" : "+3", 9)
                end(manual ? steps.first?.label ?? "" : "\u{2212}3", size.height - 9)
                if manual, let neutral = neutralStep {
                    // At an end of the scale it is dim: the light asks for more than the ISO has.
                    MeterArrow().fill(Palette.text)
                        .frame(width: 8, height: 12)
                        .opacity(neutral < 0 || neutral > span ? 0.45 : 1)
                        .position(x: 8, y: y(neutral))
                        .animation(.easeOut(duration: 0.25), value: neutral)
                }
                if let place {
                    Image(systemName: "sun.max.fill").font(.system(size: 24, weight: .bold))
                        .foregroundStyle(start == nil ? Color.yellow : Palette.accent)
                        .padding(3).background(Color.black.opacity(0.75), in: Circle())
                        .position(x: x, y: y(place))
                }
            }
        }

        private func refuse(_ note: String) {
            refused = true
            host.showControlNote(note)
        }

        private func begin() -> Start? {
            if host.autoExposureLocked {
                refuse("Exposure is locked. Set EXPOSURE to Auto or Manual first.")
                return nil
            }
            if manual {
                // Without an ISO of its own yet, start from the one the camera uses now.
                let set = status.isoIndex.flatMap { $0 == .auto ? nil : $0 }
                guard let iso = set ?? IsoIndex.nearest(to: status.iso > 0 ? status.iso : 400, available: isoSteps) else {
                    refuse("The camera offers no ISO now.")
                    return nil
                }
                return .iso(iso, neutral: neutralStep)
            }
            if host.facePriorityExposureEnabled {
                // The operator's hand wins over the automatic follow.
                let current = status.evComp ?? .zero
                host.facePriorityExposureEnabled = false
                host.showControlNote("Face priority is off. The sun sets EV now.")
                return .compensation(current)
            }
            return .compensation(status.evComp ?? .zero)
        }

        /// `distance` points up from where the finger went down; the sun stays under the finger.
        private func move(by distance: CGFloat, length: CGFloat) {
            guard enabled, !refused else { return }
            if start == nil { start = begin() }
            guard let start else { return }
            let delta = Double(distance / length) * span
            switch start {
            case .compensation(let from):
                let origin = Double(from.thirds) / 3
                chosen = min(3, max(-3, origin + delta))
                let next = EvComp(thirds: from.thirds + Int((delta * 3).rounded()))
                let value = Double(next.thirds) / 3
                guard value != (sent ?? origin) else { return }
                sent = value
                host.commit(.ev(next), from: .sheet(nil))
            case .iso(let from, _):
                let steps = isoSteps
                guard let origin = steps.firstIndex(of: from) else { return }
                let last = Double(steps.count - 1)
                let target = min(last, max(0, Double(origin) + delta))
                chosen = target
                let index = Int(target.rounded())
                guard Double(index) != (sent ?? Double(origin)) else { return }
                sent = Double(index)
                host.commit(.iso(steps[index]), from: .sheet(nil))
            }
        }
    }

    /// The meter's pointer: it points at the scale.
    private struct MeterArrow: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.closeSubpath()
            }
        }
    }
#endif
