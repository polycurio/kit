import AppKit

/// Keeps the app up to date from updates.riddlelab.dev: checks `update.json` at launch and every six hours, downloads a
/// newer version, checks its size, hash and release-key signature, unpacks and checks the app inside, then swaps it in
/// and reopens it (on its own while the app is idle when automatic updates are on, else when asked).
@MainActor
final class Updater: ObservableObject {
    enum State: Equatable {
        case idle, checking, upToDate
        case downloading(String)
        /// Downloaded, checked and unpacked: installs on the next idle moment, or when asked.
        case ready(UpdateManifest)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var lastChecked: Date?
    let app: UpdateApp
    let current: String
    /// True while a restart would interrupt the person using the app. Each app answers it.
    var isBusy: () -> Bool = { false }

    private let defaults: UserDefaults
    private let feed: URL
    private let appURL: URL
    private var staged: URL?
    private var timers: [Timer] = []

    init(app: UpdateApp, defaults: UserDefaults = .standard, appURL: URL = Bundle.main.bundleURL,
         current: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0") {
        UpdatePref.registerDefaults(defaults)
        self.app = app
        self.defaults = defaults
        self.appURL = appURL
        self.current = current
        feed = defaults.string(forKey: UpdatePref.updateFeed).flatMap(URL.init(string:)) ?? app.feed
        lastChecked = defaults.object(forKey: UpdatePref.updateLastChecked) as? Date
    }

    /// Starts the checks. Returns the version the app was just updated from, if it was.
    @discardableResult
    func start() -> String? {
        let previous = defaults.string(forKey: UpdatePref.lastRunVersion)
        defaults.set(current, forKey: UpdatePref.lastRunVersion)
        timers = [
            Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.check() } },
            Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } },
            Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.installIfIdle() } },
        ]
        return previous.flatMap { versionIsNewer(current, than: $0) ? $0 : nil }
    }

    /// Where the app cannot replace itself, the reason in words.
    var cannotUpdate: String? { Self.cannotReplace(appURL, name: app.name) }

    nonisolated static func cannotReplace(_ bundle: URL, name: String) -> String? {
        if bundle.path.contains("/AppTranslocation/") { return "Move \(name) to your Applications folder to get updates." }
        if !FileManager.default.isWritableFile(atPath: bundle.deletingLastPathComponent().path) {
            return "\(name) cannot replace itself in \(bundle.deletingLastPathComponent().path). Move it to your Applications folder."
        }
        return nil
    }

    func check(manual: Bool = false) {
        switch state {
        case .checking, .downloading: return
        case .ready: if !manual { return }
        default: break
        }
        if let why = cannotUpdate { state = .failed(why); return }
        state = .checking
        let app = app, feed = feed, current = current, appURL = appURL
        Task {
            let result = await Self.fetch(feed: feed, current: current, app: app)
            lastChecked = Date()
            defaults.set(lastChecked, forKey: UpdatePref.updateLastChecked)
            switch result {
            case .upToDate: state = .upToDate
            case .failed(let why): state = manual ? .failed(why) : .idle
            case .found(let m):
                state = .downloading(m.version)
                switch await Self.download(m, app: app, appURL: appURL) {
                case .success(let bundle):
                    staged = bundle
                    state = .ready(m)
                    installIfIdle()
                case .failure(let p): state = .failed(p.message(app.name))
                }
            }
        }
    }

    /// Installs a downloaded update when automatic updates are on and the app is not in use.
    func installIfIdle() {
        guard case .ready = state, defaults.bool(forKey: UpdatePref.autoUpdate), !isBusy() else { return }
        installNow()
    }

    /// Swaps the new app in after this one quits, then opens it.
    func installNow() {
        guard case .ready(let m) = state, let staged else { return }
        do {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", UpdateInstaller.swapScript, "swap", String(ProcessInfo.processInfo.processIdentifier), appURL.path, staged.path, "1"]
            try p.run()
            NSApp.terminate(nil)
        } catch {
            state = .failed("Could not install \(m.version): \(error.localizedDescription)")
        }
    }

    // MARK: off the main thread

    enum Fetched: Sendable { case upToDate, found(UpdateManifest), failed(String) }

    nonisolated static func fetch(feed: URL, current: String, app: UpdateApp) async -> Fetched {
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("\(app.name)/\(current)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request) as (Data, URLResponse) else {
            return .failed("Could not reach the update server. Check your connection.")
        }
        // Nothing released to this feed yet: nothing to offer.
        if (response as? HTTPURLResponse)?.statusCode == 404 { return .upToDate }
        guard let m = try? JSONDecoder().decode(UpdateManifest.self, from: data) else {
            return .failed("The update information could not be read.")
        }
        switch updateOffer(m, current: current, system: ProcessInfo.processInfo.operatingSystemVersion) {
        case nil: return .found(m)
        case .notNewer: return .upToDate
        case let p?: return .failed(p.message(app.name))
        }
    }

    nonisolated static func download(_ m: UpdateManifest, app: UpdateApp, appURL: URL, publicKey: String? = nil,
                                     stagingRoot: URL? = nil) async -> Result<URL, UpdateProblem> {
        guard let (data, _) = try? await URLSession.shared.data(from: m.url) as (Data, URLResponse) else { return .failure(.wrongSize) }
        if let p = verifyUpdate(data, manifest: m, publicKey: publicKey ?? app.publicKey) { return .failure(p) }
        do {
            return .success(try UpdateInstaller.stage(zip: data, version: m.version, for: app, root: stagingRoot))
        } catch let p as UpdateProblem {
            return .failure(p)
        } catch {
            return .failure(.wrongHash)
        }
    }
}

/// Unpacking, checking and swapping, apart from the app so tests can run them on scratch folders.
enum UpdateInstaller {
    /// Unpacks a verified zip into Caches and checks the app inside. Returns the app.
    static func stage(zip: Data, version: String, for app: UpdateApp, root: URL? = nil) throws -> URL {
        let base = root ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(app.bundleID).appendingPathComponent("Update")
        let dir = base.appendingPathComponent(version)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let zipURL = dir.appendingPathComponent("update.zip")
        try zip.write(to: zipURL)
        try run("/usr/bin/ditto", ["-x", "-k", zipURL.path, dir.path])
        try? FileManager.default.removeItem(at: zipURL)
        let bundle = dir.appendingPathComponent(app.bundleName)
        if let p = check(bundle: bundle, version: version, bundleID: app.bundleID) { throw p }
        return bundle
    }

    /// The bundle is the expected app, is the promised version, and its signature holds.
    static func check(bundle: URL, version: String, bundleID: String) -> UpdateProblem? {
        guard let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == bundleID,
              info["CFBundleShortVersionString"] as? String == version else { return .wrongHash }
        return (try? run("/usr/bin/codesign", ["--verify", "--deep", "--strict", bundle.path])) == nil ? .badSignature : nil
    }

    /// `sh -c swapScript swap <pid> <current app> <new app> <reopen 1|0>`: waits up to ten seconds for the app to quit,
    /// moves the new app into place (putting the old one back if that fails), then reopens it.
    static let swapScript = """
    pid=$1; cur=$2; new=$3; reopen=$4
    i=0; while kill -0 "$pid" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done
    old="$cur.old-$$"
    if mv "$cur" "$old"; then
      if mv "$new" "$cur"; then rm -rf "$old"; else mv "$old" "$cur"; exit 1; fi
    else exit 1; fi
    xattr -dr com.apple.quarantine "$cur" 2>/dev/null
    [ "$reopen" = 1 ] && open "$cur"
    exit 0
    """

    @discardableResult
    static func run(_ tool: String, _ args: [String]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw UpdateProblem.wrongHash }
        return p.terminationStatus
    }
}
