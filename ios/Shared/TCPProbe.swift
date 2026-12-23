import Foundation
import Network

// An app-to-provider message contains only the destination, never the VLESS credentials.
struct TCPProbe: Codable {
    let host: String
    let port: Int

    func run() async -> Int? {
        guard !host.isEmpty, host.utf8.count <= 255, let raw = UInt16(exactly: port),
              raw > 0, let endpoint = NWEndpoint.Port(rawValue: raw) else { return nil }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: endpoint, using: .tcp)
        let queue = DispatchQueue(label: "app.knotless.tcp-probe")
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                let start = DispatchTime.now()
                connection.stateUpdateHandler = { state in
                    let result: Int?
                    switch state {
                    case .ready:
                        result = max(1, Int((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000))
                    case .failed, .cancelled: result = nil
                    default: return
                    }
                    guard connection.stateUpdateHandler != nil else { return }
                    connection.stateUpdateHandler = nil
                    connection.cancel()
                    continuation.resume(returning: result)
                }
                connection.start(queue: queue)
                queue.asyncAfter(deadline: .now() + 6) { connection.cancel() }
            }
        }, onCancel: { connection.cancel() })
    }
}
