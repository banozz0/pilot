import PilotCore
import SwiftUI

/// Extras › Keep awake (System's card until Q821; card agent-bo-95422801): its switch, how long it stays on, the times it
/// offers, and its two keys.
struct KeepAwakePage: View {
    @Environment(\.ink) private var ink
    var awake: KeepAwake = .shared

    var body: some View {
        KitLanding {
            KitPage(intro: SmallTool.keepAwake.what, info: "Quitting Pilot lets your Mac sleep again. You can also pick a time from the Keep awake item in your menu bar.") {
                ExtraHead(tool: .keepAwake)
                KitBlock(title: "Keep awake", symbol: SmallTool.keepAwake.symbol) {
                    BlockRow(first: true) {
                        Image(systemName: awake.isOn ? "cup.and.saucer.fill" : "moon.zzz").font(ink.ui(20))
                            .foregroundStyle(awake.isOn ? ink.warnText : ink.muted).frame(width: 28).accessibilityHidden(true)
                        // The time left counts down by the minute while it shows, read now: the schedule's date is its minute's
                        // start, which read a minute too many.
                        TimelineView(.everyMinute) { _ in Text(awake.state(at: .now)).font(ink.ui(14, .semibold)) }.padding(.vertical, 8)
                        InfoMark(text: "While this is on, your screen and your Mac stay awake for the time you pick below.")
                        Spacer()
                        Toggle("Keep awake", isOn: Bindable(awake).switchedOn).toggleStyle(.pilotSwitch)
                    }
                    BlockRow {
                        // Under its label: the times are too many to sit beside it in a column (GitHub issue 4).
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) { Text("For"); InfoMark(text: "How long Keep awake stays on before your Mac may sleep again.") }
                            KeepAwakeTimePicker(times: awake.times, picked: awake.length) { awake.select($0) }
                        }
                        .padding(.vertical, 8)
                    }
                    KeepAwakeTimesEditor(awake: awake)
                    if let problem = awake.problem { BlockRow { FinePrint(text: problem, color: ink.red) } }
                }
                KitBlock(title: "Keys", symbol: "keyboard") {
                    BlockRow(first: true) {
                        Text("Keep awake on or off").frame(maxWidth: .infinity, alignment: .leading)
                        BindKey(action: "system.keepAwake")
                    }
                    BlockRow {
                        Told(title: "Lock when idle on or off", detail: "Turning it off keeps your Mac awake, so the screen doesn't lock until you turn it back on.")
                        BindKey(action: "system.idleLock")
                    }
                }
            }
        }
    }
}

/// Keep awake's times (GitHub issue 4): the bar menu's chips and For's picks, each with its ×, a field that adds one and
/// Reset while they differ from the shipped ones.
private struct KeepAwakeTimesEditor: View {
    typealias Length = KeepAwake.Length
    @Environment(\.ink) private var ink
    let awake: KeepAwake
    @State private var draft = ""
    /// Why the last word typed was refused.
    @State private var problem: String?

    var body: some View {
        BlockRow {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Times")
                    InfoMark(text: "The bar item's menu and For offer these: until off and up to \(Length.most) lengths from a minute to a day.")
                }
                Flow(spacing: 6, lineSpacing: 6) {
                    ForEach(awake.times, id: \.self) { time in
                        Chip(text: time.title, remove: awake.times.count > 1 ? { change(awake.times.filter { $0 != time }) } : nil)
                    }
                }
                HStack {
                    TextField("Add a time", text: $draft, prompt: Text("Add a time: 90m, 2h")).pilotField().onSubmit(add).frame(maxWidth: 200)
                    Button("Add", action: add).buttonStyle(.pilot)
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || awake.times.count >= Length.most)
                    if awake.times != Length.standard { Button("Reset") { change(Length.standard) }.buttonStyle(.pilot) }
                    Spacer(minLength: 0)
                }
                if let problem { FinePrint(text: problem, color: ink.red) }
            }
            .padding(.vertical, 8)
        }
    }

    private func add() {
        guard let time = Length(word: draft) else { return problem = Length.refused(draft) }
        if change(awake.times + [time]) { draft = "" }
    }

    /// The times changed, or why not under the field.
    @discardableResult private func change(_ times: [Length]) -> Bool {
        do throws(ControlError) { try awake.setTimes(times) } catch { problem = error.message; return false }
        problem = nil
        return true
    }
}
