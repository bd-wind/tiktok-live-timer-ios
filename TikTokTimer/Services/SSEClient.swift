import Foundation

final class SSEClient: NSObject, URLSessionDataDelegate {
    var onEvent: ((String, Data) -> Void)?
    var onConnectionState: ((Bool) -> Void)?
    var onAuthFailure: ((String) -> Void)?

    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var buffer = Data()
    private var isStopped = true
    private var reconnectWorkItem: DispatchWorkItem?
    private var reconnectAttempt = 0

    private var currentBaseURL = ""
    private var currentKey = ""
    private var currentDeviceId = ""

    func start(baseURL: String, key: String, deviceId: String) {
        stop()
        currentBaseURL = baseURL
        currentKey = key
        currentDeviceId = deviceId
        isStopped = false
        reconnectAttempt = 0
        openStream()
    }

    func stop() {
        isStopped = true
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        task?.cancel()
        task = nil
        session?.invalidateAndCancel()
        session = nil
        buffer.removeAll()
        onConnectionState?(false)
    }

    func reconnectIfNeeded() {
        guard !isStopped, !currentKey.isEmpty else { return }
        if task == nil || task?.state != .running {
            reconnectWorkItem?.cancel()
            openStream()
        }
    }

    private func openStream() {
        guard !isStopped else { return }
        buffer.removeAll()

        var components = URLComponents(string: KeychainService.shared.normalizeServerURL(currentBaseURL) + "/api/events")
        components?.queryItems = [
            URLQueryItem(name: "key", value: currentKey),
            URLQueryItem(name: "deviceId", value: currentDeviceId)
        ]
        guard let url = components?.url else { return }

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 0
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData

        let newSession = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        self.session = newSession

        var req = URLRequest(url: url)
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue(currentKey, forHTTPHeaderField: "X-App-Key")
        req.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-Id")

        let dataTask = newSession.dataTask(with: req)
        self.task = dataTask
        dataTask.resume()
    }

    private func scheduleReconnect() {
        guard !isStopped else { return }
        reconnectWorkItem?.cancel()
        let delays: [TimeInterval] = [1.0, 2.0, 4.0]
        let delay = delays[min(reconnectAttempt, delays.count - 1)]
        reconnectAttempt += 1

        let item = DispatchWorkItem { [weak self] in
            self?.openStream()
        }
        reconnectWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 500
        if code == 401 || code == 403 {
            isStopped = true
            completionHandler(.cancel)
            DispatchQueue.main.async { [weak self] in
                self?.isStopped = true
                self?.onConnectionState?(false)
                self?.onAuthFailure?("Key không hợp lệ hoặc đã dùng trên thiết bị khác.")
            }
            return
        }
        if code >= 200 && code < 300 {
            reconnectAttempt = 0
            DispatchQueue.main.async { [weak self] in
                self?.onConnectionState?(true)
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        processBufferedFrames()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.onConnectionState?(false)
            if !self.isStopped {
                self.scheduleReconnect()
            }
        }
    }

    private func processBufferedFrames() {
        guard var text = String(data: buffer, encoding: .utf8) else {
            return
        }
        text = text.replacingOccurrences(of: "\r\n", with: "\n")

        let separator = "\n\n"
        while let range = text.range(of: separator) {
            let block = String(text[..<range.lowerBound])
            text = String(text[range.upperBound...])
            parseEventBlock(block)
        }

        buffer = Data(text.utf8)
    }

    private func parseEventBlock(_ block: String) {
        let lines = block.components(separatedBy: "\n")
        var eventName = "message"
        var dataLines: [String] = []

        for line in lines {
            if line.hasPrefix(":") || line.isEmpty {
                continue
            }
            if line.hasPrefix("event:") {
                eventName = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("data:") {
                var val = String(line.dropFirst(5))
                if val.hasPrefix(" ") {
                    val = String(val.dropFirst(1))
                }
                dataLines.append(val)
            }
        }

        guard !dataLines.isEmpty else { return }
        let payloadStr = dataLines.joined(separator: "\n")
        if let payloadData = payloadStr.data(using: .utf8) {
            DispatchQueue.main.async { [weak self] in
                self?.onEvent?(eventName, payloadData)
            }
        }
    }
}
