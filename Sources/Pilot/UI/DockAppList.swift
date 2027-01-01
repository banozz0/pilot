import PilotCore
import SwiftUI

/// Every installed app the dock does not hold, in a popup with a search: a press or Return adds it.
struct DockAppList: View {
    @Environment(\.style) private var style
    let held: Set<String>
    let pick: ((name: String, bundle: String)) -> Void
    @State private var apps: [(name: String, bundle: String)]?
    @State private var search = ""
    @State private var at = 0
    @FocusState private var typing: Bool

    private var found: [(name: String, bundle: String)] {
        let words = search.trimmingCharacters(in: .whitespaces)
        return (apps ?? []).filter { !held.contains($0.bundle) && (words.isEmpty || $0.name.localizedCaseInsensitiveContains(words)) }
    }

    var body: some View {
        let found = found
        VStack(spacing: 8) {
            TextField("Search apps", text: $search).pilotField().focused($typing)
                .onSubmit { if found.indices.contains(at) { pick(found[at]) } }
                .onKeyPress(.downArrow) { at = min(at + 1, max(0, found.count - 1)); return .handled }
                .onKeyPress(.upArrow) { at = max(0, at - 1); return .handled }
                .onChange(of: search) { at = 0 }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(found.enumerated()), id: \.element.bundle) { i, app in
                            Button { pick(app) } label: {
                                AppLabel(name: app.name, bundle: app.bundle, size: 20, spacing: 9).lineLimit(1)
                                    .foregroundStyle(style.color(\.text)).frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 8).frame(height: 30)
                                    .background(style.color(\.raised).opacity(i == at ? 1 : 0), in: .rect(cornerRadius: 6)).contentShape(.rect)
                            }
                            .buttonStyle(.plain).id(app.bundle).onHover { if $0 { at = i } }
                        }
                    }
                }
                .onChange(of: at) { if found.indices.contains(at) { proxy.scrollTo(found[at].bundle) } }
            }
            .overlay { if apps != nil, found.isEmpty { Text("No app by that name").styleText(\.caption).foregroundStyle(style.color(\.text3)) } }
        }
        .frame(width: 280, height: 340).padding(12)
        .onAppear { typing = true }
        .task { apps = await AppsModule.pickableAppsOffMain() }
    }
}
