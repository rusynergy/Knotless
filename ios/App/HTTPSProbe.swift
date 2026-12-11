import Foundation
import LibXray

enum HTTPSProbe {
    struct Result: Decodable, Sendable {
        let success: Bool
        let delay: Int
    }

    private struct Reply: Decodable {
        struct Batch: Decodable { let results: [Result] }
        let success: Bool
        let data: Batch?
    }

    static func run(_ configurations: [String]) throws -> [Result] {
        let payload: [String: Any] = [
            "configs": configurations.map { ["xrayJson": $0, "outboundTag": "proxy"] },
            "timeout": 8,
            "url": "https://cp.cloudflare.com/generate_204"
        ]
        let request: [String: Any] = ["apiVersion": 3, "method": "pingBatch", "payload": payload]
        let bytes = try JSONSerialization.data(withJSONObject: request)
        var buffer = String(decoding: bytes, as: UTF8.self).utf8CString
        guard let response = buffer.withUnsafeMutableBufferPointer({ CGoInvoke($0.baseAddress) }) else {
            throw VPNError("Xray не ответил на запрос проверки.")
        }
        defer { CGoFree(response) }
        let reply = try JSONDecoder().decode(Reply.self, from: Data(String(cString: response).utf8))
        guard reply.success, let results = reply.data?.results else {
            throw VPNError("Xray не смог проверить серверы по HTTPS.")
        }
        return results
    }
}
