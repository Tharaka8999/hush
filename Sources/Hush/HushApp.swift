import SwiftUI

@main
struct HushApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: model)
        } label: {
            Image(systemName: model.menuBarSymbol)
                .accessibilityLabel("Hush: \(model.title)")
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if let index = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > index + 1 {
            Snapshot.write(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
            exit(0)
        }
        if let index = CommandLine.arguments.firstIndex(of: "--print-script"), CommandLine.arguments.count > index + 2 {
            print(Privileged.enableScript(flag: URL(fileURLWithPath: CommandLine.arguments[index + 1]),
                                          pid: Int32(CommandLine.arguments[index + 2])!))
            exit(0)
        }
        if let index = CommandLine.arguments.firstIndex(of: "--update-lists"), CommandLine.arguments.count > index + 2 {
            // Downloads into a test folder from a test server: --update-lists <folder> <base URL>
            let base = URL(string: CommandLine.arguments[index + 2])!
            let sources = ListSource.all.map { ListSource(name: $0.name, file: $0.file, url: base.appending(path: $0.file), homepage: base) }
            let storage = Storage(folder: URL(fileURLWithPath: CommandLine.arguments[index + 1]), sources: sources)
            Task.detached {
                let failed = await storage.downloadLists()
                let began = Date()
                print("failed=\(failed) domains=\(storage.loadList().count) load=\(Int(Date().timeIntervalSince(began) * 1000))ms missing=\(storage.isMissingList)")
                exit(0)
            }
        }
        #endif
    }

    /// The Mac's DNS must be back to normal before the filter goes away.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = AppModel.shared
        guard model.needsRestore else { return .terminateNow }
        Task {
            await model.turnOff()
            sender.reply(toApplicationShouldTerminate: !model.needsRestore)
        }
        return .terminateLater
    }
}
