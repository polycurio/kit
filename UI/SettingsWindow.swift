import AppKit
import SwiftUI

/// One page of a Settings window: its name and SF Symbol in the toolbar, and its content.
struct SettingsPage {
    let title: String
    let symbol: String
    let view: AnyView

    init<V: View>(_ title: String, _ symbol: String, _ view: V) {
        self.title = title
        self.symbol = symbol
        self.view = AnyView(view)
    }
}

/// A Mac Settings window: a toolbar of pages, as good Mac apps keep them. With `size`, every page is that size, so
/// switching pages never resizes or moves the window and a row opening inside a page never makes it jump. Without
/// it, pages are `width` wide and as tall as their content.
@MainActor
func makeSettingsWindow(title: String, pages: [SettingsPage], size: CGSize? = nil, width: CGFloat = 520) -> NSWindow {
    let tabs = NSTabViewController()
    tabs.tabStyle = .toolbar
    if size != nil { tabs.transitionOptions = [] }
    tabs.canPropagateSelectedChildViewControllerTitle = true
    for page in pages {
        let content = size.map { AnyView(page.view.frame(width: $0.width, height: $0.height, alignment: .top)) }
            ?? AnyView(page.view.frame(width: width).fixedSize(horizontal: false, vertical: true))
        let host = NSHostingController(rootView: content)
        host.sizingOptions = .preferredContentSize
        host.title = page.title // the window shows the page's name (it read "Untitled")
        let item = NSTabViewItem(viewController: host)
        item.label = page.title
        item.image = NSImage(systemSymbolName: page.symbol, accessibilityDescription: page.title)
        tabs.addTabViewItem(item)
    }
    let w = NSWindow(contentViewController: tabs)
    w.styleMask = [.titled, .closable]
    w.title = title
    w.isReleasedWhenClosed = false
    w.center()
    return w
}
