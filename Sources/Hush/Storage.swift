import Foundation
import HushCore

struct Settings: Codable {
    var allowed: Set<String> = []
    var blocked: Set<String> = []
    var listUpdated: Date?
}

struct ListSource: Sendable {
    let name: String
    let file: String
    let url: URL
    let homepage: URL

    private static let hagezi = URL(string: "https://github.com/hagezi/dns-blocklists")!
    private static let raw = "https://raw.githubusercontent.com/"

    static let all = [
        ListSource(name: "StevenBlack", file: "blocklist.txt",
                   url: URL(string: raw + "StevenBlack/hosts/master/hosts")!,
                   homepage: URL(string: "https://github.com/StevenBlack/hosts")!),
        ListSource(name: "HaGeZi Pro", file: "hagezi-pro.txt",
                   url: URL(string: raw + "hagezi/dns-blocklists/main/wildcard/pro-onlydomains.txt")!, homepage: hagezi),
        ListSource(name: "HaGeZi Pop-Up Ads", file: "hagezi-popupads.txt",
                   url: URL(string: raw + "hagezi/dns-blocklists/main/wildcard/popupads-onlydomains.txt")!, homepage: hagezi),
    ]
}

/// Files in ~/Library/Application Support/Hush. Browsing activity is never written to disk.
struct Storage: Sendable {
    let folder: URL
    let sources: [ListSource]
    var flag: URL { folder.appending(path: "filter-on") }
    private var settingsFile: URL { folder.appending(path: "settings.json") }

    init(folder: URL = URL.applicationSupportDirectory.appending(path: "Hush", directoryHint: .isDirectory),
         sources: [ListSource] = ListSource.all) {
        self.folder = folder
        self.sources = sources
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func loadSettings() -> Settings {
        guard let data = try? Data(contentsOf: settingsFile) else { return Settings() }
        return (try? JSONDecoder().decode(Settings.self, from: data)) ?? Settings()
    }

    func save(_ settings: Settings) throws {
        try JSONEncoder().encode(settings).write(to: settingsFile, options: .atomic)
    }

    /// Test commands get their own empty folder, so they can't disturb a running copy of Hush.
    static var current: Storage {
        #if DEBUG
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--") }) {
            return Storage(folder: FileManager.default.temporaryDirectory.appending(path: "hush-\(getpid())", directoryHint: .isDirectory))
        }
        #endif
        return Storage()
    }

    var isMissingList: Bool {
        sources.contains { !FileManager.default.fileExists(atPath: folder.appending(path: $0.file).path) }
    }

    func loadList() -> Blocklist {
        var list = Blocklist(text: starterList)
        for source in sources {
            if let text = try? String(contentsOf: folder.appending(path: source.file), encoding: .utf8) {
                list.merge(Blocklist(text: text))
            }
        }
        return list
    }

    /// Downloads every list and returns the names of any that failed. Those keep their previous copy.
    func downloadLists() async -> [String] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        return await withTaskGroup(of: String?.self) { group in
            for source in sources {
                group.addTask { await download(source, session) ? nil : source.name }
            }
            var failed: [String] = []
            for await name in group { if let name { failed.append(name) } }
            return failed.sorted()
        }
    }

    private func download(_ source: ListSource, _ session: URLSession) async -> Bool {
        // An error page or captive portal must never replace a working list.
        guard let (data, response) = try? await session.data(from: source.url),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < 50_000_000,
              let text = String(data: data, encoding: .utf8), Blocklist(text: text).count > 1000
        else { return false }
        return (try? data.write(to: folder.appending(path: source.file), options: .atomic)) != nil
    }
}
