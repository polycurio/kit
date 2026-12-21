import Foundation

enum SocketLinkError: Error, Equatable, CustomStringConvertible {
    case offline, timeout, remote(String)
    var description: String {
        switch self {
        case .offline: return "offline"
        case .timeout: return "no answer in time"
        case .remote(let m): return m
        }
    }
}

/// A WebSocket to a local server with a file token; reconnects with backoff (never throws to the UI). Every connect and
/// every loss, with its reason, goes to `onLog`, so an app can keep a log of why it went offline.
/// `request` matches a reply by id; `{type:"app-changed", what}` pushes go to `onChanged`; everything else to `onMessage`.
/// A message with an id no request waits for goes to `onUnclaimed`, or is dropped when that is nil.
@MainActor
final class SocketLink {
    var onMessage: (Data) -> Void = { _ in }
    var onUnclaimed: ((Data) -> Void)?
    var onOnline: (Bool) -> Void = { _ in }
    var onChanged: (String) -> Void = { _ in }
    var onLog: (String) -> Void = { _ in }
    /// Why the link last went down, until it is up again.
    private(set) var lastProblem: String?
    private(set) var online = false
    private let url: URL
    private let tokenFile: URL
    private let tokenHeader: String
    private let hello: Data
    private var pending: [String: CheckedContinuation<Data, Error>] = [:]
    private var task: URLSessionWebSocketTask?
    private var backoff = Backoff()
    private var upSince: Date?
    private var retrying = false

    /// The largest message the link takes. URLSession's own limit is 1 MB, and a long chat's state is bigger: past
    /// the limit every receive fails, so the link would drop, reconnect, ask again and drop again.
    nonisolated static let maxMessage = 64 << 20

    init(url: URL, tokenFile: URL, tokenHeader: String, hello: Data) {
        self.url = url
        self.tokenFile = tokenFile
        self.tokenHeader = tokenHeader
        self.hello = hello
    }

    /// Reconnect delays in seconds: 1, 2, 5, then 10 forever.
    struct Backoff {
        private let delays: [Double] = [1, 2, 5, 10]
        private var attempt = 0
        mutating func next() -> Double {
            defer { attempt += 1 }
            return delays[min(attempt, delays.count - 1)]
        }
        mutating func reset() { attempt = 0 }
        /// The wait after a loss: from one second again only when the link had stayed up a while, so a link that
        /// drops as soon as it is up backs off to 10 seconds instead of retrying every second.
        mutating func lost(upFor: TimeInterval?) -> Double {
            if let upFor, upFor >= 30 { reset() }
            return next()
        }
    }

    /// What an incoming message is for: the reply to a request, a push saying an area changed, or anything else.
    enum Incoming: Equatable { case reply(String), changed(String), other }

    private struct Envelope: Decodable { let id: String?; let type: String?; let what: String?; let message: String? }

    nonisolated static func classify(_ data: Data) -> Incoming { read(data).incoming }

    /// The message of an error reply, or nil when the reply is not an error.
    nonisolated static func errorText(_ data: Data) -> String? { read(data).error }

    /// What a message is for and an error reply's message, from one reading of it. A long reply is read on the
    /// link's own queue, never the main thread.
    nonisolated static func read(_ data: Data) -> (incoming: Incoming, error: String?) {
        guard let e = try? JSONDecoder().decode(Envelope.self, from: data) else { return (.other, nil) }
        let error = e.type == "error" ? e.message ?? "error" : nil
        if let id = e.id { return (.reply(id), error) }
        if e.type == "app-changed", let w = e.what { return (.changed(w), error) }
        return (.other, error)
    }

    /// Decodes on a background thread, so a long reply does not hold up clicks and scrolls while it is read.
    nonisolated static func decoded<T: Decodable>(_ type: T.Type, from data: Data) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try JSONDecoder().decode(T.self, from: data) }.value
    }

    func connect() {
        guard let token = try? String(contentsOf: tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else {
            return retry("no token at \(tokenFile.path)")
        }
        var req = URLRequest(url: url)
        req.setValue(token, forHTTPHeaderField: tokenHeader)
        let t = URLSession.shared.webSocketTask(with: req)
        t.maximumMessageSize = Self.maxMessage
        task = t
        t.resume()
        t.send(.data(hello)) { [weak self] err in
            Task { @MainActor in
                guard let self, t === self.task else { return }
                if let err { return self.retry(err.localizedDescription) }
                self.online = true
                self.upSince = Date()
                self.lastProblem = nil
                self.onLog("link \(self.url.absoluteString): online")
                self.onOnline(true)
                self.receive(t)
            }
        }
    }

    func send(_ data: Data) {
        task?.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }

    /// One request, its reply read off the main thread; throws `.offline` when not connected, `.timeout` after `timeout` seconds (5 unless a slow answer is expected), `.remote(message)` on an error reply.
    func request<T: Decodable>(_ type: String, _ params: [String: Any] = [:], timeout: TimeInterval = 5, as: T.Type) async throws -> T {
        try await Self.decoded(T.self, from: try await requestData(type, params, timeout: timeout))
    }

    /// One request whose reply comes back as it came, for a caller that reads it itself; throws like `request`.
    func requestData(_ type: String, _ params: [String: Any] = [:], timeout: TimeInterval = 5) async throws -> Data {
        guard online, task != nil else { throw SocketLinkError.offline }
        let id = UUID().uuidString
        var obj = params
        obj["type"] = type
        obj["id"] = id
        let body = try JSONSerialization.data(withJSONObject: obj)
        return try await withCheckedThrowingContinuation { c in
            pending[id] = c
            send(body)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.pending.removeValue(forKey: id)?.resume(throwing: SocketLinkError.timeout)
            }
        }
    }

    /// Reads from `t` until it fails; a failure of a task the link has already left (cancelled by a retry) is ignored.
    private func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            let message: (data: Data, read: (incoming: Incoming, error: String?))?
            switch result {
            case .failure: message = nil
            case .success(let msg):
                let data: Data
                switch msg {
                case .data(let d): data = d
                case .string(let s): data = Data(s.utf8)
                @unknown default: data = Data()
                }
                message = (data, Self.read(data))
            }
            Task { @MainActor in
                guard let self, t === self.task else { return }
                if case .failure(let err) = result { return self.retry(err.localizedDescription) }
                guard let message else { return }
                self.handle(message.data, as: message.read)
                self.receive(t)
            }
        }
    }

    func handle(_ data: Data) { handle(data, as: Self.read(data)) }

    private func handle(_ data: Data, as read: (incoming: Incoming, error: String?)) {
        switch read.incoming {
        case .reply(let id):
            if let c = pending.removeValue(forKey: id) {
                if let error = read.error { c.resume(throwing: SocketLinkError.remote(error)) } else { c.resume(returning: data) }
            } else { onUnclaimed?(data) }
        case .changed(let what): onChanged(what)
        case .other: onMessage(data)
        }
    }

    /// Drops the connection and tries again after the backoff; one retry at a time.
    private func retry(_ reason: String) {
        guard !retrying else { return }
        retrying = true
        task?.cancel()
        task = nil
        let upFor = upSince.map { Date().timeIntervalSince($0) }
        upSince = nil
        lastProblem = reason
        if online { online = false; onOnline(false) }
        for c in pending.values { c.resume(throwing: SocketLinkError.offline) }
        pending.removeAll()
        let delay = backoff.lost(upFor: upFor)
        onLog("link \(url.absoluteString): lost (\(reason))\(upFor.map { String(format: " after %.0f s", $0) } ?? ""), trying again in \(Int(delay)) s")
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.retrying = false
            self?.connect()
        }
    }
}
