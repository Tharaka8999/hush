import SwiftUI

/// Recent SDKs make `@State` a macro whose plugin ships only with Xcode. Naming the
/// underlying type keeps the app buildable with just the Command Line Tools.
typealias ViewState<Value> = SwiftUI.State<Value>

struct PanelView: View {
    enum Tab: String, CaseIterable { case activity = "Activity", rules = "My Rules", list = "Blocklist" }

    @ObservedObject var model: AppModel
    @ViewState var tab: Tab = .activity

    var body: some View {
        VStack(spacing: 0) {
            StatusHeader(model: model).padding(16)
            Divider()
            Picker("Section", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Group {
                switch tab {
                case .activity: ActivityTab(model: model)
                case .rules: RulesTab(model: model)
                case .list: ListTab(model: model)
                }
            }
            .frame(height: 260)

            Divider()
            HStack {
                Spacer()
                Button("Quit Hush") { NSApp.terminate(nil) }
                    .buttonStyle(.borderless)
                    .keyboardShortcut("q")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(width: 340)
    }
}

private struct StatusHeader: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.title).font(.headline)
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                if model.isBusy { ProgressView().controlSize(.small) }
                Toggle("Block ads", isOn: Binding(
                    get: { model.isOn },
                    set: { on in Task { if on { await model.turnOn() } else { await model.turnOff() } } }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(model.isBusy)
            }
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .symbolRenderingMode(.multicolor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            switch model.state {
            case .on:
                Menu("Pause") {
                    Button("For 5 Minutes") { model.pause(minutes: 5) }
                    Button("For 1 Hour") { model.pause(minutes: 60) }
                }
                .fixedSize()
            case .paused:
                Button("Resume Blocking") { model.endPause() }
            default: EmptyView()
            }
        }
    }

    private var subtitle: String {
        switch model.state {
        case .on, .paused:
            guard model.total > 0 else { return "No lookups yet" }
            let share = Double(model.blockedTotal) / Double(model.total)
            return "\(model.blockedTotal.formatted()) of \(model.total.formatted()) lookups blocked (\(share.formatted(.percent.precision(.fractionLength(0)))))"
        case .starting where model.updatingList: return "Downloading the blocklist"
        case .starting: return "Waiting for your approval"
        case .stopping: return "Restoring your DNS settings"
        case .off: return "Turn on to filter every app and browser"
        }
    }
}

private struct ActivityTab: View {
    @ObservedObject var model: AppModel
    @ViewState private var blockedOnly = false

    private var shown: [AppModel.Lookup] { blockedOnly ? model.lookups.filter(\.blocked) : model.lookups }

    var body: some View {
        VStack(spacing: 0) {
            if shown.isEmpty {
                ContentUnavailableView("No Lookups", systemImage: "list.bullet",
                                       description: Text("Domains your Mac looks up appear here. They're cleared when you quit."))
            } else {
                List(shown) { lookup in
                    HStack(spacing: 8) {
                        Image(systemName: lookup.blocked ? "hand.raised.fill" : "checkmark")
                            .foregroundStyle(lookup.blocked ? Color.red : Color.secondary)
                            .frame(width: 16)
                            .accessibilityLabel(lookup.blocked ? "Blocked" : "Allowed")
                        Text(lookup.name).lineLimit(1).truncationMode(.middle).help(lookup.name)
                        Spacer(minLength: 4)
                        if lookup.count > 1 {
                            Text(lookup.count.formatted()).foregroundStyle(.secondary).monospacedDigit()
                        }
                        Button(lookup.blocked ? "Allow" : "Block") {
                            if lookup.blocked { model.allow(lookup.name) } else { model.block(lookup.name) }
                        }
                        .controlSize(.small)
                    }
                    .font(.callout)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
            Toggle("Show blocked only", isOn: $blockedOnly)
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        }
    }
}

private struct RulesTab: View {
    @ObservedObject var model: AppModel
    @ViewState private var entry = ""
    @ViewState private var invalid = false

    private var rules: [(name: String, allow: Bool)] {
        (model.settings.allowed.map { ($0, true) } + model.settings.blocked.map { ($0, false) }).sorted { $0.0 < $1.0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Domain", text: $entry, prompt: Text("example.com"))
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: entry) { invalid = false }
                Button("Allow") { add(allow: true) }.disabled(entry.isEmpty)
                Button("Block") { add(allow: false) }.disabled(entry.isEmpty)
            }
            .padding(.horizontal, 16)
            Text(invalid ? "Enter a domain such as example.com." : "Rules also cover subdomains and override the blocklist.")
                .font(.caption)
                .foregroundStyle(invalid ? Color.red : Color.secondary)
                .padding(.horizontal, 16)
            if rules.isEmpty {
                ContentUnavailableView("No Rules", systemImage: "slider.horizontal.3",
                                       description: Text("If a site breaks, allow its domain here."))
            } else {
                List(rules, id: \.name) { rule in
                    HStack {
                        Text(rule.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(rule.allow ? "Allowed" : "Blocked").foregroundStyle(.secondary)
                        Button { model.removeRule(rule.name) } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove \(rule.name)")
                            .help("Remove rule")
                    }
                    .font(.callout)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func add(allow: Bool) {
        if model.setRule(entry, allow: allow) { entry = "" } else { invalid = true }
    }
}

private struct ListTab: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("Domains", value: model.listCount.formatted())
            LabeledContent("Last updated", value: model.settings.listUpdated?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
            LabeledContent("Sources") {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(ListSource.all, id: \.name) { Link($0.name, destination: $0.homepage) }
                }
            }
            HStack {
                Button("Update Now") { Task { await model.updateList() } }.disabled(model.updatingList)
                if model.updatingList { ProgressView().controlSize(.small) }
            }
            if let problem = model.listProblem {
                Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Text("Lists refresh once a day while Hush is on.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }
}
