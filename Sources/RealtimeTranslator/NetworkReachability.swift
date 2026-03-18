import Foundation
import Network

final class NetworkReachability: @unchecked Sendable {
    var onStatusChange: ((Bool) -> Void)?

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "RealtimeTranslator.NetworkReachability")

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            self?.onStatusChange?(path.status == .satisfied)
        }
        monitor.start(queue: queue)
    }
}
