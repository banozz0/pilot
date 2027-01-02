import AppKit
import PilotCore
import SwiftUI

/// What Tools › Captures asks for and shows on its own.
@MainActor @Observable
final class CapturesPageState {
    enum Popup: String, Identifiable {
        case keys, options, recording, camera, talk
        var id: String { rawValue }
        /// The one a link or a search for `place` opens.
        init?(_ place: AppSection) {
            switch place {
            case .captureKeys: self = .keys
            case .captureOptions: self = .options
            case .recording, .recordingQuality: self = .recording
            default: return nil
            }
        }
    }
    var popup: Popup?
    /// The newest captures and recordings; nil until they are read.
    private(set) var newest: [CaptureHistory.Entry]?
    /// Sharp on the page's tiles, wider than History's.
    let thumbnails = HistoryThumbnails(pixels: 512), camera = CameraPictures()

    static let most = 6

    func read(_ history: CaptureHistoryStore) async {
        let now = Array(await history.entries().prefix(Self.most))
        if now != newest { newest = now }
    }
}

/// Tools › Captures (spec `capture.html`, Q157; two halves since Sven's pick of 2027-01-01, Q945): pictures on the left,
/// recordings on the right, each with its keys, what it does every day and its folder, and the last captures under both. What is set once
/// is in popups. A setting a search found is on the front or in the popup `homes` names.
struct CapturesPage: View {
    @Environment(AppWindowModel.self) private var window: AppWindowModel?
    @Environment(\.blockLanding) private var landing
    @Environment(\.landingRing) private var ring
    let store: CaptureSettingsStore
    let history: CaptureHistoryStore
    @State private var state = CapturesPageState()

    init(store: CaptureSettingsStore = .shared, history: CaptureHistoryStore = .shared) {
        (self.store, self.history) = (store, history)
    }

    /// What each row does, the ⓘ's words.
    enum Info {
        static let menu = "Where you see Capture's own item: in the macOS menu bar, the top bar or both. Click it to see every capture with its key. While you record, it shows the time, with Stop and Pause."
        static let hideIcons = "Leaves the desktop icons out of captures and recordings. The desktop itself stays as it is."
        static let afterCapture = "What happens once a capture or a recording is saved. Pilot can show a thumbnail, open the editor (the video editor for a recording), or only copy it. Press a corner or the middle of the first picture to choose where the thumbnail shows."
        static let autoScroll = "Pilot scrolls the page for you in a scrolling capture. Move the pointer off the page or scroll yourself to take over. Done or Return keeps what you have so far, and Cancel or Esc throws it away. When this is off, you scroll yourself."
        static let talkRecords = "Records the screen you are on, without sound, from the start to the end. The recording is saved with your other recordings, and your words end with where the file is."
        static let talkByVoice = "Say “Hey Pilot, mark up” to start. It needs a speech model, from Voice › Dictation. Pilot keeps the microphone open while this is on and your screen is unlocked. Everything it hears stays on this Mac, and none of it is saved. Music can sound worse in Bluetooth headphones while the microphone is open."
        static let delay = "How long After a delay counts down before the screen freezes."
        static let sound = "What a recording hears: nothing, the sound of your Mac, the microphone or both."
        static let countdown = "How long Pilot counts down before a recording starts. Press Escape to cancel. You can also change this from the gear on the recording toolbar."
        static let cameraBackground = "What is behind you in the camera bubble or window: your room, your room blurred, or a picture. Pilot works this out on your Mac, and only while the camera is on."
        static let cameraPicture = "The picture behind you when Background is Your picture. If you haven't picked one, or it is gone, your room is blurred."
        static let cameraFilter = "Colours the whole camera picture: black and white, or warm."
        static let bubbleShape = "The shape of the camera bubble in a screen recording. Drag the bubble near an edge and it snaps to it."
        static let quality = "How sharp a recording is. Higher keeps more detail and makes a bigger file."
        static let resolution = "Retina pixels records every pixel of a Retina screen. 1x records at half that, so the file is smaller."
        static let frameRate = "How many frames a second. 60 is smoother, and 30 makes a smaller file."
        static let showClicks = "Draws a ring around each click in new recordings, in the video you share or export, so people see where you clicked. You can turn it on or off for one recording with Click ring in the video editor."
        static let capturesFolder = "Captures are saved here. Show opens the folder, Change picks another one, and Default goes back to ~/Pictures/Pilot."
        static let recordingsFolder = "Recordings are saved here. Show opens the folder, Change picks another one, and Default goes back to ~/Movies/Pilot."
    }

    /// Where each of the page's settings is, by its `pilot` name.
    enum Home: Equatable { case front, history, popup(CapturesPageState.Popup) }
    static let homes: [String: Home] = [
        "capture.afterCapture": .front, "capture.thumbnailPlace": .front, "capture.folder": .front, "capture.audio": .front, "capture.recordingsFolder": .front,
        "capture.hideDesktopIcons": .popup(.options), "capture.autoScroll": .popup(.options), "capture.delay": .popup(.options),
        "capture.talkRecords": .popup(.talk), "capture.talkByVoice": .popup(.talk),
        "capture.countdown": .popup(.recording), "capture.showClicks": .popup(.recording), "capture.recordQuality": .popup(.recording),
        "capture.recordResolution": .popup(.recording), "capture.recordFPS": .popup(.recording),
        "capture.cameraBackground": .popup(.camera), "capture.cameraPicture": .popup(.camera), "capture.cameraFilter": .popup(.camera), "capture.bubbleShape": .popup(.camera),
        "capture.historyCap": .history,
        // Set where they are used: the recording toolbar, the camera's bubble and the capture editor.
        "capture.recordMode": .front, "capture.bubbleSize": .front, "capture.everyCaptureLook": .front,
    ]

    var body: some View {
        DrawnCapturesHost(store: store, history: history, state: state, ringed: ring)
            .sheet(item: $state.popup) { CapturesPopup(popup: $0, store: store, pictures: state.camera).pilotSheet() }
            .onChange(of: landing?.place, initial: true) {
                guard let landing, let popup = landing.place.flatMap(CapturesPageState.Popup.init) else { return }
                state.popup = popup
                landing.landed()
            }
            .onChange(of: ring, initial: true) {
                switch ring.flatMap({ Self.homes[$0] }) {
                case .popup(let popup): state.popup = popup
                case .history: window?.pick(.captureHistory, of: .captures)
                case .front, nil: break
                }
            }
            .onDisappear { state.popup = nil }
    }

    /// The keys on the front; the rest are in More keys.
    static let frontKeys = 4

    static let keys: [(id: String, title: String)] = [
        ("captures.tool", "Capture tool"), ("captures.area", "Area"), ("captures.activeWindow", "Window"), ("captures.fullscreen", "Full screen"),
        ("captures.scrolling", "Scrolling"), ("captures.scrollingUp", "Scrolling, upward"),
        ("captures.ocr", "Read text and QR codes"),
        ("captures.subject", "A subject, background removed"), ("captures.pickColour", "Pick a colour"),
        ("captures.repeatArea", "The last area again"), ("captures.delayed", "After a delay"),
        ("captures.editLast", "Edit the last capture"),
    ]

    static let recordKeys: [(id: String, title: String)] = [
        ("captures.screenRecording", "Record, and stop"), ("captures.pauseRecording", "Pause and resume"),
    ]
    static let talkKey = (id: "captures.talkMarkup", title: "Talk and mark up")

    static let talkNote = "Press the key and talk, and drag with the mouse to draw on the screen. When you want to use your apps, press Click on the toolbar; Draw brings the pen back. Press the key again and Pilot pastes your words and the pictures where you type."

    static let note = "Press a capture key and Pilot freezes the screen, then takes the capture."
    static let recordNote = "Pick a screen, a window or an area, and Pilot records it as an .mp4. You see the time on Capture's item or in the top bar, with Stop and Pause."
    static let cameraNote = "Turn the camera on from the recording toolbar. It is off each time the toolbar opens."
}
