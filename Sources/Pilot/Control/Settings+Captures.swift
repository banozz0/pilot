import Foundation
import PilotCore

extension SettingsSchema {
    /// Tools › Captures (spec `capture.html`): Pilot's two folders (empty meaning the standard one, `~/Pictures/Pilot`,
    /// `~/Movies/Pilot`) and how a recording sounds, counts down and shows clicks.
    func registerCaptures(_ store: CaptureSettingsStore) {
        func folder(_ kind: CaptureKind) -> SettingKey {
            .text(kind == .capture ? "capture.folder" : "capture.recordingsFolder", kind == .capture ? "Captures folder" : "Recordings folder",
                  page: kind == .capture ? "captures" : "recording", standard: CaptureSettings.default.folder(kind).path(percentEncoded: false),
                  read: { store.folder(kind).path(percentEncoded: false) }, write: { path throws(ControlError) in
                      let picked = path.isEmpty ? nil : try Self.folder(path)
                      if kind == .capture { store.settings.capturesFolder = picked } else { store.settings.recordingsFolder = picked }
                  })
        }
        register([
            folder(.capture),
            folder(.recording),
            .choice("capture.audio", "Recording sound", page: "recording", CaptureSettings.Audio.allCases, standard: CaptureSettings.default.audio,
                    read: { store.settings.audio }, write: { store.settings.audio = $0 }),
            .choice("capture.countdown", "Count down first", note: "How many seconds Pilot counts down before a recording starts.", page: "recordingQuality", CaptureBox.timers.map(String.init),
                    standard: String(CaptureSettings.default.countdown),
                    read: { String(store.settings.countdown) }, write: { store.settings.countdown = Int($0) ?? store.settings.countdown }),
            .choice("capture.recordQuality", "Recording quality", page: "recordingQuality", CaptureSettings.RecordQuality.allCases,
                    standard: CaptureSettings.default.recordQuality,
                    read: { store.settings.recordQuality }, write: { store.settings.recordQuality = $0 }),
            .choice("capture.recordResolution", "Recording resolution", page: "recordingQuality", CaptureSettings.RecordResolution.allCases,
                    standard: CaptureSettings.default.recordResolution,
                    read: { store.settings.recordResolution }, write: { store.settings.recordResolution = $0 }),
            .choice("capture.recordFPS", "Recording frames a second", page: "recordingQuality", ["30", "60"], standard: String(CaptureSettings.default.recordFPS),
                    read: { String(store.settings.recordFPS) }, write: { store.settings.recordFPS = Int($0) ?? store.settings.recordFPS }),
            // The recording toolbar's choices (spec `loom-recording.html`); the camera's and mic's devices are per Mac.
            .choice("capture.recordMode", "What the recording toolbar opens on", page: "captures", CaptureSettings.RecordMode.allCases.filter { $0 != .camera },
                    standard: CaptureSettings.default.recordMode,
                    read: { store.settings.recordMode }, write: { store.settings.recordMode = $0 }),
            .choice("capture.bubbleSize", "Camera bubble size", page: "captures", CaptureSettings.BubbleSize.allCases,
                    standard: CaptureSettings.default.bubbleSize,
                    read: { store.settings.bubbleSize }, write: { store.settings.bubbleSize = $0 }),
            .choice("capture.cameraBackground", "Camera background", page: "captureCamera", CaptureSettings.CameraBackground.allCases,
                    standard: CaptureSettings.default.cameraBackground,
                    read: { store.settings.cameraBackground }, write: { store.settings.cameraBackground = $0 }),
            .text("capture.cameraPicture", "Camera background picture", note: "Used when the camera background is Your picture. Leave it empty for none.", page: "captureCamera", standard: "",
                  read: { store.settings.cameraPicture ?? "" }, write: { path throws(ControlError) in
                      guard !path.isEmpty else { store.settings.cameraPicture = nil; return }
                      let full = (path as NSString).expandingTildeInPath
                      guard full.hasPrefix("/"), MarkupRenderer.readPicture(URL(filePath: full), side: 64) != nil else {
                          throw ControlError(.badValue, "\(path) is no picture: give the full path (or ~/…) of an image file")
                      }
                      store.settings.cameraPicture = full
                  }),
            .choice("capture.cameraFilter", "Camera filter", page: "captureCamera", CaptureSettings.CameraFilter.allCases,
                    standard: CaptureSettings.default.cameraFilter,
                    read: { store.settings.cameraFilter }, write: { store.settings.cameraFilter = $0 }),
            .choice("capture.bubbleShape", "The camera bubble's shape", page: "captureCamera", CaptureSettings.BubbleShape.allCases,
                    standard: CaptureSettings.default.bubbleShape,
                    read: { store.settings.bubbleShape }, write: { store.settings.bubbleShape = $0 }),
            .bool("capture.showClicks", "Show clicks in recordings", page: "recordingQuality", standard: CaptureSettings.default.showClicks,
                  read: { store.settings.showClicks }, write: { store.settings.showClicks = $0 }),
            .choice("capture.delay", "Capture delay", note: "How many seconds a delayed capture waits.", page: "captureOptions", ["3", "5", "10"],
                    standard: String(CaptureSettings.default.delay),
                    read: { String(store.settings.delay) }, write: { store.settings.delay = Int($0) ?? store.settings.delay }),
            .bool("capture.autoScroll", "Scrolling captures: Pilot scrolls for you", page: "captureOptions", standard: CaptureSettings.default.autoScroll,
                  read: { store.settings.autoScroll }, write: { store.settings.autoScroll = $0 }),
            .bool("capture.talkRecords", "Talk and mark up also records the screen", page: "captureTalk", standard: CaptureSettings.default.talkRecords,
                  read: { store.settings.talkRecords }, write: { store.settings.talkRecords = $0 }),
            .bool("capture.talkByVoice", "Start Talk and mark up by voice", note: "Keeps the microphone open.", page: "captureTalk", standard: CaptureSettings.default.talkByVoice, confirms: true,
                  read: { store.settings.talkByVoice }, write: { store.settings.talkByVoice = $0 }),
            .bool("capture.hideDesktopIcons", "Hide desktop icons in captures and recordings", page: "captureOptions", standard: CaptureSettings.default.hideDesktopIcons,
                  read: { store.settings.hideDesktopIcons }, write: { store.settings.hideDesktopIcons = $0 }),
            .choice("capture.afterCapture", "After a capture", page: "captures", CaptureSettings.AfterCapture.allCases,
                    standard: CaptureSettings.default.afterCapture,
                    read: { store.settings.afterCapture }, write: { store.settings.afterCapture = $0 }),
            .choice("capture.thumbnailPlace", "Where the thumbnail shows", page: "captures", CaptureSettings.ThumbnailPlace.allCases,
                    standard: CaptureSettings.default.thumbnailPlace,
                    read: { store.settings.thumbnailPlace }, write: { store.settings.thumbnailPlace = $0 }),
            .text("capture.everyCaptureLook", "Look for every capture", note: "Pilot frames the copy of every capture in this look. Leave it empty for none.", page: "captures", standard: "",
                  read: { BackdropLibrary.shared.everyCapture?.name ?? "" }, write: { name throws(ControlError) in
                      if name.trimmingCharacters(in: .whitespaces).isEmpty { return BackdropLibrary.shared.setEveryCapture(nil) }
                      guard let look = BackdropPreset.find(name, in: BackdropLibrary.shared.presets) else {
                          throw ControlError(.badValue, "no look is called \(name): " + BackdropLibrary.shared.looks.map(\.name).joined(separator: ", "))
                      }
                      BackdropLibrary.shared.setEveryCapture(look)
                  }),
            .choice("capture.historyCap", "History size limit", note: "In GB. 0 keeps everything.", page: "captureHistory", CaptureHistory.caps.map(String.init),
                    standard: "0", read: { String(CaptureHistoryStore.shared.capGB) },
                    write: { CaptureHistoryStore.shared.capGB = Int($0) ?? CaptureHistoryStore.shared.capGB }),
        ])
    }
}
