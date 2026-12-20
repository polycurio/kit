import Foundation

enum AgoraLink: Equatable {
    case tick(reel: String, step: ReelStep)
    /// One stage back. With `from`, only while the reel is at that stage, so a link sent twice, or after a tick that was lost,
    /// takes back nothing.
    case back(reel: String, from: ReelStage? = nil)
    case skip(reel: String)
    case idea(text: String)
    case lead(text: String)
    case followed(lead: String)
    case openReel(String)
    case openLead(String)

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private var parts: (host: String, query: [(String, String)]) {
        switch self {
        case let .tick(reel, step): return ("tick", [("reel", reel), ("step", step.rawValue)])
        case let .back(reel, from): return ("back", [("reel", reel)] + (from.map { [("from", $0.rawValue)] } ?? []))
        case let .skip(reel): return ("skip", [("reel", reel)])
        case let .idea(text): return ("idea", [("text", text)])
        case let .lead(text): return ("lead", [("text", text)])
        case let .followed(lead): return ("followed", [("lead", lead)])
        case let .openReel(id): return ("open", [("reel", id)])
        case let .openLead(id): return ("open", [("lead", id)])
        }
    }

    var url: URL {
        let query = parts.query.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? "")" }.joined(separator: "&")
        return URL(string: "agora://\(parts.host)?\(query)")!
    }

    init?(url: URL) {
        guard url.scheme == "agora", let host = url.host, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        switch host {
        case "tick":
            guard let reel = value("reel"), let step = value("step").flatMap(ReelStep.init(rawValue:)), step != .review else { return nil }
            self = .tick(reel: reel, step: step)
        case "back":
            let from = value("from")
            let stage = from.flatMap(ReelStage.init(rawValue:))
            guard let reel = value("reel"), from == nil || stage != nil else { return nil }
            self = .back(reel: reel, from: stage)
        case "skip": guard let reel = value("reel") else { return nil }; self = .skip(reel: reel)
        case "idea": guard let text = value("text") else { return nil }; self = .idea(text: text)
        case "lead": guard let text = value("text") else { return nil }; self = .lead(text: text)
        case "followed": guard let lead = value("lead") else { return nil }; self = .followed(lead: lead)
        case "open":
            if let reel = value("reel") { self = .openReel(reel) } else if let lead = value("lead") { self = .openLead(lead) } else { return nil }
        default: return nil
        }
    }
}
