import Foundation
import PilotCore

extension ControlVerbs {
    /// `pilot open`: Pilot's window on a page or a part of one, by the names pilot://open takes, old names included.
    func registerPages(_ app: ControlActions) {
        func pages() -> [String] { AppPage.allCases.map(\.rawValue) }
        func parts() -> [JSONValue] { AppSection.allCases.map { .string($0.rawValue) } }
        let sections = SetupSection.allCases.map(\.rawValue)
        register(ControlVerb("open", help: "Opens Pilot's window on a page or a part of one; --where and --find only say where, opening nothing.",
                             usage: "pilot open <page|part|pilot://open link> [--section <\(sections.joined(separator: "|"))>] [--where] | pilot open --find <words>",
                             flags: [.init("section", help: "a System section: \(sections.joined(separator: ", "))"),
                                     .init("where", help: "say where the name or link lands from the tab bar (Tools › Captures), opening nothing", takesValue: false),
                                     .init("find", help: "Pilot's pages these words find, grouped under their tab path, with the parts and the settings (and their values) they found, best first, opening nothing"),
                                     // The agents' seam (settings-process T1): a test run's host spawns the settings process.
                                     .init("offscreen", help: "test runs only: open in the settings process, offscreen", takesValue: false),
                                     .init("close-after", help: "test runs only: the settings process closes its window after these seconds"),
                                     .init("link-check", help: "test runs only: one verb line the settings process sends through its link"),
                                     .init("sentinel", help: "test runs only: the key the settings process writes into its throwaway store"),
                                     .init("press", help: "test runs only: <key>=<value>, changed in the settings process's own store as a page's control changes it"),
                                     .init("edit", help: "test runs only: a store kept in a file or a blob (binds, rings, aliases, quicklinks, snippets, presets, widgets, bar, dock, dock-divider, dock-set, vocabulary, ai-commands, installed, editor, role, clip-tag, clip-ignore, clip-clear, clip-delete-tag), displays read or one turned on, in the settings process"),
                                     .init("record", help: "test runs only: the settings process presses Record, then stops it", takesValue: false),
                                     .init("spare", help: "test runs only: start the idle settings process an open adopts, no page", takesValue: false),
                                     .init("warm", help: "test runs only: what the launcher's open does, the idle process builds its window", takesValue: false)],
                             schema: { .object(["pages": .array(pages().map(JSONValue.string)), "parts": .array(parts()),
                                                "sections": .array(sections.map(JSONValue.string))]) },
                             index: { .object(["pages": .array(pages().map(JSONValue.string))]) }) { call throws(ControlError) in
            let args = call.arguments(switches: ["where", "offscreen", "record", "spare", "warm"])
            // The spare the real app starts a minute after launch (settings-process T3), started now: a test run's only.
            if args.has("spare") {
                guard isTestRun else { throw ControlError(.unknownFlag, "--spare is a test run's only") }
                do { return .object(["spare": .number(Double(try SettingsProcess.shared.startSpare(offscreen: args.has("offscreen"))))]) }
                catch { throw ControlError(.notReady, "no spare: \(error.localizedDescription)") }
            }
            if args.has("warm") {
                guard isTestRun else { throw ControlError(.unknownFlag, "--warm is a test run's only") }
                SettingsProcess.shared.mayOpen("a test run said so")
                return .object(["spare": SettingsProcess.shared.sparePid.map { .number(Double($0)) } ?? .null])
            }
            // Reads (simplify-pages T7): where a search, a name or a pilot://open link lands, the window left as it is.
            // A search answers Home's grouped results (pilot-ui-redesign T5): each page under its tab path, what `pilot
            // open` takes to open it, and the parts and settings found, each setting with its value, read after the match.
            if let words = args.value("find") {
                let schema = SettingsSchema.live
                return .array(SettingsSearch.grouped(words, settings: schema.sorted).map { group in
                    .object(["group": .string(group.path(count: PanelTabs.count)), "open": .string(group.page.rawValue),
                             "parts": .array(group.parts.map { .object(["title": .string($0.title), "open": .string($0.rawValue)]) }),
                             "settings": .array(group.settings.map { setting in
                                 .object(["key": .string(setting.key), "label": .string(setting.label),
                                          "value": (try? schema.get(setting.key)) ?? .null])
                             })])
                })
            }
            let name = try args.word(0, "page")
            if args.flags.contains("where") {
                let place = name.hasPrefix("pilot://") ? URL(string: name).flatMap(AppPlace.linked) : AppPlace.named(name)
                guard let place else { throw ControlError(.unknownPage, "\(name) lands nowhere: no page, part or old name") }
                return .string(place.tabPath(count: PanelTabs.count))
            }
            guard let place = AppPlace.named(name) else {
                throw ControlError(.unknownPage, "no page \(name); pages: \(pages().joined(separator: ", ")); pilot schema lists the parts")
            }
            let section = args.value("section")
            let setup = section.flatMap(SetupSection.init(rawValue:))
            if let section, setup == nil {
                throw ControlError(.unknownSection, "no section \(section); sections: \(sections.joined(separator: ", "))")
            }
            let seamFlags = SettingsProcess.Seam.openFlags.filter(args.has)
            if !seamFlags.isEmpty {
                guard isTestRun else { throw ControlError(.unknownFlag, "--\(seamFlags[0]) is a test run's only") }
                let seam = SettingsProcess.Seam(offscreen: args.has("offscreen"), closeAfter: args.value("close-after").flatMap(Double.init),
                                                linkCheck: args.value("link-check"), sentinel: args.value("sentinel"), press: args.value("press"),
                                                edit: args.value("edit"), record: args.has("record"))
                do {
                    let pid = try SettingsProcess.shared.open(place, setup: setup, seam: seam)
                    return .object(["opened": .string(place.path), "pid": .number(Double(pid))])
                } catch { throw ControlError(.notReady, "settings process not spawned: \(error.localizedDescription)") }
            }
            app.open(place, setup)
            return .string("opened \(place.path)")
        })
    }

}
