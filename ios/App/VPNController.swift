import Foundation
import NetworkExtension

@MainActor
final class VPNController {
    private var manager: NETunnelProviderManager?
    private var tunnelBundleID: String { (Bundle.main.bundleIdentifier ?? "") + ".tunnel" }
    var status: NEVPNStatus { manager?.connection.status ?? .disconnected }

    func load() async throws {
        manager = try await NETunnelProviderManager.loadAllFromPreferences().first {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == tunnelBundleID
        }
    }

    func start(_ profile: Profile) async throws {
        guard profile.configuration.utf8.count <= 512 * 1024 else { throw VPNError("Конфигурация VPN слишком большая.") }
        try await load()
        guard status == .disconnected || status == .invalid else { throw VPNError("Сначала отключите VPN.") }
        let tunnel = manager ?? NETunnelProviderManager()
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = tunnelBundleID
        proto.serverAddress = profile.host
        tunnel.protocolConfiguration = proto
        tunnel.localizedDescription = "Knotless"
        tunnel.isEnabled = true
        try await tunnel.saveToPreferences()
        try await tunnel.loadFromPreferences()
        try profile.save()
        manager = tunnel
        try tunnel.connection.startVPNTunnel()
    }

    func stop() { manager?.connection.stopVPNTunnel() }

    func removeConfiguration() async throws {
        try await load()
        try await manager?.removeFromPreferences()
        manager = nil
    }

    func directTCP(_ probe: TCPProbe) async throws -> Int? {
        guard status == .connected, let session = manager?.connection as? NETunnelProviderSession else { return nil }
        let request = try JSONEncoder().encode(probe)
        let reply: Data? = try await withCheckedThrowingContinuation { continuation in
            do {
                try session.sendProviderMessage(request) { continuation.resume(returning: $0) }
            } catch { continuation.resume(throwing: error) }
        }
        guard let reply else { return nil }
        return try JSONDecoder().decode(Int.self, from: reply)
    }

    func traffic() async throws -> TunnelTraffic? {
        guard status == .connected, let session = manager?.connection as? NETunnelProviderSession else { return nil }
        let reply: Data? = try await withCheckedThrowingContinuation { continuation in
            do {
                try session.sendProviderMessage(Data("traffic".utf8)) { continuation.resume(returning: $0) }
            } catch { continuation.resume(throwing: error) }
        }
        guard let reply else { return nil }
        return try JSONDecoder().decode(TunnelTraffic.self, from: reply)
    }

    func waitForConnection() async throws {
        for attempt in 0..<120 {
            if status == .connected { return }
            if attempt >= 5 && (status == .disconnected || status == .invalid) {
                throw VPNError("Не удалось запустить VPN. Проверьте сервер и маршрутизацию.")
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        throw VPNError("Превышено время подключения VPN.")
    }

    func waitForDisconnection() async throws {
        for _ in 0..<80 {
            if status == .disconnected || status == .invalid { return }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        throw VPNError("Не удалось дождаться отключения VPN.")
    }
}
