import Darwin
import Foundation
import NetworkExtension

// Each datagram carries one packet with the four-byte Darwin utun header.
// Only NetworkExtension reads and writes the actual system tunnel.
final class PacketBridge {
    let coreFD: Int32
    private let flow: NEPacketTunnelFlow
    private let localFD: Int32
    private let queue: DispatchQueue
    private var reader: DispatchSourceRead?
    private var stopped = false
    private var receiveBuffer = [UInt8](repeating: 0, count: 65536 + 4)
    private(set) var uploaded = 0
    private(set) var downloaded = 0

    init(flow: NEPacketTunnelFlow, queue: DispatchQueue) throws {
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &fds) == 0 else {
            throw VPNError("Не удалось открыть канал Xray.")
        }
        guard fcntl(fds[0], F_SETFL, O_NONBLOCK) == 0 else {
            close(fds[0])
            close(fds[1])
            throw VPNError("Не удалось настроить канал Xray.")
        }
        self.flow = flow
        self.queue = queue
        localFD = fds[0]
        coreFD = fds[1]
    }

    func start(onFailure: @escaping () -> Void) {
        let source = DispatchSource.makeReadSource(fileDescriptor: localFD, queue: queue)
        source.setEventHandler { [weak self] in self?.deliverToSystem(onFailure: onFailure) }
        source.setCancelHandler { [localFD] in close(localFD) }
        reader = source
        source.resume()
        readFromSystem(onFailure: onFailure)
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        close(coreFD)
        if let reader { reader.cancel() } else { close(localFD) }
        reader = nil
    }

    private func readFromSystem(onFailure: @escaping () -> Void) {
        flow.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            self.queue.async {
                guard !self.stopped else { return }
                for (packet, protocolNumber) in zip(packets, protocols) {
                    let family = protocolNumber.int32Value
                    guard family == AF_INET || family == AF_INET6 else { continue }
                    var datagram = Data([0, 0, 0, UInt8(family)])
                    datagram.append(packet)
                    let count = datagram.withUnsafeBytes {
                        send(self.localFD, $0.baseAddress, $0.count, 0)
                    }
                    if count == datagram.count { self.uploaded += packet.count }
                    // A saturated Unix datagram queue behaves like a congested link.
                    if count < 0 && errno != EAGAIN && errno != ENOBUFS && errno != EINTR {
                        onFailure()
                        return
                    }
                }
                self.readFromSystem(onFailure: onFailure)
            }
        }
    }

    private func deliverToSystem(onFailure: () -> Void) {
        var packets: [Data] = []
        var protocols: [NSNumber] = []
        for _ in 0..<32 {
            let count = receiveBuffer.withUnsafeMutableBytes {
                recv(localFD, $0.baseAddress, $0.count, 0)
            }
            if count < 0 {
                if errno == EINTR { continue }
                if errno != EAGAIN { onFailure(); return }
                break
            }
            guard count > 4 else { continue }
            let family = Int32(receiveBuffer[3])
            guard family == AF_INET || family == AF_INET6 else { continue }
            packets.append(Data(receiveBuffer[4..<count]))
            protocols.append(NSNumber(value: family))
        }
        if !packets.isEmpty, flow.writePackets(packets, withProtocols: protocols) {
            downloaded += packets.reduce(0) { $0 + $1.count }
        }
    }
}
