#if os(iOS)
    import MonitorPresentation
    import MonitorUI
    import OpenCineCameraVocabulary
    import OpenCineMotion
    import SwiftUI

    private enum GimbalSettingsTab: String, CaseIterable {
        case mode = "Mode"
        case speed = "Speed"
        case ramp = "Ramp"
        case doubleTap = "Double-tap"
    }

    /// Trailing gimbal pane: Mode / Speed / Ramp / Double-tap tabs, one drum per tab, motion
    /// control footer. Actions stay on the session; this file is presentation only.
    public struct LiveGimbalSheetHost<Host: GimbalPanelHost>: View {
        @Environment(Host.self) private var model
        @Environment(\.interfaceLocked) private var interfaceLocked
        @Environment(\.scenePhase) private var scenePhase
        var layout: LiveMonitorLayout
        var cluster: GimbalCluster
        @State private var tab = GimbalSettingsTab.mode
        @State private var appeared = false
        @State private var confirmsCalibration = false
        @State private var interactionRevision: UInt64 = 0

        public init(layout: LiveMonitorLayout, cluster: GimbalCluster) {
            self.layout = layout
            self.cluster = cluster
        }

        private struct Context: Hashable {
            let cameraID: UUID?
            let phase: String
            let tab: GimbalSettingsTab
            let revision: UInt64
            let enabled: Bool
        }

        /// Opening the floating editor is presentation only. Mode / speed / ramp
        /// drums still require a SET-capable live datalink, matching Android's sheet.
        private var canPresentEditor: Bool {
            appeared && scenePhase == .active && model.liveGimbalPanel == .sheet
                && !interfaceLocked && !model.isEditingChrome && model.liveChromeInteractive
        }

        private var canApply: Bool {
            canPresentEditor && model.canSetGimbalConfiguration
        }

        private var interactionContext: Context {
            Context(
                cameraID: model.connectedCameraID, phase: model.connectionPhaseLabel,
                tab: tab, revision: interactionRevision, enabled: canApply)
        }

        public var body: some View {
            let _ = cluster
            MonitorInspector(
                title: LiveGimbalCopy.title, viewport: layout.viewport,
                safeArea: layout.safeArea, trailing: true, hasNavigation: false,
                preferredWidth: .assist
            ) {
                model.liveGimbalPanel = .none
            } navigation: {
                EmptyView()
            } content: {
                VStack(alignment: .leading, spacing: 14) {
                    MonitorCaptureTabs(
                        options: GimbalSettingsTab.allCases,
                        selection: tab, title: { $0.rawValue }
                    ) { next in
                        guard next != tab else { return }
                        OperatorSettingsHaptics.selection(enabled: model.hapticsEnabled)
                        tab = next
                    }

                    MonitorInspectorCard {
                        switch tab {
                        case .mode:
                            drum(
                                GimbalMode.pickerOrder, selected: model.gimbalMode,
                                title: { $0.label(in: model.cameraLabelProfile) },
                                select: model.setGimbalMode)
                        case .speed:
                            drum(
                                GimbalSpeed.pickerOrder, selected: model.gimbalSpeed,
                                title: { $0.label }, select: model.setGimbalSpeed)
                        case .ramp:
                            drum(
                                GimbalRamp.pickerOrder, selected: model.gimbalRamp,
                                title: { $0.label }, select: { model.gimbalRamp = $0 })
                        case .doubleTap:
                            drum(
                                GimbalDoubleTap.pickerOrder, selected: model.gimbalDoubleTap,
                                title: { $0.label }, select: { model.gimbalDoubleTap = $0 })
                        }
                    }
                }
            } footer: {
                // Phone Control and Motion Control send absolute angles, which this build never does;
                // the saved positions on the live view replace them.
                calibration
            }
            .onAppear { appeared = true }
            .onDisappear {
                appeared = false
                interactionRevision &+= 1
            }
            .onChange(of: tab) { _, _ in interactionRevision &+= 1 }
            .onChange(of: model.connectedCameraID) { _, _ in interactionRevision &+= 1 }
            .onChange(of: model.connectionPhaseLabel) { _, _ in interactionRevision &+= 1 }
            .onChange(of: canApply) { _, _ in interactionRevision &+= 1 }
        }

        /// The camera's own calibration, with its progress. Never while recording.
        @ViewBuilder private var calibration: some View {
            let run = model.gimbalCalibration
            let block = model.gimbalCalibrationBlock
            VStack(alignment: .leading, spacing: 8) {
                if run.isRunning {
                    Text(verbatim: "Calibrating… \(run.percent)%").font(MonitorTheme.font(12, weight: .semibold))
                    ProgressView(value: Double(run.percent), total: 100).tint(.white)
                    Text(verbatim: "Do not touch the camera.")
                        .font(MonitorTheme.font(10)).foregroundStyle(MonitorTheme.muted)
                } else {
                    Button { confirmsCalibration = true } label: {
                        Text(verbatim: "CALIBRATE GIMBAL").font(MonitorTheme.font(12, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(MonitorButtonStyle())
                    .disabled(block != nil || !canPresentEditor)
                    .opacity(block == nil ? 1 : 0.45)
                    .accessibilityIdentifier("gimbal.calibrate")
                    Text(verbatim: calibrationHint(run, block: block))
                        .font(MonitorTheme.font(10)).foregroundStyle(MonitorTheme.muted)
                }
            }
            .foregroundStyle(MonitorTheme.secondary).padding(12)
            .alert(Text(verbatim: "Calibrate gimbal?"), isPresented: $confirmsCalibration) {
                Button { model.calibrateGimbal() } label: { Text(verbatim: "Calibrate") }
                Button(role: .cancel) {} label: { Text(verbatim: "Cancel") }
            } message: {
                Text(verbatim: "Stand the camera on a flat, steady surface and let go of it. The head will move by itself.")
            }
        }

        private func calibrationHint(_ run: GimbalCalibration, block: String?) -> String {
            if let block { return block }
            switch run.phase {
            case .finished: return "Done. The gimbal is calibrated."
            case .failed(let reason): return reason
            case .idle, .running: return "Stand the camera on a flat, steady surface."
            }
        }

        private func drum<T: Equatable>(
            _ options: [T], selected: T,
            title: @escaping (T) -> String, select: @escaping (T) -> Void
        ) -> some View {
            let context = interactionContext
            return MonitorValueDrum(
                options: options.map(title),
                selection: Binding(
                    get: { title(selected) },
                    set: { value in
                        guard canApply, context == interactionContext else { return }
                        if let item = options.first(where: { title($0) == value }) { select(item) }
                    }),
                isInteractive: canApply, haptics: model.hapticsEnabled,
                interactionIdentity: { AnyHashable(interactionContext) })
        }
    }
#endif
