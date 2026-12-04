import Foundation
import Network

// Stand-ins for the app types `LocalAudioProxy.swift` touches, so the real
// proxy compiles alone in `scripts/test-local-audio-proxy.sh`.

struct PlaybackResult: Sendable {
    var streamUrl: String
    var mimeType: String
    var clientName: String
}

struct ProxyTestLogger: Sendable {
    func info(_ message: String) {
        print(message)
    }
}

enum Log {
    static let perf = ProxyTestLogger()
    static let player = ProxyTestLogger()
}

enum PlaybackPerf {
    static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    static func elapsedMs(since start: TimeInterval) -> Int {
        Int((now() - start) * 1000)
    }
}

/// Runs a body once, whichever callback gets there first.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        body()
    }
}

/// A loopback HTTP server that answers `Range` requests from a fixed body,
/// standing in for an add-on's FLAC endpoint.
final class TestHTTPServer: @unchecked Sendable {
    private let body: Data
    /// Refuses any range starting at or after this offset, like a YouTube
    /// URL refused after its first MiB (403) or the build 1063 add-on
    /// server (400 with a 2250-byte body).
    private let refuseFrom: Int?
    private let refuseStatus: Int
    private let counter = RequestCounter()
    private let queue = DispatchQueue(label: "apollo.tests.upstream")
    private var listener: NWListener?

    init(body: Data, refuseFrom: Int? = nil, refuseStatus: Int = 403) {
        self.body = body
        self.refuseFrom = refuseFrom
        self.refuseStatus = refuseStatus
    }

    /// Range requests answered so far.
    var requestCount: Int { counter.value }

    func start() async -> UInt16? {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        guard let listener = try? NWListener(using: params) else { return nil }
        self.listener = listener
        let body = self.body
        let queue = self.queue
        let refuseFrom = self.refuseFrom
        let refuseStatus = self.refuseStatus
        let counter = self.counter
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            TestHTTPServer.serve(
                connection, buffer: Data(), body: body, refuseFrom: refuseFrom,
                refuseStatus: refuseStatus, counter: counter
            )
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<UInt16?, Never>) in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.run { continuation.resume(returning: listener.port?.rawValue) }
                case .failed, .cancelled:
                    once.run { continuation.resume(returning: nil) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    /// Cancels the listener and waits until its port refuses connections.
    func stop() async {
        guard let listener else { return }
        listener.cancel()
        for _ in 0..<100 {
            if case .cancelled = listener.state { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        self.listener = nil
    }

    private static func serve(
        _ connection: NWConnection,
        buffer: Data,
        body: Data,
        refuseFrom: Int?,
        refuseStatus: Int,
        counter: RequestCounter
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { chunk, _, isComplete, error in
            var accumulated = buffer
            if let chunk { accumulated.append(chunk) }
            guard let headerEnd = accumulated.range(of: Data("\r\n\r\n".utf8)) else {
                if isComplete || error != nil {
                    connection.cancel()
                } else {
                    serve(
                        connection, buffer: accumulated, body: body, refuseFrom: refuseFrom,
                        refuseStatus: refuseStatus, counter: counter
                    )
                }
                return
            }
            let header = String(decoding: accumulated[..<headerEnd.lowerBound], as: UTF8.self)
            var start = 0
            var last = body.count - 1
            for line in header.components(separatedBy: "\r\n") where line.lowercased().hasPrefix("range: bytes=") {
                let spec = line.dropFirst("range: bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
                if let first = spec.first, let value = Int(first) { start = value }
                if spec.count > 1, let value = Int(spec[1]) { last = min(value, body.count - 1) }
            }
            counter.increment()
            var response: Data
            if let refuseFrom, start >= refuseFrom {
                let reason = refuseStatus == 400 ? "Bad Request" : "Forbidden"
                let errorBody = refuseStatus == 400 ? Data(repeating: 0x7B, count: 2250) : Data()
                response = Data((
                    "HTTP/1.1 \(refuseStatus) \(reason)\r\nContent-Length: \(errorBody.count)\r\n"
                        + "Connection: close\r\n\r\n"
                ).utf8)
                response.append(errorBody)
            } else if start >= body.count || start > last {
                response = Data((
                    "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(body.count)\r\n"
                        + "Content-Length: 0\r\nConnection: close\r\n\r\n"
                ).utf8)
            } else {
                let slice = body.subdata(in: start..<(last + 1))
                response = Data((
                    "HTTP/1.1 206 Partial Content\r\nContent-Type: audio/flac\r\nAccept-Ranges: bytes\r\n"
                        + "Content-Range: bytes \(start)-\(last)/\(body.count)\r\n"
                        + "Content-Length: \(slice.count)\r\nConnection: close\r\n\r\n"
                ).utf8)
                response.append(slice)
            }
            connection.send(content: response, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }
}

/// A thread-safe request count for `TestHTTPServer`.
final class RequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}
