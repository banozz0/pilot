import Foundation
import PilotCore

extension SettingsSchema {
    /// Read aloud's voice, speed and media on its page in Extras (story 190): a voice by its identifier, or automatic.
    func registerSpeech(_ speech: ReadAloudSettings) {
        register([
            .text(ReadAloudSettings.voiceKey, "Read aloud voice", note: "Takes automatic, a voice id, or kokoro/<name> once Kokoro is downloaded.", page: "readAloud", standard: Self.automatic,
                  read: { speech.voiceID.isEmpty ? Self.automatic : speech.voiceID },
                  write: { word throws(ControlError) in
                      if word == Self.automatic {
                          speech.voiceID = ""
                          return
                      }
                      guard speech.voices.contains(where: { $0.id == word }) else {
                          throw ControlError(.badValue, "\(word) is no installed voice: automatic, or an id from Extras › Read aloud (kokoro/af_heart once Kokoro is downloaded)")
                      }
                      speech.voiceID = word
                  }),
            .number(ReadAloudSettings.rateKey, "Read aloud's speed", page: "readAloud", range: ReadAloudSettings.rates,
                    standard: ReadAloudSettings.standardRate, read: { speech.rate }, write: { speech.rate = $0 }),
            .bool(ReadAloudSettings.mediaKey, "Pause media while reading aloud", note: "It plays again after.", page: "readAloud", standard: true,
                  read: { speech.pausesMedia }, write: { speech.pausesMedia = $0 }),
        ])
    }

    private static let automatic = "automatic"

    /// The apps where Hyper+drag shows no selection pill (Sven Q215), on AI › Setup's keys.
    func registerSelection(_ tools: SelectionTools) {
        register([
            .text(SelectionPill.skipKey, "Apps without the selection pill", note: "Hyper+drag shows no pill there. Separate bundle ids with commas.", page: "aiKeys",
                  standard: SelectionPill.standardSkip.joined(separator: ","),
                  read: { tools.skipped.joined(separator: ",") },
                  write: { tools.skipped = $0.split(separator: ",").map(String.init) }),
        ])
    }
}
