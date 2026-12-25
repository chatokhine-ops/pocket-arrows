import Observation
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
        defer {
            if mine == generation { request = nil }
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
        }
        let deadline = Date().addingTimeInterval(Self.patience)
        while Date() < deadline {
            try await Task.sleep(for: .milliseconds(500))
            guard isCurrent(), mine == generation else { throw CancellationError() }
            if DjiAppleWiFiJoiner.isCameraPathReady() { return }
        }
        throw JoinError.notJoined
    }
}

struct ManualCameraWiFiCard: View {
    @State private var wifi = ManualCameraWiFi.shared
    @State private var copied = false

    var body: some View {
        if let request = wifi.request {
            ZStack {
                Color.black.opacity(0.6).ignoresSafeArea()
                VStack(alignment: .leading, spacing: 14) {
                    Text(verbatim: "Подключите iPhone к Wi-Fi камеры").font(.headline)
                    Text(verbatim: "1. Скопируйте пароль.\n2. Откройте «Настройки», затем Wi-Fi.\n3. Выберите эту сеть, вставьте пароль.\n4. Вернитесь сюда.")
                        .font(.subheadline)
                    LabeledContent("Сеть", value: request.network)
                    LabeledContent("Пароль", value: request.password).textSelection(.enabled)
                    Button {
                        UIPasteboard.general.string = request.password
                        copied = true
                    } label: {
                        Text(verbatim: copied ? "Пароль скопирован" : "Скопировать пароль").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button { wifi.dismiss() } label: { Text(verbatim: "Скрыть").frame(maxWidth: .infinity) }
                }
                .padding(20)
                .frame(maxWidth: 380)
                .foregroundStyle(.white)
                .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 18))
                .padding(16)
            }
            .onChange(of: request) { _, _ in copied = false }
        }
    }
}
