#if os(iOS)
    import MonitorPresentation
    import MonitorUI
    import OpenCineCameraVocabulary
    import OpenCineMotion
    import SwiftUI

    /// The gimbal settings in one small card: every choice in sight, one tap each, beside the picture
    /// and clear of the tool palette. Actions stay on the session; this file is presentation only.
    public struct LiveGimbalSheetHost<Host: GimbalPanelHost>: View {
        @Environment(Host.self) private var model
        @Environment(\.interfaceLocked) private var interfaceLocked
        @Environment(\.scenePhase) private var scenePhase
        var layout: LiveMonitorLayout
        var cluster: GimbalCluster
        @State private var appeared = false
        @State private var confirmsCalibration = false

        public init(layout: LiveMonitorLayout, cluster: GimbalCluster) {
            self.layout = layout
            self.cluster = cluster
        }

        /// Opening the floating editor is presentation only. Mode, speed and ramp
        /// still require a live link that takes settings.
        private var canPresentEditor: Bool {
            appeared && scenePhase == .active && model.liveGimbalPanel == .sheet
                && !interfaceLocked && !model.isEditingChrome && model.liveChromeInteractive
        }

        private var canApply: Bool {
            canPresentEditor && model.canSetGimbalConfiguration
        }

        public var body: some View {
            let _ = cluster
            let width: CGFloat = 300
            let trailing = min(layout.viewport.width - layout.safeArea.trailing, layout.onFeed.maxX) - 8
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(verbatim: "GIMBAL").font(MonitorTheme.font(12, weight: .bold))
                        .foregroundStyle(MonitorTheme.text)
                    Spacer()
                    Button { model.liveGimbalPanel = .none } label: { MonitorCloseMark(size: 28) }
                        .buttonStyle(MonitorButtonStyle()).padding(-8)
                        .accessibilityLabel(Text(verbatim: "Close"))
                        .accessibilityIdentifier("gimbal.close")
                }
                row("MODE", GimbalMode.pickerOrder, selected: model.gimbalMode,
                    title: { $0.label(in: model.cameraLabelProfile) }, select: model.setGimbalMode)
                row("SPEED", GimbalSpeed.pickerOrder, selected: model.gimbalSpeed,
                    title: { $0.label }, select: model.setGimbalSpeed)
                row("RAMP", GimbalRamp.pickerOrder, selected: model.gimbalRamp,
                    title: { $0.label }, select: { model.gimbalRamp = $0 })
                calibration
            }
            .padding(10)
            .frame(width: width)
            .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 14))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .offset(x: trailing - width, y: layout.safeArea.top + 48)
            .onAppear { appeared = true }
            .onDisappear { appeared = false }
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
                            .frame(maxWidth: .infinity, minHeight: 36)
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
            .foregroundStyle(MonitorTheme.secondary)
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

        private func row<T: Hashable>(
            _ name: String, _ options: [T], selected: T,
            title: @escaping (T) -> String, select: @escaping (T) -> Void
        ) -> some View {
            HStack(spacing: 5) {
                Text(verbatim: name).font(MonitorTheme.font(10, weight: .bold))
                    .foregroundStyle(MonitorTheme.secondary).frame(width: 44, alignment: .leading)
                ForEach(options, id: \.self) { option in
                    let on = option == selected
                    Button {
                        guard canApply, !on else { return }
                        OperatorSettingsHaptics.selection(enabled: model.hapticsEnabled)
                        select(option)
                    } label: {
                        Text(verbatim: title(option)).font(MonitorTheme.font(11, weight: .semibold))
                            .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.75)
                            .foregroundStyle(on ? Color.black : MonitorTheme.text)
                            .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36)
                            .background(on ? Color.white : Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(MonitorButtonStyle())
                    .accessibilityLabel(Text(verbatim: "\(name) \(title(option))"))
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .opacity(canApply ? 1 : 0.5)
        }
    }
#endif
