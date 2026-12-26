#if os(iOS)
    import MonitorUI
    import SwiftUI

    /// Common capture control. Only the photo service and integration mode editor are slots.
    /// Keep this mounted beneath overlays so a confirmation has one stable lifetime.
    /// `enabled` is the surface admission (the lock dims it); `busy` keeps it inert without that
    /// look. Press, hold, look and spoken state come from `MonitorCapturePolicy`.
    public struct MonitorCaptureButton: View {
        private let control: MonitorControlModel
        private let diameter: CGFloat
        private let enabled: Bool
        private let busy: Bool
        private let photo: Bool
        private let confirm: Bool
        private let haptics: Bool
        private let takePhoto: () -> Void
        private let openMode: (() -> Void)?
        private let pressSignal: Int
        private let blockedReason: String?
        /// Offered after a hold of five seconds and a yes, never while recording.
        private let sleep: (() -> Void)?
        @GestureState private var touching = false
        @State private var pressedAt: Date?
        @State private var hold: Task<Void, Never>?
        @State private var countsToSleep = false
        @State private var asksSleep = false
        private var willConfirm: (() -> Void)?
        @State private var confirmOpen = false
        @State private var approved: MonitorControlModel.RecordEditor?

        public init(
            control: MonitorControlModel, diameter: CGFloat, enabled: Bool, busy: Bool = false,
            photo: Bool = false,
            confirm: Bool = false, haptics: Bool = true,
            takePhoto: @escaping () -> Void = {},
            openMode: (() -> Void)? = nil,
            pressSignal: Int = 0,
            blockedReason: String? = nil, sleep: (() -> Void)? = nil
        ) {
            self.sleep = sleep
            self.control = control
            self.diameter = diameter
            self.enabled = enabled
            self.busy = busy
            self.photo = photo
            self.confirm = confirm
            self.haptics = haptics
            self.takePhoto = takePhoto
            self.openMode = openMode
            self.pressSignal = pressSignal
            self.blockedReason = blockedReason
        }

        /// Let the live surface retire input before the dialog covers its controls.
        package func onRecordConfirmation(_ action: @escaping () -> Void) -> Self {
            var button = self
            button.willConfirm = action
            return button
        }

        private var editor: MonitorControlModel.RecordEditor? {
            control.recordEditor()
        }
        private var policy: MonitorCapturePolicy {
            MonitorCapturePolicy(
                enabled: enabled, busy: busy, pending: control.recordPending, photo: photo,
                canRecord: editor != nil, recording: control.isRecording, offersMode: openMode != nil,
                blockedReason: blockedReason)
        }
        private var interactive: Bool { policy.pressAdmitted }
        private var recording: Bool { control.isRecording == true }

        public var body: some View {
            lamp
                .contentShape(Circle())
                .gesture(openMode == nil ? direct : modeOnHold)
                .onChange(of: touching) { _, on in if !on { release() } }
                .sensoryFeedback(.impact(weight: .medium), trigger: pressedAt) { _, at in haptics && at != nil }
                .alert(localized("Turn the camera off?"), isPresented: $asksSleep) {
                    Button(localized("Turn off"), role: .destructive) { if !recording { sleep?() } }
                    Button(localized("Cancel"), role: .cancel) {}
                }
                // A Mac's right-click runs the hold action (the capture mode, where offered).
                .monitorSecondaryClick { perform(policy.holdAction) }
                .opacity(policy.opacity)
                .sensoryFeedback(
                    haptics ? .impact(weight: .heavy) : .impact(flexibility: .solid, intensity: 0),
                    trigger: control.isRecording
                )
                .confirmationDialog(
                    approved?.recording == true ? localized("Stop recording?") : localized("Start recording?"),
                    isPresented: $confirmOpen, titleVisibility: .visible
                ) {
                    Button(
                        approved?.recording == true ? localized("Stop") : localized("Start"),
                        role: approved?.recording == true ? .destructive : nil
                    ) {
                        guard interactive, !photo, let approved else { return }
                        self.approved = nil
                        control.commitRecord(from: approved)
                    }
                    Button(localized("Cancel"), role: .cancel) { approved = nil }
                }
                .onChange(of: editor) { _, _ in
                    if let approved, !control.canCommitRecord(from: approved) { retireApproval() }
                }
                .onChange(of: enabled) { _, _ in retireApproval() }
                // A press from elsewhere (a desktop window's record key) presses this button,
                // with its admission and its confirmation.
                .onChange(of: pressSignal) { _, _ in press() }
                .onChange(of: photo) { _, _ in retireApproval() }
                .accessibilityHidden(false)
                .accessibilityLabel(policy.accessibilityLabel)
                .accessibilityValue(policy.stateDescription ?? "")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { press() }
                .accessibilityActions {
                    // Named only when the source offers a mode sheet, like the Android long-click label.
                    if let label = policy.holdAccessibilityLabel {
                        Button(label) { if policy.modeAdmitted { openMode?() } }
                    }
                }
                .accessibilityIdentifier(photo ? "monitor.system.shutter" : "monitor.system.record")
                .disabled(!policy.interactive)
        }

        /// The key answers the finger at once. Until the camera confirms, the coming state blinks:
        /// a steady red square always means a recording the camera reported.
        private var lamp: some View {
            let pending = control.recordPending && !photo
            return TimelineView(.animation(minimumInterval: 0.05, paused: !pending)) { context in
                MonitorRecordLamp(diameter: diameter, recording: pending ? !recording : recording, photo: photo)
                    .opacity(pending ? 0.35 + 0.65 * abs(sin(context.date.timeIntervalSinceReferenceDate * 5)) : 1)
            }
            .scaleEffect(pressedAt == nil ? 1 : 0.88)
            .animation(.easeOut(duration: 0.08), value: pressedAt)
            .overlay {
                Circle().trim(from: 0, to: countsToSleep ? 1 : 0)
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(countsToSleep ? .linear(duration: 3) : nil, value: countsToSleep)
                    .allowsHitTesting(false)
            }
        }

        private var modeOnHold: AnyGesture<Void> {
            AnyGesture(LongPressGesture(minimumDuration: 0.45).exclusively(before: TapGesture())
                .onEnded { gesture in
                    switch gesture {
                    case .first: perform(policy.holdAction)
                    case .second: perform(policy.tapAction)
                    }
                }.map { _ in () })
        }

        /// A press of up to two seconds is a press. A longer one, where the camera can sleep, shows
        /// a ring that closes at five seconds and then asks.
        private var direct: AnyGesture<Void> {
            AnyGesture(DragGesture(minimumDistance: 0)
                .updating($touching) { _, on, _ in on = true }
                .onChanged { _ in
                    guard pressedAt == nil, policy.interactive, !asksSleep else { return }
                    pressedAt = Date()
                    guard sleep != nil, !recording else { return }
                    hold = Task { @MainActor in
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        countsToSleep = true
                        do { try await Task.sleep(for: .seconds(3)) } catch { return }
                        release()
                        if !recording, !control.recordPending { asksSleep = true }
                    }
                }
                .onEnded { value in
                    let began = pressedAt, counted = countsToSleep
                    release()
                    let half = diameter / 2
                    guard began != nil, !counted,
                        hypot(value.location.x - half, value.location.y - half) < diameter else { return }
                    perform(policy.tapAction)
                }.map { _ in () })
        }

        private func release() {
            hold?.cancel()
            hold = nil
            pressedAt = nil
            countsToSleep = false
        }

        private func perform(_ action: MonitorCapturePolicy.Action?) {
            switch action {
            case .press: press()
            case .openMode: openMode?()
            case nil: break
            }
        }

        private func press() {
            guard interactive else { return }
            if photo {
                takePhoto()
            } else if confirm {
                guard let editor else { return }
                willConfirm?()
                approved = editor
                confirmOpen = true
            } else {
                control.record(start: nil)
            }
        }

        private func retireApproval() {
            approved = nil
            confirmOpen = false
        }
    }
#endif
