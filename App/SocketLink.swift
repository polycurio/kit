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

/// A WebSocket to a local server with a file token; reconnects with backoff (never throws to the UI).
/// `request` matches a reply by id; `{type:"app-changed", what}` pushes go to `onChanged`; everything else to `onMessage`.
/// A message with an id no request waits for goes to `onUnclaimed`, or is dropped when that is nil.
@MainActor
final class SocketLink {
    var onMessage: (Data) -> Void = { _ in }
    var onUnclaimed: ((Data) -> Void)?
    var onOnline: (Bool) -> Void = { _ in }
    var onChanged: (String) -> Void = { _ in }
    private(set) var online = false
    private let url: URL
    private let tokenFile: URL
    private let tokenHeader: String
    private let hello: Data
    private var pending: [String: CheckedContinuation<Data, Error>] = [:]
    private var task: URLSessionWebSocketTask?
    private var backoff = Backoff()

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
    }

    /// What an incoming message is for: the reply to a request, a push saying an area changed, or anything else.
    enum Incoming: Equatable { case reply(String), changed(String), other }

    private struct Envelope: Decodable { let id: String?; let type: String?; let what: String?; let message: String? }

    nonisolated static func classify(_ data: Data) -> Incoming {
        guard let e = try? JSONDecoder().decode(Envelope.self, from: data) else { return .other }
        if let id = e.id { return .reply(id) }
        if e.type == "app-changed", let w = e.what { return .changed(w) }
        return .other
    }

    /// The message of an error reply, or nil when the reply is not an error.
    nonisolated static func errorText(_ data: Data) -> String? {
        guard let e = try? JSONDecoder().decode(Envelope.self, from: data), e.type == "error" else { return nil }
        return e.message ?? "error"
    }

    func connect() {
        guard let token = try? String(contentsOf: tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else {
            return retry()
        }
        var req = URLRequest(url: url)
        req.setValue(token, forHTTPHeaderField: tokenHeader)
        let t = URLSession.shared.webSocketTask(with: req)
        task = t
        t.resume()
        t.send(.data(hello)) { [weak self] err in
            Task { @MainActor in
                guard let self else { return }
                if err != nil { return self.retry() }
                self.online = true
                self.backoff.reset()
                self.onOnline(true)
                self.receive()
            }
        }
    }

    func send(_ data: Data) {
        task?.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }

    /// One request; throws `.offline` when not connected, `.timeout` after `timeout` seconds (5 unless a slow answer is expected), `.remote(message)` on an error reply.
    func request<T: Decodable>(_ type: String, _ params: [String: Any] = [:], timeout: TimeInterval = 5, as: T.Type) async throws -> T {
        guard online, task != nil else { throw SocketLinkError.offline }
        let id = UUID().uuidString
        var obj = params
        obj["type"] = type
        obj["id"] = id
        let body = try JSONSerialization.data(withJSONObject: obj)
        let reply: Data = try await withCheckedThrowingContinuation { c in
            pending[id] = c
            send(body)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.pending.removeValue(forKey: id)?.resume(throwing: SocketLinkError.timeout)
            }
        }
        if let message = Self.errorText(reply) { throw SocketLinkError.remote(message) }
        return try JSONDecoder().decode(T.self, from: reply)
    }

    private func receive() {
        task?.receive { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                switch result {
                case .failure: self.retry()
                case .success(let msg):
                    let data: Data
                    switch msg {
                    case .data(let d): data = d
                    case .string(let s): data = Data(s.utf8)
                    @unknown default: data = Data()
                    }
                    self.handle(data)
                    self.receive()
                }
            }
        }
    }

    func handle(_ data: Data) {
        switch Self.classify(data) {
        case .reply(let id):
            if let c = pending.removeValue(forKey: id) { c.resume(returning: data) } else { onUnclaimed?(data) }
        case .changed(let what): onChanged(what)
        case .other: onMessage(data)
        }
    }

    private func retry() {
        task?.cancel()
        task = nil
        if online { online = false; onOnline(false) }
        for c in pending.values { c.resume(throwing: SocketLinkError.offline) }
        pending.removeAll()
        let delay = backoff.next()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.connect() }
    }
}
