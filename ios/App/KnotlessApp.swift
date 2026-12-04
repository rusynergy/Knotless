import NetworkExtension
import SwiftUI
import WebKit

@main
struct KnotlessApp: App {
    var body: some Scene {
        WindowGroup {
            AppWebView()
        }
    }
}

struct AppWebView: UIViewRepresentable {
    func makeCoordinator() -> VPNController { VPNController() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "vpn")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        context.coordinator.page = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Web")
        if let page = context.coordinator.page {
            view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: VPNController) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "vpn", contentWorld: .page)
    }
}

@MainActor
final class VPNController: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    var page: URL?
    private var manager: NETunnelProviderManager?
    private var changing = false
    private var tunnelBundleID: String { (Bundle.main.bundleIdentifier ?? "") + ".tunnel" }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(navigationAction.request.url == page ? .allow : .cancel)
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, message.frameInfo.request.url == page,
              let body = message.body as? [String: Any], let action = body["action"] as? String else {
            replyHandler(nil, "Запрос VPN отклонён.")
            return
        }
        Task {
            do { replyHandler(try await handle(action, body: body), nil) }
            catch { replyHandler(nil, error.localizedDescription) }
        }
    }

    private func handle(_ action: String, body: [String: Any]) async throws -> Any {
        switch action {
        case "load":
            manager = try await findManager()
            let profile = try Profile.load()
            return ["status": status, "link": profile?.link ?? "", "rules": profile.map { $0.rules as Any } ?? NSNull()]
        case "status":
            return status
        case "stop":
            guard !changing else { throw VPNError("Подождите завершения настройки VPN.") }
            manager?.connection.stopVPNTunnel()
            return "disconnecting"
        case "connect":
            try await connect(body)
            return "connecting"
        default:
            throw VPNError("Неизвестная команда VPN.")
        }
    }

    private var status: String {
        switch manager?.connection.status {
        case .connected: return "connected"
        case .connecting, .reasserting: return "connecting"
        case .disconnecting: return "disconnecting"
        default: return "disconnected"
        }
    }

    private func findManager() async throws -> NETunnelProviderManager? {
        try await NETunnelProviderManager.loadAllFromPreferences().first {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == tunnelBundleID
        }
    }

    private func connect(_ body: [String: Any]) async throws {
        guard !changing, status == "disconnected" else { throw VPNError("Сначала отключите VPN.") }
        guard let link = body["link"] as? String, let rules = body["rules"] as? String,
              let host = body["host"] as? String, let config = body["configuration"] as? String,
              !host.isEmpty, config.utf8.count <= 512 * 1024 else {
            throw VPNError("Некорректный профиль VPN.")
        }
        changing = true
        defer { changing = false }
        let tunnel = try await findManager() ?? NETunnelProviderManager()
        guard tunnel.connection.status == .disconnected || tunnel.connection.status == .invalid else {
            throw VPNError("Сначала отключите VPN.")
        }
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = tunnelBundleID
        proto.serverAddress = host
        tunnel.protocolConfiguration = proto
        tunnel.localizedDescription = "Knotless"
        tunnel.isEnabled = true
        try await tunnel.saveToPreferences()
        try await tunnel.loadFromPreferences()
        try Profile(link: link, rules: rules, host: host, configuration: config).save()
        manager = tunnel
        try tunnel.connection.startVPNTunnel()
    }
}
