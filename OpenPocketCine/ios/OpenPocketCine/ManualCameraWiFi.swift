import Observation
import OpenCineApple
import OpenCineCore
import OpenCineDJIApple
import SwiftUI
import UIKit

/// Camera Wi-Fi without Apple's Hotspot Configuration entitlement, so the app can be signed with a
/// free Apple ID. The app shows the network and password it read from the camera over Bluetooth,
/// the operator joins once in iOS Settings, and the connection continues by itself. iOS remembers
/// the network for later connections.
@MainActor @Observable final class ManualCameraWiFi {
    static let shared = ManualCameraWiFi()
    static let patience: TimeInterval = 300

    struct Request: Equatable { var network: String; var password: String }
    enum JoinError: LocalizedError {
        case notJoined
        var errorDescription: String? { "iPhone не подключился к Wi-Fi камеры. Нажмите «Подключить» ещё раз." }
    }

    private(set) var request: Request?
    @ObservationIgnored private var generation = 0

    var host: CameraHotspotHost {
        CameraHotspotHost(
            withAttempt: { current, body in
                try await body(.init(
                    apply: { try await ManualCameraWiFi.shared.join($0, isCurrent: current) },
                    remove: { _ in }))
            },
            remove: { _, _ in }, currentSSID: { nil }, configuredSSIDs: { [] })
    }

    func dismiss() { request = nil }

    // MARK: - Joining through Shortcuts

    /// A free Apple ID may not join networks itself. A shortcut of the operator's, named like the
    /// network and holding the "Join Wi-Fi" action of the free app Actions, may: iOS asks "Join?"
    /// once and the shortcut returns here. It runs by itself after it has worked once.
    private static func provenKey(_ network: String) -> String { "ManualCameraWiFi.shortcut.\(network)" }
    @ObservationIgnored private var shortcutAt: Date?
    @ObservationIgnored private var shortcutNetwork: String?

    func runShortcut(_ network: String) {
        var parts = URLComponents()
        parts.scheme = "shortcuts"
        parts.host = "x-callback-url"
        parts.path = "/run-shortcut"
        parts.queryItems = [.init(name: "name", value: network)]
            + ["x-success", "x-cancel", "x-error"].map { .init(name: $0, value: "mimono://wifi") }
        guard let url = parts.url else { return }
        shortcutAt = Date()
        shortcutNetwork = network
        ControlLiveLog.line("wifi: shortcut started")
        UIApplication.shared.open(url)
    }

    /// Never twice within a minute: a declined "Join?" must not come back at once.
    private func runProvenShortcut(_ network: String) {
        guard UserDefaults.standard.bool(forKey: Self.provenKey(network)),
            UIApplication.shared.applicationState == .active,
            shortcutAt.map({ Date().timeIntervalSince($0) > 60 }) ?? true else { return }
        runShortcut(network)
    }

    private func noteJoined(_ network: String) {
        guard let shortcutAt, shortcutNetwork == network, Date().timeIntervalSince(shortcutAt) < 60 else { return }
        UserDefaults.standard.set(true, forKey: Self.provenKey(network))
        self.shortcutAt = nil
        ControlLiveLog.line("wifi: joined by the shortcut")
    }

    private func join(_ configuration: CameraHotspotConfiguration, isCurrent: @escaping CameraNetworkIsCurrent)
        async throws {
        generation += 1
        let mine = generation
        if DjiAppleWiFiJoiner.isCameraPathReady() { return }
        // iOS may be rejoining a remembered camera network on its own: give it a moment.
        for _ in 0..<16 {
            try await Task.sleep(for: .milliseconds(250))
            if DjiAppleWiFiJoiner.isCameraPathReady() { return }
        }
        let network: String
        switch configuration.selection { case .ssid(let name), .prefix(let name): network = name }
        let password: String
        switch configuration.security {
        case .open: password = ""
        case .personal(let passphrase): password = passphrase
        }
        // Keeps the Bluetooth link running for a while as the operator visits Settings.
        var background = UIBackgroundTaskIdentifier.invalid
        background = UIApplication.shared.beginBackgroundTask {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
        request = Request(network: network, password: password)
        runProvenShortcut(network)
        defer {
            if mine == generation { request = nil }
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
        }
        let deadline = Date().addingTimeInterval(Self.patience)
        while Date() < deadline {
            try await Task.sleep(for: .milliseconds(500))
            guard isCurrent(), mine == generation else { throw CancellationError() }
            if DjiAppleWiFiJoiner.isCameraPathReady() {
                noteJoined(network)
                return
            }
        }
        throw JoinError.notJoined
    }
}

struct ManualCameraWiFiCard: View {
    @State private var wifi = ManualCameraWiFi.shared
    @State private var copied: String?

    var body: some View {
        if let request = wifi.request {
            ZStack {
                Color.black.opacity(0.6).ignoresSafeArea()
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: "Wi-Fi камеры").font(.headline)
                    LabeledContent("Сеть", value: request.network).textSelection(.enabled)
                    LabeledContent("Пароль", value: request.password).textSelection(.enabled)
                    Button { wifi.runShortcut(request.network) } label: {
                        Text(verbatim: "Подключить").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    HStack {
                        copyKey("сеть", request.network)
                        copyKey("пароль", request.password)
                    }
                    Text(verbatim: "«Подключить» запускает команду из приложения Shortcuts с именем этой сети. После первого раза она запускается сама.")
                        .font(.footnote).foregroundStyle(.white.opacity(0.7))
                    Button { wifi.dismiss() } label: { Text(verbatim: "Скрыть").frame(maxWidth: .infinity) }
                }
                .padding(20)
                .frame(maxWidth: 380)
                .foregroundStyle(.white)
                .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 18))
                .padding(16)
            }
            .onChange(of: request) { _, _ in copied = nil }
        }
    }

    private func copyKey(_ name: String, _ value: String) -> some View {
        Button {
            UIPasteboard.general.string = value
            copied = name
        } label: {
            Text(verbatim: copied == name ? "Скопировано" : "Копировать \(name)")
                .font(.subheadline).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
    }
}
