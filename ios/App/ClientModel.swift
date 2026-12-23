import Combine
import CryptoKit
import Foundation
import Network
import NetworkExtension

@MainActor
final class ClientModel: ObservableObject {
    @Published private(set) var data = ClientData()
    @Published private(set) var status = NEVPNStatus.disconnected
    @Published private(set) var busy = true
    @Published private(set) var ready = false
    @Published private(set) var defaultRules = ""
    @Published private(set) var diagnostics: [String] = []
    @Published private(set) var delays: [String: Int] = [:]
    @Published private(set) var httpsDelays: [String: Int] = [:]
    @Published private(set) var traffic: TunnelTraffic?
    @Published private(set) var rates: [TrafficRate] = []
    @Published var error: String?
    @Published var notice: String?

    @Published private(set) var health: String?
    @Published private(set) var tcpProgress: String?
    var probes: ProbeOptions { data.probes ?? ProbeOptions() }
    private var connectionEpoch = 0
    private var recoveries = 0
    private var lastRecovery: Date?
    private var stopBatch = false

    func clearLog() { diagnostics.removeAll() }

    func ruleCount(_ input: String) async throws -> Int {
        try await engine.call("ruleCount", [input])
    }

    func saveProbes(_ value: ProbeOptions) throws {
        guard ready, !busy else { throw VPNError("Дождитесь окончания операции.") }
        let url = try HTTPSRedirects.url(value.address)
        guard !(url.host ?? "").isEmpty, (200...299).contains(value.expected) else {
            throw VPNError("Проверьте адрес и код HTTP (200–299).")
        }
        var next = data
        next.probes = value
        next.probes?.address = url.absoluteString
        try store(next)
        health = nil
        connectionEpoch += 1
        recoveries = 0
        httpsDelays.removeAll()
    }

    private let engine = ConfigurationEngine()
    private let vpn = VPNController()
    private let account = "client-library-v1"
    var selectedServer: ServerEntry? { data.servers.first { $0.id == data.selectedServer } }
    var connected: Bool { status == .connected || status == .reasserting }
    var idle: Bool { status == .disconnected || status == .invalid }

    func load() async {
        if ready { status = vpn.status; return }
        busy = true
        defer { busy = false }
        do {
            defaultRules = try await engine.call("defaultRules")
            #if DEBUG && targetEnvironment(simulator)
            if UserDefaults.standard.string(forKey: "captureScreen") != nil {
                let links = ["office", "home", "lab"].map {
                    "vless://11111111-2222-4333-8444-555555555555@\($0).example.com:443?security=tls&type=tcp#\($0)"
                }
                let batch: LinkBatch = try await engine.call("parseLinks", [links.joined(separator: "\n")])
                data.servers = batch.links
                for (i, title) in ["Офис", "Дом", "Лаборатория"].enumerated() { data.servers[i].name = title }
                data.selectedServer = data.servers.first?.id
                data.routes = [
                    RouteProfile(name: "Рабочая сеть", source: "default: direct\n\ndomain(domain:example.com) -> proxy\nip(geoip:private) -> direct\nnetwork(udp) && port(443) -> block"),
                    RouteProfile(name: "Домашняя сеть", source: defaultRules)
                ]
                data.selectedRoute = data.routes.first?.id
                ready = true
                return
            }
            #endif
            if let stored = try Profile.read(ClientData.self, account: account) {
                data = stored
            } else if let legacy = try Profile.load() {
                let batch: LinkBatch = try await engine.call("parseLinks", [legacy.link])
                var migrated = data
                migrated.servers = batch.links
                migrated.selectedServer = batch.links.first?.id
                if legacy.rules != defaultRules {
                    let route = RouteProfile(name: "Мои правила", source: legacy.rules)
                    migrated.routes = [route]
                    migrated.selectedRoute = route.id
                }
                try store(migrated)
            } else {
                try store(data)
            }
            try await vpn.load()
            status = vpn.status
            ready = true
        } catch { self.error = error.localizedDescription }
    }

    func observeStatus() async {
        for await _ in NotificationCenter.default.notifications(named: .NEVPNStatusDidChange) {
            if status != vpn.status {
                connectionEpoch += 1
                health = nil
            }
            status = vpn.status
        }
    }

    func watchTraffic() async {
        var previous: (traffic: TunnelTraffic, time: Date)?
        while !Task.isCancelled {
            if let next = try? await vpn.traffic() {
                let now = Date()
                if let previous, next.downloaded >= previous.traffic.downloaded, next.uploaded >= previous.traffic.uploaded {
                    let elapsed = now.timeIntervalSince(previous.time)
                    if elapsed > 0 {
                        rates.append(TrafficRate(time: now,
                                                down: Double(next.downloaded - previous.traffic.downloaded) / elapsed,
                                                up: Double(next.uploaded - previous.traffic.uploaded) / elapsed))
                        if rates.count > 60 { rates.removeFirst() }
                    }
                } else { rates = [] }
                previous = (next, now)
                traffic = next
            } else if traffic != nil {
                previous = nil
                traffic = nil
                rates = []
            }
            do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
        }
    }

    func watchSubscriptions() async {
        await load()
        while !Task.isCancelled {
            if ready && !busy {
                for sub in data.subscriptions where sub.automatic {
                    guard !Task.isCancelled else { return }
                    let interval = sub.error == nil ? Double(sub.interval) * 3600 : 3600
                    if Date().timeIntervalSince(sub.attempted ?? .distantPast) >= interval {
                        await updateSubscription(sub, silent: true)
                    }
                }
            }
            do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
        }
    }

    private func store(_ next: ClientData) throws {
        try Profile.write(next, account: account)
        data = next
    }

    private func operation(_ action: () async throws -> Void, silent: Bool = false) async {
        guard ready, !busy else { return }
        busy = true
        defer { busy = false; status = vpn.status }
        do { try await action() }
        catch {
            if !silent { self.error = error.localizedDescription }
            log(error.localizedDescription)
        }
    }

    private func log(_ line: String) {
        diagnostics.insert(Date.now.formatted(date: .omitted, time: .standard) + "  " + line, at: 0)
        if diagnostics.count > 100 { diagnostics.removeLast() }
    }

    func importLinks(_ input: String) async {
        await operation {
            let batch: LinkBatch = try await engine.call("parseLinks", [input])
            var next = data
            let existing = Set(next.servers.filter { $0.subscriptionID == nil }.map(\.identity))
            let added = batch.links.filter { !existing.contains($0.identity) }
            next.servers.append(contentsOf: added)
            if next.selectedServer == nil { next.selectedServer = added.first?.id }
            try store(next)
            notice = "Добавлено: \(added.count). Пропущено: \(batch.skipped + batch.links.count - added.count)."
        }
    }

    func selectServer(_ server: ServerEntry) async {
        await operation {
            var next = data
            next.selectedServer = server.id
            try await apply(next)
        }
    }

    func renameServer(_ server: ServerEntry, name: String) async {
        await operation {
            var next = data
            guard let index = next.servers.firstIndex(where: { $0.id == server.id }) else { return }
            next.servers[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !next.servers[index].name.isEmpty else { throw VPNError("Введите имя сервера.") }
            try store(next)
        }
    }

    func deleteServer(_ server: ServerEntry) async {
        await operation {
            var next = data
            next.servers.removeAll { $0.id == server.id }
            try await saveAfterRemovingItems(next)
        }
    }

    func saveRoute(_ route: RouteProfile) async {
        await operation {
            let _: Bool = try await engine.call("validateRules", [route.source])
            var next = data
            if let index = next.routes.firstIndex(where: { $0.id == route.id }) { next.routes[index] = route }
            else { next.routes.append(route) }
            try await apply(next)
        }
    }

    func selectRoute(_ id: String?) async {
        await operation {
            var next = data
            next.selectedRoute = id
            try await apply(next)
        }
    }

    func deleteRoute(_ route: RouteProfile) async {
        await operation {
            var next = data
            next.routes.removeAll { $0.id == route.id }
            if next.selectedRoute == route.id { next.selectedRoute = nil }
            try await apply(next)
        }
    }

    func routeText(_ urlString: String) async throws -> String {
        let url = try HTTPSRedirects.url(urlString)
        let (source, _) = try await HTTPSRedirects.download(URLRequest(url: url))
        let _: Bool = try await engine.call("validateRules", [source])
        return source
    }

    func saveNetworkOptions(dns: DNSOptions, fragment: FragmentOptions) async {
        await operation {
            let _: Bool = try await engine.call("validateFragment", [engine.argument(fragment)])
            var next = data
            next.dns = dns
            next.fragment = fragment
            if next.selectedServer == nil {
                let sample = "vless://11111111-2222-4333-8444-555555555555@example.com:443?security=tls"
                let _: Profile = try await engine.call("makeProfile", [sample, defaultRules, engine.argument(dns), engine.argument(fragment)])
            }
            try await apply(next)
        }
    }

    func selectTheme(_ theme: String) async {
        await operation {
            var next = data
            next.theme = theme
            try store(next)
        }
    }

    func clearLocalData() async {
        await operation {
            if !idle {
                vpn.stop()
                try await vpn.waitForDisconnection()
            }
            try await vpn.removeConfiguration()
            try Profile.removeActiveProfile()
            try store(ClientData())
            health = nil
            connectionEpoch += 1
            recoveries = 0
            delays = [:]
            httpsDelays = [:]
            traffic = nil
            rates = []
            diagnostics = []
        }
    }

    func updateSubscription(_ subscription: Subscription, silent: Bool = false) async {
        await operation({
            var sub = subscription
            sub.attempted = Date()
            do {
                let url = try HTTPSRedirects.url(sub.url)
                var request = URLRequest(url: url)
                if sub.sendHardwareID {
                    let digest = SHA256.hash(data: Data(("Knotless iOS:" + data.hardwareID.uuidString).utf8))
                    request.setValue(digest.map { String(format: "%02x", $0) }.joined(), forHTTPHeaderField: "x-hwid")
                    request.setValue("iOS", forHTTPHeaderField: "x-device-os")
                    request.setValue("iPhone", forHTTPHeaderField: "x-device-model")
                }
                let (response, headers) = try await HTTPSRedirects.download(request)
                let batch: LinkBatch = try await engine.call("parseLinks", [subscriptionText(response)])
                var next = data
                next.servers.removeAll { $0.subscriptionID == sub.id }
                next.servers += batch.links.map {
                    var server = $0
                    server.subscriptionID = sub.id
                    return server
                }
                next.routes.removeAll { $0.id == sub.routeID }
                if let header = headers.value(forHTTPHeaderField: "routing"), !header.isEmpty {
                    let route: RouteProfile = try await engine.call("happProfile", [header, sub.routeID, sub.name])
                    next.routes.append(route)
                }
                if next.selectedRoute == sub.routeID && !next.routes.contains(where: { $0.id == sub.routeID }) {
                    next.selectedRoute = nil
                }
                sub.updated = Date()
                sub.error = nil
                setSubscription(sub, in: &next)
                try await saveAfterRemovingItems(next)
                if !silent && batch.skipped > 0 { notice = "Пропущено неподдерживаемых записей: \(batch.skipped)." }
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                var next = data
                var failed = next.subscriptions.first { $0.id == sub.id } ?? sub
                failed.attempted = sub.attempted
                failed.error = (error as? VPNError)?.localizedDescription ?? "Не удалось обновить подписку."
                setSubscription(failed, in: &next)
                try store(next)
                throw VPNError(failed.error ?? "Не удалось обновить подписку.")
            }
        }, silent: silent)
    }

    func deleteSubscription(_ subscription: Subscription) async {
        await operation {
            var next = data
            next.subscriptions.removeAll { $0.id == subscription.id }
            next.servers.removeAll { $0.subscriptionID == subscription.id }
            next.routes.removeAll { $0.id == subscription.routeID }
            if next.selectedRoute == subscription.routeID { next.selectedRoute = nil }
            try await saveAfterRemovingItems(next)
        }
    }

    private func setSubscription(_ subscription: Subscription, in next: inout ClientData) {
        if let index = next.subscriptions.firstIndex(where: { $0.id == subscription.id }) {
            next.subscriptions[index] = subscription
        } else { next.subscriptions.append(subscription) }
    }

    private func subscriptionText(_ response: String) -> String {
        let text = response.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.localizedCaseInsensitiveContains("vless://") { return text }
        var encoded = text.components(separatedBy: .whitespacesAndNewlines).joined()
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        guard let bytes = Data(base64Encoded: encoded), let decoded = String(data: bytes, encoding: .utf8) else { return text }
        return decoded
    }

    private func saveAfterRemovingItems(_ draft: ClientData) async throws {
        var next = draft
        if !next.servers.contains(where: { $0.id == next.selectedServer }) { next.selectedServer = next.servers.first?.id }
        if next.selectedServer == nil && connected {
            vpn.stop()
            try await vpn.waitForDisconnection()
        }
        try await apply(next)
    }

    func toggleVPN() async {
        await operation {
            health = nil
            recoveries = 0
            connectionEpoch += 1
            if !idle {
                vpn.stop()
                try await vpn.waitForDisconnection()
                log("VPN отключён")
            } else {
                guard let profile = try await profile(for: data) else { throw VPNError("Сначала выберите сервер.") }
                try await vpn.start(profile)
                status = vpn.status
                try await vpn.waitForConnection()
                log("VPN подключён")
            }
        }
    }

    private func profile(for draft: ClientData) async throws -> Profile? {
        guard let server = draft.servers.first(where: { $0.id == draft.selectedServer }) else { return nil }
        return try await engine.call("makeProfile", [server.link, draft.routeSource(defaultRules: defaultRules),
                                                     engine.argument(draft.dns), engine.argument(draft.fragment)])
    }

    private func apply(_ next: ClientData) async throws {
        let candidate = try await profile(for: next)
        guard connected, let candidate, let previous = try Profile.load(),
              candidate.configuration != previous.configuration else { try store(next); return }
        vpn.stop()
        try await vpn.waitForDisconnection()
        do {
            try await vpn.start(candidate)
            status = vpn.status
            try await vpn.waitForConnection()
            try store(next)
            log("VPN переподключён с новыми настройками")
        } catch {
            vpn.stop()
            do {
                try await vpn.waitForDisconnection()
                try await vpn.start(previous)
                try await vpn.waitForConnection()
                log("Предыдущее подключение восстановлено")
            } catch { log("Не удалось восстановить предыдущее подключение") }
            throw error
        }
    }

    func testTCP(_ server: ServerEntry) async {
        await operation {
            delays.removeValue(forKey: server.id)
            delays[server.id] = try await tcpTime(server)
        }
    }

    func cancelTCP() { stopBatch = true }

    func testAllTCP(_ servers: [ServerEntry]) async {
        await operation {
            stopBatch = false
            defer { tcpProgress = nil }
            var success = 0
            var tested = 0
            let originalStatus = vpn.status
            for server in servers {
                guard !stopBatch, vpn.status == originalStatus, canTestTCP else { break }
                tcpProgress = "TCP · \(tested + 1) из \(servers.count)"
                delays.removeValue(forKey: server.id)
                if let delay = try? await tcpTime(server) {
                    delays[server.id] = delay
                    success += 1
                }
                tested += 1
            }
            let result = "TCP · проверено: \(tested) из \(servers.count), успешно: \(success)"
            log(result)
            notice = result
        }
    }

    var canTestTCP: Bool { idle || status == .connected }

    private func tcpTime(_ server: ServerEntry) async throws -> Int {
        let probe = TCPProbe(host: server.host, port: server.port)
        let before = vpn.status
        let result: Int?
        switch before {
        case .connected: result = try await vpn.directTCP(probe)
        case .invalid, .disconnected: result = await probe.run()
        default: throw VPNError("Дождитесь смены состояния VPN.")
        }
        guard before == vpn.status, let result else {
            throw VPNError("Не удалось измерить TCP-соединение.")
        }
        return result
    }

    func testHTTPS(_ servers: [ServerEntry]) async {
        await operation {
            guard !servers.isEmpty else { return }
            let fragment = try engine.argument(data.fragment)
            var failures = 0
            for start in stride(from: 0, to: servers.count, by: 5) {
                let batch = servers[start..<min(start + 5, servers.count)]
                var configs: [String] = []
                for server in batch {
                    let config: String = try await engine.call("probeConfig", [server.link, fragment])
                    configs.append(config)
                    httpsDelays.removeValue(forKey: server.id)
                }
                let target = probes.address
                let prepared = configs
                let results = try await Task.detached(priority: .utility) { try HTTPSProbe.run(prepared, url: target) }.value
                guard results.count == batch.count else { throw VPNError("Не удалось получить результаты проверки HTTPS.") }
                for (server, result) in zip(batch, results) {
                    if result.success { httpsDelays[server.id] = result.delay }
                    else { failures += 1 }
                }
            }
            log("HTTPS · успешно: \(servers.count - failures), ошибок: \(failures)")
            if failures > 0 { notice = "Проверка HTTPS: \(servers.count - failures) из \(servers.count) серверов ответили." }
        }
    }

    private func probeSystem(_ options: ProbeOptions) async throws {
        var request = URLRequest(url: try HTTPSRedirects.url(options.address))
        request.timeoutInterval = 8
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 10
        let session = URLSession(configuration: config, delegate: HTTPSRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw VPNError("Нет ответа HTTP.") }
        guard http.statusCode == options.expected else {
            throw VPNError("Получен HTTP \(http.statusCode), ожидался \(options.expected).")
        }
    }

    func watchHealth() async {
        var failures = 0
        var epoch = connectionEpoch
        while !Task.isCancelled {
            do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { return }
            if epoch != connectionEpoch { failures = 0; epoch = connectionEpoch }
            guard ready, !busy, probes.monitoring, vpn.status == .connected else {
                failures = 0
                continue
            }
            let options = probes
            do {
                try await probeSystem(options)
                guard !Task.isCancelled, epoch == connectionEpoch, vpn.status == .connected else { continue }
                if failures > 0 { log("Проверка соединения снова проходит") }
                failures = 0
                recoveries = 0
                health = "HTTPS · HTTP \(options.expected)"
            } catch {
                guard !Task.isCancelled, !busy, epoch == connectionEpoch, vpn.status == .connected else { continue }
                if failures == 0 { log("Ошибка проверки HTTPS: " + error.localizedDescription) }
                health = "Не удалось проверить HTTPS"
                guard let issue = error as? URLError,
                      [.timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed].contains(issue.code)
                else { failures = 0; continue }
                failures += 1
                guard options.recovery, failures >= 2, recoveries < 3,
                      Date().timeIntervalSince(lastRecovery ?? .distantPast) >= 60 else { continue }
                failures = 0
                recoveries += 1
                lastRecovery = Date()
                // Complete the restart even if the foreground monitor is cancelled.
                await Task { await self.recoverTunnel(epoch) }.value
            }
        }
    }

    private func recoverTunnel(_ epoch: Int) async {
        await operation {
            guard epoch == connectionEpoch, vpn.status == .connected, probes.recovery,
                  let profile = try Profile.load() else { return }
            log("Переподключение VPN после ошибок сети · \(recoveries)/3")
            vpn.stop()
            try await vpn.waitForDisconnection()
            try await vpn.start(profile)
            try await vpn.waitForConnection()
            log("VPN переподключён")
        }
    }

    func checkConnection() async {
        await operation {
            guard connected else { throw VPNError("Сначала подключите VPN.") }
            try await probeSystem(probes)
            notice = "HTTPS-запрос через системный маршрут выполнен."
            log("Проверка HTTPS завершена")
        }
    }
}

struct TrafficRate {
    let time: Date
    let down: Double
    let up: Double
}
