import ServiceManagement

/// "Open at login", through macOS's login items for this app.
enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    /// Turns it on or off. Returns why macOS refused, or nil; `isOn` tells the state after either way.
    @discardableResult
    static func set(_ on: Bool) -> Error? {
        do {
            if on { try SMAppService.mainApp.register() } else if isOn { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            return error
        }
    }
}
