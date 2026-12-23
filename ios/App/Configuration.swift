import Foundation
import WebKit

struct ServerEntry: Codable, Identifiable {
    let link: String
    var name: String
    let host: String
    let port: Int
    let transport: String
    let security: String
    let identity: String
    var subscriptionID: UUID?

    var id: String { (subscriptionID?.uuidString ?? "manual") + ":" + identity }
    var endpoint: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }
}

struct LinkBatch: Decodable {
    let links: [ServerEntry]
    let skipped: Int
}

struct RouteProfile: Codable, Identifiable {
    var id = UUID().uuidString
    var name: String
    var source: String
}

struct Subscription: Codable, Identifiable {
    var id = UUID()
    var name = ""
    var url = ""
    var sendHardwareID = false
    var automatic = true
    var interval = 24
    var updated: Date?
    var attempted: Date?
    var error: String?

    var routeID: String { "subscription:" + id.uuidString }
}

struct DNSOptions: Codable {
    var transport = "tcp"
    var address = "9.9.9.9"
    var dohUrl = "https://dns.quad9.net/dns-query"
    var ipv6 = false
}

struct FragmentOptions: Codable {
    var enabled = false
    var packets = "tlshello"
    var length = "100-200"
    var delay = "1-3"
}

struct ProbeOptions: Codable, Equatable {
    var address = "https://cp.cloudflare.com/generate_204"
    var expected = 204
    var monitoring = false
    var recovery = false
}

struct ClientData: Codable {
    var probes: ProbeOptions?
    var servers: [ServerEntry] = []
    var subscriptions: [Subscription] = []
    var routes: [RouteProfile] = []
    var selectedServer: String?
    var selectedRoute: String?
    var dns = DNSOptions()
    var fragment = FragmentOptions()
    var theme = "system"
    var hardwareID = UUID()

    func routeSource(defaultRules: String) -> String {
        routes.first { $0.id == selectedRoute }?.source ?? defaultRules
    }
}

@MainActor
final class ConfigurationEngine: NSObject, WKNavigationDelegate {
    private let web: WKWebView
    private var page: URL?
    private var loaded = false
    private var loadError: Error?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
        page = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Web")
        if let page {
            web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.request.url == page ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadError = error
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadError = error
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loaded = false
        loadError = nil
        webView.reload()
    }

    func call<Result: Decodable>(_ method: String, _ arguments: [Any] = []) async throws -> Result {
        for _ in 0..<100 {
            if loaded || loadError != nil || page == nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard loaded else { throw VPNError("Не удалось загрузить обработчик конфигурации.") }
        let value = try await web.callAsyncJavaScript(
            """
            try {
                return JSON.stringify({ value: globalThis.knotless[method](...args) });
            } catch (error) {
                return JSON.stringify({ error: error.message });
            }
            """, arguments: ["method": method, "args": arguments], in: nil, contentWorld: .page
        )
        guard let json = value as? String else { throw VPNError("Не удалось обработать конфигурацию.") }
        let result = try JSONDecoder().decode(EngineReply<Result>.self, from: Data(json.utf8))
        guard let value = result.value else { throw VPNError(result.error ?? "Некорректная конфигурация.") }
        return value
    }

    func argument<Value: Encodable>(_ value: Value) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }
}

private struct EngineReply<Value: Decodable>: Decodable {
    let value: Value?
    let error: String?
}

final class HTTPSRedirects: NSObject, URLSessionTaskDelegate {
    static func url(_ input: String) throws -> URL {
        guard let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.host != nil, url.user == nil,
              url.password == nil, url.fragment == nil else {
            throw VPNError("Введите HTTPS URL без имени пользователя, пароля и фрагмента.")
        }
        return url
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, (try? Self.url(url.absoluteString)) != nil else {
            completionHandler(nil)
            return
        }
        var redirected = request
        if task.originalRequest?.url?.host?.lowercased() != url.host?.lowercased() ||
            (task.originalRequest?.url?.port ?? 443) != (url.port ?? 443) {
            redirected.setValue(nil, forHTTPHeaderField: "x-hwid")
            redirected.setValue(nil, forHTTPHeaderField: "x-device-os")
            redirected.setValue(nil, forHTTPHeaderField: "x-device-model")
        }
        completionHandler(redirected)
    }

    static func download(_ request: URLRequest) async throws -> (String, HTTPURLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 25
        let session = URLSession(configuration: configuration, delegate: HTTPSRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, result) = try await session.bytes(for: request)
        guard let response = result as? HTTPURLResponse else { throw VPNError("Некорректный ответ сервера.") }
        if response.value(forHTTPHeaderField: "x-hwid-not-supported") != nil {
            throw VPNError("Проверьте настройку отправки идентификатора устройства в подписке.")
        }
        guard (200..<300).contains(response.statusCode) else { throw VPNError("Сервер вернул HTTP \(response.statusCode).") }
        let limit = 1024 * 1024
        guard response.expectedContentLength <= limit else { throw VPNError("Ответ сервера превышает 1 МБ.") }
        var body = Data()
        for try await byte in bytes {
            guard body.count < limit else { throw VPNError("Ответ сервера превышает 1 МБ.") }
            body.append(byte)
        }
        guard let content = String(data: body, encoding: .utf8) else { throw VPNError("Ответ сервера должен быть в UTF-8.") }
        return (content, response)
    }
}
