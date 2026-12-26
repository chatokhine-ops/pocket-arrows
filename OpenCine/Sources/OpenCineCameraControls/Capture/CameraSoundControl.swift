#if os(iOS)
    import Foundation
    import MonitorUI
    import Observation
    import OpenCineCameraVocabulary
    import SwiftUI

    /// The camera's sounds, switched from the phone. DJI's app has no such switch, so the first use
    /// finds the setting: it reads the camera's settings three times and changes nothing.
    @MainActor @Observable public final class CameraSoundControl {
        public enum Step: Int, Sendable { case on, off, onAgain }
        public enum Phase: Equatable, Sendable {
            case idle
            case asks(Step)
            case reads(Step, percent: Int)
            case failed(String)
        }

        public private(set) var phase = Phase.idle
        public private(set) var setting: CameraSoundSetting?
        public private(set) var isOn: Bool?
        @ObservationIgnored private var answers: [UInt16: [UInt8]] = [:]
        @ObservationIgnored private var readings: [[UInt16: [UInt8]]] = []
        @ObservationIgnored private var work: Task<Void, Never>?
        @ObservationIgnored private let read: @MainActor (UInt16) -> Bool
        @ObservationIgnored private let write: @MainActor (CameraSoundSetting, Bool) -> Void
        @ObservationIgnored private let log: @MainActor (String) -> Void
        private static let key = "CameraSounds.setting.v1"
        private static let ids = Array(UInt16(0)...0xFF)

        public init(
            read: @escaping @MainActor (UInt16) -> Bool, write: @escaping @MainActor (CameraSoundSetting, Bool) -> Void,
            log: @escaping @MainActor (String) -> Void
        ) {
            self.read = read
            self.write = write
            self.log = log
            setting = UserDefaults.standard.data(forKey: Self.key)
                .flatMap { try? JSONDecoder().decode(CameraSoundSetting.self, from: $0) }
        }

        /// Every setting the camera reports passes here.
        public func note(id: UInt16, value: [UInt8]) {
            if case .reads = phase { answers[id] = value }
            if let setting, setting.id == id, let byte = value.first {
                isOn = byte == setting.on ? true : byte == setting.off ? false : nil
            }
        }

        public func refresh() { if let setting { _ = read(setting.id) } }

        public func begin() {
            cancel()
            phase = .asks(.on)
        }

        public func cancel() {
            work?.cancel()
            work = nil
            readings = []
            phase = .idle
        }

        /// The operator did what the present step asks: read the settings now.
        public func proceed() {
            guard case .asks(let step) = phase else { return }
            phase = .reads(step, percent: 0)
            answers = [:]
            work = Task { [weak self] in
                guard let self else { return }
                // A lost answer would hide the setting, so what stayed silent is asked once more.
                for pass in 0..<2 {
                    let open = Self.ids.filter { self.answers[$0] == nil && (self.readings.first?[$0] != nil || self.readings.isEmpty) }
                    for (index, id) in open.enumerated() {
                        guard !Task.isCancelled else { return }
                        guard self.read(id) else { return self.fail("The camera is not connected. Try again.") }
                        self.phase = .reads(step, percent: (pass * 50) + index * 50 / max(open.count, 1))
                        do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                    }
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                }
                self.finish(step)
            }
        }

        private func finish(_ step: Step) {
            log("sounds: reading \(step) answers=\(answers.count)")
            guard !answers.isEmpty else { return fail("The camera did not answer. Try again.") }
            readings.append(answers)
            if let next = Step(rawValue: step.rawValue + 1) {
                phase = .asks(next)
                return
            }
            log("sounds: on>off \(CameraSoundSetting.differences(readings[0], readings[1]).joined(separator: " "))")
            log("sounds: off>on \(CameraSoundSetting.differences(readings[1], readings[2]).joined(separator: " "))")
            let found = CameraSoundSetting.candidates(on: readings[0], off: readings[1], onAgain: readings[2])
            log("sounds: candidates \(found.map { String(format: "%04X", $0.id) }.joined(separator: " "))")
            guard found.count == 1, let only = found.first else {
                return fail(found.isEmpty ? "The sound setting was not found. Nothing was changed."
                    : "Several settings changed at once. Nothing was changed.")
            }
            setting = only
            isOn = true
            if let data = try? JSONEncoder().encode(only) { UserDefaults.standard.set(data, forKey: Self.key) }
            readings = []
            phase = .idle
        }

        private func fail(_ text: String) {
            readings = []
            phase = .failed(text)
        }

        public func turn(on: Bool) {
            // Only a camera that just reported this setting with a known value is ever written to.
            guard let setting, isOn != nil, phase == .idle else { return refresh() }
            write(setting, on)
            work = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self else { return }
                self.refresh()
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                if self.isOn != on { self.phase = .failed("The camera did not take it. Switch the sounds on the camera.") }
                self.work = nil
            }
        }
    }

    /// SOUND in the app's settings: On and Off, or the short search for the setting.
    struct CameraSoundRow: View {
        let sounds: CameraSoundControl
        let enabled: Bool

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                switch sounds.phase {
                case .idle:
                    if sounds.setting != nil {
                        MonitorChoiceRow("SOUND", [true, false], selected: sounds.isOn, enabled: enabled,
                            title: { $0 ? "On" : "Off" }, select: { sounds.turn(on: $0) })
                    } else {
                        MonitorChoiceRow("SOUND", ["Set up"], selected: nil, enabled: enabled,
                            title: { $0 }, select: { _ in sounds.begin() })
                    }
                case .asks(let step):
                    text(step == .off ? "2 of 3. On the camera screen turn Sounds OFF, then tap Next."
                        : step == .on ? "1 of 3. On the camera screen turn Sounds ON, then tap Next."
                        : "3 of 3. On the camera screen turn Sounds ON again, then tap Next.")
                    MonitorChoiceRow("SOUND", ["Next", "Cancel"], selected: nil, enabled: enabled, title: { $0 }) {
                        if $0 == "Next" { sounds.proceed() } else { sounds.cancel() }
                    }
                case .reads(let step, let percent):
                    text("Step \(step.rawValue + 1) of 3: reading the camera, \(percent)%. Leave it alone.")
                    ProgressView(value: Double(percent), total: 100).tint(.white)
                case .failed(let reason):
                    text(reason)
                    MonitorChoiceRow("SOUND", ["OK"], selected: nil, enabled: true, title: { $0 }) { _ in sounds.cancel() }
                }
            }
            .onAppear { sounds.refresh() }
        }

        private func text(_ words: String) -> some View {
            Text(verbatim: words).font(MonitorTheme.font(12)).foregroundStyle(MonitorTheme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
#endif
