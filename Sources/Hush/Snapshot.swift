#if DEBUG
import SwiftUI
import HushCore

/// Draws the panel with sample data to PNG files, for checking the layout: Hush --snapshot <folder>
@MainActor
enum Snapshot {
    static func write(to folder: URL) {
        let model = AppModel.shared
        render(model, .activity, folder, "off")
        model.state = .on
        model.listCount = 81234
        model.settings = Settings(allowed: ["shop.example"], blocked: ["tracker.example"], listUpdated: .now)
        let names = ["www.apple.com", "securepubads.g.doubleclick.net", "github.com", "www.google-analytics.com",
                     "a-very-long-subdomain-name.for-checking-truncation.cdn.example.com", "ib.adnxs.com", "en.wikipedia.org"]
        for round in 0..<3 {
            model.record(names.dropFirst(round).map { .init(name: $0, blocked: $0.contains("doubleclick") || $0.contains("analytics") || $0.contains("adnxs")) })
        }
        render(model, .activity, folder, "activity")
        render(model, .rules, folder, "rules")
        model.listProblem = "Couldn't update HaGeZi Pop-Up Ads. Hush will try again and keeps using what it already has."
        render(model, .list, folder, "list")
        model.state = .off
        model.problem = "Another app is already using port 53. Internet Sharing, dnsmasq and other DNS tools do this."
        render(model, .activity, folder, "problem")
    }

    private static func render(_ model: AppModel, _ tab: PanelView.Tab, _ folder: URL, _ name: String) {
        let view = NSHostingView(rootView: PanelView(model: model, tab: tab).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: .init(origin: .zero, size: view.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "\(name).png"))
    }
}
#endif
