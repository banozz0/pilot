import AppKit
import PilotCore
import SwiftUI

/// Voice's words and replacements (Q598): the words Whisper spells as written, as chips with ×, and heard → written pairs, each with
/// a field that adds one at its foot.
struct DictationWordsCard: View {
    @Environment(\.style) private var style
    let vocabulary: DictationVocabulary
    let models: SpeechModels
    /// Side by side.
    let across: Bool
    @State private var word = ""
    @State private var heard = ""
    @State private var written = ""
    static let least: CGFloat = 248

    var body: some View {
        let layout = across ? AnyLayout(HStackLayout(alignment: .top, spacing: 36)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
        layout {
            words.frame(maxWidth: across ? 348 : .infinity)
            replacements.frame(maxWidth: .infinity)
        }
        .padding(.horizontal, DrawnParts.side).padding(.bottom, 16)
        .frame(maxWidth: .infinity, minHeight: Self.least, alignment: .topLeading)
        .styleSurface(\.card)
    }

    private func head(_ symbol: String, _ title: String, _ info: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(style.font(\.icon)).foregroundStyle(style.color(\.text3)).frame(width: 20).accessibilityHidden(true)
            Text(title).styleText(\.title).foregroundStyle(style.color(\.text)).accessibilityAddTraits(.isHeader)
            InfoMark(text: info)
        }
        .frame(height: style.points(44))
    }

    private func isBlank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespaces).isEmpty }

    private var words: some View {
        VStack(alignment: .leading, spacing: 10) {
            head("character.book.closed", "Words", VoicePage.Info.words)
            if !vocabulary.taught.words.isEmpty {
                Flow(spacing: 8, lineSpacing: 8) {
                    ForEach(vocabulary.taught.words, id: \.self) { word in DictationChip(text: word) { vocabulary.forget(word: word) } }
                }
            }
            if let deaf = models.active?.choice.deaf {
                Text("\(deaf), in use now, doesn't read this list.").styleText(\.caption).foregroundStyle(style.color(\.text3)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                TextField("Add a word", text: $word, prompt: Text("Add a word")).pilotField().onSubmit(learn)
                Button("Add", action: learn).buttonStyle(.pilot).disabled(isBlank(word)).accessibilityLabel("Add the word")
            }
        }
    }

    private var replacements: some View {
        VStack(alignment: .leading, spacing: 0) {
            head("arrow.left.arrow.right", AppSection.voiceReplacements.title, VoicePage.Info.replacements)
            ForEach(vocabulary.taught.replacements, id: \.self) { pair in
                HStack(spacing: 12) {
                    Text(pair.heard).foregroundStyle(style.color(\.text2)).frame(maxWidth: .infinity, alignment: .leading)
                    arrow
                    Text(pair.written).frame(maxWidth: .infinity, alignment: .leading)
                    Button { vocabulary.forget(pair) } label: { Image(systemName: "xmark").font(style.font(\.caption)).frame(width: 20, height: 20).contentShape(.rect) }
                        .buttonStyle(.plain).foregroundStyle(style.color(\.text3)).accessibilityLabel("Remove \(pair.heard)")
                }
                .styleText(\.body).frame(minHeight: 33)
            }
            Spacer(minLength: 10)
            HStack(spacing: 10) {
                TextField("Heard", text: $heard, prompt: Text("heard…")).pilotField()
                arrow
                TextField("Written", text: $written, prompt: Text("write…")).pilotField().onSubmit(replace)
                Button("Add", action: replace).buttonStyle(.pilot).disabled(isBlank(heard) || isBlank(written)).accessibilityLabel("Add the replacement")
            }
        }
    }

    private var arrow: some View { Image(systemName: "arrow.right").font(style.font(\.caption)).foregroundStyle(style.color(\.text3)).accessibilityHidden(true) }

    private func learn() {
        vocabulary.learn(word)
        word = ""
    }
    private func replace() {
        guard !isBlank(heard), !isBlank(written) else { return }
        vocabulary.replace(heard, with: written)
        (heard, written) = ("", "")
    }
}

extension SpeechChoice {
    /// Its name when it reads no word list, as only Whisper takes one.
    var deaf: String? { [.parakeetUltra, .parakeetV3].contains(self) ? name : nil }
}

/// The keys for the last take, and the last 20 takes: what Pilot typed, and under it his own words as the model wrote them
/// where the two differ. A press on one of his words asks what it should be, then learns it or always replaces it. Clear
/// empties the list.
struct DictationTakesPopup: View {
    @Environment(\.style) private var style
    @Environment(\.ink) private var ink
    let takes: DictationTakes
    let vocabulary: DictationVocabulary
    let models: SpeechModels

    var body: some View {
        SettingsPopup(title: AppSection.voiceTakes.title, detail: VoicePage.Info.takes, symbol: "clock.arrow.circlepath", size: CGSize(width: 680, height: 570), trailing: { EmptyView() }) {
            VStack(alignment: .leading, spacing: 12) {
                PopupCard {
                    key("Put back what I said", VoicePage.Info.asSpoken, DictationModule.asSpokenID, first: true)
                    key("Paste last take", VoicePage.Info.pasteLast, DictationModule.pasteLastID)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if takes.takes.isEmpty { FinePrint(text: VoicePage.Info.noTakes) }
                        ForEach(takes.takes) { take in row(take) }
                    }
                }
                .fadesAtEdges()
            }
        } foot: {
            if !takes.takes.isEmpty { Button("Clear") { takes.clear() }.buttonStyle(.pilot).accessibilityLabel("Clear the recent takes") }
        }
    }

    private func key(_ title: String, _ info: String, _ action: String, first: Bool = false) -> some View {
        BlockRow(first: first) {
            HStack(spacing: 6) { Text(title); InfoMark(text: info) }.frame(maxWidth: .infinity, alignment: .leading)
            BindKey(action: action)
        }
    }

    private func row(_ take: DictationTake) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Self.line(take)).styleText(\.caption).foregroundStyle(style.color(\.text3))
            if let typed = take.typed {
                Text(typed.isEmpty ? "Nothing was typed" : typed).foregroundStyle(style.color(typed.isEmpty ? \.text3 : \.text)).textSelection(.enabled)
                Text("You said").styleText(\.caption).foregroundStyle(style.color(\.text3)).padding(.top, 2)
            }
            Flow(spacing: 4, lineSpacing: 2) {
                ForEach(Array(Self.words(take.text).enumerated()), id: \.offset) { _, word in
                    TakeWord(word: word, vocabulary: vocabulary, deaf: models.active?.choice.deaf)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ink.raised, in: .rect(cornerRadius: ink.radius(8), style: .continuous))
    }

    /// "18:41 · 12 s · Whisper large-v3 turbo · Messages".
    static func line(_ take: DictationTake, model: Bool = true) -> String {
        [take.at.formatted(date: .omitted, time: .shortened), take.seconds.map { "\(Int($0.rounded())) s" }, model ? take.model : nil, take.app]
            .compactMap(\.self).joined(separator: " · ")
    }

    static func words(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }
}

/// One word of a take: a click opens what it should be, with Learn the word and Always replace.
private struct TakeWord: View {
    @Environment(\.style) private var style
    let word: String
    let vocabulary: DictationVocabulary
    /// The model in use, when it reads no word list.
    let deaf: String?
    @State private var fixing = false
    @State private var written = ""

    /// The word without the punctuation around it: "cloud," is cloud.
    private var bare: String { word.trimmingCharacters(in: .punctuationCharacters.union(.symbols)) }

    var body: some View {
        Button { written = bare; fixing = true } label: { Text(word).foregroundStyle(style.color(\.text)) }
            .buttonStyle(.plain)
            .popover(isPresented: $fixing, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text(bare).foregroundStyle(style.color(\.text2))
                        Image(systemName: "arrow.right").font(style.font(\.caption)).foregroundStyle(style.color(\.text3))
                        TextField("Written", text: $written).pilotField().frame(width: 160).onSubmit(replace)
                    }
                    HStack(spacing: 8) {
                        Button("Learn the word") { vocabulary.learn(written); fixing = false }.buttonStyle(.pilot)
                            .disabled(deaf != nil).help(deaf.map { "\($0) doesn't read the word list" } ?? "")
                        Button("Always replace", action: replace).buttonStyle(.pilotPrimary).disabled(written == bare)
                    }
                }
                .padding(14)
            }
            .accessibilityHint("Fix this word")
    }

    private func replace() {
        vocabulary.replace(bare, with: written)
        fixing = false
    }
}

/// A word as a chip with its ×.
private struct DictationChip: View {
    @Environment(\.style) private var style
    let text: String
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(text).styleText(\.body)
            Button(action: remove) { Image(systemName: "xmark").font(style.font(\.caption)) }
                .buttonStyle(.plain).foregroundStyle(style.color(\.text3)).accessibilityLabel("Remove \(text)")
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(style.color(\.raised), in: Capsule())
        .overlay { Capsule().strokeBorder(style.color(\.line2)) }
    }
}
