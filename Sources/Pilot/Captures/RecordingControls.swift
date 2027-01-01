import AppKit
import PilotCore
import SwiftUI

// What shows while a recording counts down and runs (spec `loom-recording.html`, after Loom's): the count down big in
// the middle of the recorded display, and the control bar at its bottom left. The control bar is the window the stream
// leaves out, so it is visible while recording and never in the video; the count down is gone before the stream starts.

/// The count down: its number big in a dark circle, and the key that cancels it (the tap takes Escape while it counts).
struct RecordingCountdown: View {
    let recorder: Recorder

    var body: some View {
        VStack(spacing: 14) {
            if case .counting(let n) = recorder.phase {
                Text("\(n)").font(.system(size: 96, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(.white)
                    .frame(width: 180, height: 180)
                    .background(Circle().fill(Color.black.opacity(0.62)))
                    .overlay { Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1) }
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.snappy, value: n)
            }
            Text("Press Escape to cancel").styleText(\.caption).foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Capsule().fill(Color.black.opacity(0.62)))
        }
        .padding(8)
    }
}

/// The control bar: Stop with the time under it, Pause or Resume, Restart, Delete, and the camera on or off when the
/// recording has one. Restart and Delete ask once more: a second click within 3 s does it. Dragged by any spot that is
/// not a button.
struct RecordingControlBar: View {
    let recorder: Recorder
    /// The button waiting on its second click, for a render.
    @State var armed: Armed? = nil
    @State private var disarm: Task<Void, Never>?

    enum Armed: Equatable { case restart, delete }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(spacing: 6) {
            Capsule().fill(Color.white.opacity(0.35)).frame(width: 18, height: 4).padding(.top, 2).help("Drag to move")
            Button { recorder.stop() } label: {
                RoundedRectangle(cornerRadius: 3).fill(.white).frame(width: 12, height: 12)
                    .frame(width: 34, height: 34).background(Circle().fill(Color.red))
            }
            .buttonStyle(.plain).help(counting ? "Cancel (Esc)" : "Stop and save")
            TimelineView(.animation(minimumInterval: 0.5, paused: recorder.phase != .recording)) { _ in
                Text(time).font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(.white)
            }
            Divider().overlay(Color.white.opacity(0.2)).frame(width: 26)
            button(recorder.phase == .paused ? "play.fill" : "pause.fill", recorder.phase == .paused ? "Resume" : "Pause",
                   enabled: recorder.phase == .recording || recorder.phase == .paused) { recorder.pauseOrResume() }
            confirming(.restart, "arrow.counterclockwise", "Throw this recording away and start again after the countdown") { recorder.restart() }
            confirming(.delete, "trash", "Throw this recording away. Nothing is saved") { recorder.discard() }
            if recorder.hasBubble {
                button(recorder.cameraOn ? "video.fill" : "video.slash.fill", recorder.cameraOn ? "Camera off" : "Camera on") {
                    recorder.toggleCamera()
                }
            }
        }
        .padding(.horizontal, 7).padding(.vertical, 8)
        .background(Color(white: 0.11).opacity(0.94), in: shape)
        .overlay { shape.strokeBorder(Color.white.opacity(0.14)) }
        .modifier(RecordingDrag())
    }

    /// Nothing is recorded yet: Stop then cancels.
    private var counting: Bool { if case .counting = recorder.phase { true } else { recorder.phase == .starting } }

    private var time: String {
        switch recorder.phase {
        case .recording, .paused: RecordingClock.label(recorder.clock.elapsed(at: Recorder.now()))
        default: RecordingClock.label(0)
        }
    }

    private func button(_ symbol: String, _ help: String, enabled: Bool = true, tint: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 32, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.4).help(help)
    }

    /// A button that acts on its second click: the first turns it red with "again?" for 3 s.
    private func confirming(_ which: Armed, _ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 1) {
            button(symbol, armed == which ? "Click again to confirm" : help, tint: armed == which ? .red : .white) {
                disarm?.cancel()
                if armed == which {
                    armed = nil
                    action()
                } else {
                    armed = which
                    disarm = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(3))
                        if !Task.isCancelled { armed = nil }
                    }
                }
            }
            if armed == which { Text("again?").font(.system(size: 9, weight: .semibold)).foregroundStyle(.red) }
        }
        .background { if armed == which { RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.18)) } }
    }
}
