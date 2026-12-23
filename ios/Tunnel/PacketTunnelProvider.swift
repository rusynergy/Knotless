import Foundation
import LibXray
import NetworkExtension

final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let queue = DispatchQueue(label: "app.knotless.tunnel")
    private var bridge: PacketBridge?
    private var pendingStart: ((Error?) -> Void)?
    private var coreRunning = false

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        queue.async {
            guard self.bridge == nil, self.pendingStart == nil else {
                completionHandler(VPNError("Туннель уже запущен."))
                return
            }
            self.pendingStart = completionHandler
            do {
                guard let profile = try Profile.load() else {
                    throw VPNError("Сначала добавьте сервер в Knotless.")
                }
                let bridge = try PacketBridge(flow: self.packetFlow, queue: self.queue)
                self.bridge = bridge
                let configuration = try self.configuration(profile, fd: bridge.coreFD)
                self.setTunnelNetworkSettings(self.networkSettings(host: profile.host)) { error in
                    self.queue.async {
                        guard self.bridge === bridge else { return }
                        do {
                            if let error { throw error }
                            try self.callCore("runXray", payload: ["xrayJson": configuration])
                            self.coreRunning = true
                            bridge.start { [weak self] in
                                let error = VPNError("Связь с ядром Xray прервана.")
                                self?.releaseResources()
                                self?.cancelTunnelWithError(error)
                            }
                            self.finishStart(nil)
                        } catch {
                            self.releaseResources()
                            self.finishStart(error)
                        }
                    }
                }
            } catch {
                self.releaseResources()
                self.finishStart(error)
            }
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        queue.async {
            self.releaseResources()
            self.finishStart(VPNError("Подключение отменено."))
            completionHandler()
        }
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        queue.async {
            if self.coreRunning, messageData.count <= 1024,
               let probe = try? JSONDecoder().decode(TCPProbe.self, from: messageData) {
                // Outbound connections created by this provider use the underlying network.
                Task {
                    guard let delay = await probe.run() else { completionHandler?(nil); return }
                    completionHandler?(try? JSONEncoder().encode(delay))
                }
                return
            }
            guard messageData == Data("traffic".utf8), let bridge = self.bridge else {
                completionHandler?(nil)
                return
            }
            completionHandler?(try? JSONEncoder().encode(TunnelTraffic(downloaded: bridge.downloaded, uploaded: bridge.uploaded)))
        }
    }

    private func finishStart(_ error: Error?) {
        let completion = pendingStart
        pendingStart = nil
        completion?(error)
    }

    private func releaseResources() {
        if coreRunning {
            try? callCore("stopXray")
            coreRunning = false
        }
        bridge?.stop()
        bridge = nil
    }

    private func networkSettings(host: String) -> NEPacketTunnelNetworkSettings {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: host)
        let ipv4 = NEIPv4Settings(addresses: ["172.31.255.1"], subnetMasks: ["255.255.255.252"])
        ipv4.includedRoutes = [.default()]
        settings.ipv4Settings = ipv4
        let ipv6 = NEIPv6Settings(addresses: ["fdfe:dcba:9876::1"], networkPrefixLengths: [126])
        ipv6.includedRoutes = [.default()]
        settings.ipv6Settings = ipv6
        let dns = NEDNSSettings(servers: [Profile.dnsAddress])
        dns.matchDomains = [""]
        settings.dnsSettings = dns
        settings.mtu = NSNumber(value: Profile.mtu)
        return settings
    }

    private func configuration(_ profile: Profile, fd: Int32) throws -> String {
        guard var config = try JSONSerialization.jsonObject(with: Data(profile.configuration.utf8)) as? [String: Any],
              let geo = Bundle.main.resourceURL?.appendingPathComponent("Geo") else {
            throw VPNError("Конфигурация Xray повреждена.")
        }
        // The system VPN switch may start a profile saved by an older app
        // before the user has opened the new version.
        if var outbounds = config["outbounds"] as? [[String: Any]] {
            for i in outbounds.indices where outbounds[i]["protocol"] as? String == "vless" {
                guard let settings = outbounds[i]["settings"] as? [String: Any],
                      let targets = settings["vnext"] as? [[String: Any]] else { continue }
                guard targets.count == 1, let address = targets[0]["address"] as? String,
                      let port = targets[0]["port"] as? Int,
                      let users = targets[0]["users"] as? [[String: Any]], users.count == 1 else {
                    throw VPNError("Откройте Knotless и выберите сервер заново.")
                }
                var flat = users[0]
                flat["address"] = address
                flat["port"] = port
                outbounds[i]["settings"] = flat
            }
            config["outbounds"] = outbounds
        }
        config["env"] = ["xray.tun.fd": String(fd), "xray.location.asset": geo.path]
        config["inbounds"] = [[
            "tag": "knotless-tun", "protocol": "tun", "port": 0,
            "settings": ["name": "Knotless", "mtu": Profile.mtu],
            "sniffing": ["enabled": true, "destOverride": ["http", "tls", "quic"], "routeOnly": true]
        ]]
        return String(decoding: try JSONSerialization.data(withJSONObject: config), as: UTF8.self)
    }

    private func callCore(_ method: String, payload: [String: String] = [:]) throws {
        let request: [String: Any] = ["apiVersion": 3, "method": method, "payload": payload]
        let bytes = try JSONSerialization.data(withJSONObject: request)
        var buffer = String(decoding: bytes, as: UTF8.self).utf8CString
        guard let response = buffer.withUnsafeMutableBufferPointer({ CGoInvoke($0.baseAddress) }) else {
            throw VPNError("Xray не ответил.")
        }
        defer { CGoFree(response) }
        struct Reply: Decodable { let success: Bool }
        let reply = try JSONDecoder().decode(Reply.self, from: Data(String(cString: response).utf8))
        // Core errors can include the server address or an imported rule.
        guard reply.success else { throw VPNError("Xray не смог запустить туннель. Проверьте конфигурацию сервера и правила.") }
    }
}
