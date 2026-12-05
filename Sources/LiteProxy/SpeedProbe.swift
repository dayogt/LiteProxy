import Foundation

/// Measures download throughput through the local mixed proxy port.
final class SpeedProbe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let testURL = "https://speed.cloudflare.com/__down?bytes=50000000"

    private let lock = NSLock()
    private var received: Int64 = 0
    private var start = Date()
    private var statusOK = true
    private var finished = false
    private var continuation: CheckedContinuation<Double?, Never>?
    private var session: URLSession?

    /// Returns bytes/sec, or nil on failure.
    static func measure(port: Int, seconds: Double = 6) async -> Double? {
        await SpeedProbe().run(port: port, seconds: seconds)
    }

    private func run(port: Int, seconds: Double) async -> Double? {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: 1,
            kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPPort as String: port,
            kCFNetworkProxiesHTTPSEnable as String: 1,
            kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPSPort as String: port
        ]
        let session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        let task = session.dataTask(with: URL(string: Self.testURL)!)

        return await withCheckedContinuation { cont in
            lock.lock()
            self.session = session
            self.continuation = cont
            self.start = Date()
            lock.unlock()
            task.resume()
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in
                self?.finish()
            }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        lock.lock()
        statusOK = (200..<300).contains(code)
        lock.unlock()
        completionHandler(statusOK ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        received += Int64(data.count)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish()
    }

    private func finish() {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let cont = continuation
        continuation = nil
        let bytes = received
        let ok = statusOK
        let elapsed = Date().timeIntervalSince(start)
        let s = session
        session = nil
        lock.unlock()

        s?.invalidateAndCancel()
        if ok, bytes > 0, elapsed > 0 {
            cont?.resume(returning: Double(bytes) / elapsed)
        } else {
            cont?.resume(returning: nil)
        }
    }
}
