import Foundation

/// One line per event in ~/Library/Logs/<App>/<app>.log (timings, failures). Lines are written on their own queue:
/// opening and appending to the file never runs inside a key press.
enum Log {
    static let url: URL = {
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ProcessInfo.processInfo.processName
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/\(name)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(name.lowercased()).log")
    }()
    private static let queue = DispatchQueue(label: "polycurio.log", qos: .utility)
    nonisolated(unsafe) private static let stamp = ISO8601DateFormatter()

    static func say(_ s: String) {
        let at = Date()
        queue.async {
            let line = "\(stamp.string(from: at)) \(s)\n"
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
            else { try? Data(line.utf8).write(to: url) }
        }
    }

    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    static func ms(since t: UInt64) -> String { String(format: "%.1f ms", Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6) }
}
