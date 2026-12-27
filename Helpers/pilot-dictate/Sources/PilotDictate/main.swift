// pilot-dictate: Pilot's own dictation (story 194) in a process that lives only while it works, so Whisper's model and
// the audio engine leave with it. Pilot reads one line per event on stdout:
//   pilot-dictate download <folder> <model>     progress <0…1> while files arrive, then preparing; exit 0 once ready
//   pilot-dictate listen <folder> [--words] [--private] [--sound lower|mute]   listening once the microphone records, loaded once
//                                         the model is up, and
//                                         level <four 0…1 numbers> ten times a second while it records; with --words,
//                                         partial <JSON string> as the words so far change; Pilot closes stdin to stop
//                                         (cancel on stdin drops the take), then typed <JSON object>, what to type
//                                         (Typed), and text <JSON string>, the model's own words. A line of JSON on
//                                         stdin before the stop is the take's TakeContext. A model not ready
//                                         says standin <language> instead of loaded, and macos at the stop, when macOS
//                                         writes this take down (StandIn); or preparing, when macOS has no such
//                                         language, or could not make out the take: it waits for the model
//                                         With --sound, the Mac's other sound is lower or muted while it records
//                                         (OtherSound)
//   pilot-dictate sound-back <Speech folder>   puts back the sound a helper that died left down; Pilot runs it then, and
//                                         at its start, when other-sound.json is there
//   pilot-dictate prepare <folder>        compiles the model for this helper unless it already did: prepared, or nothing
//   pilot-dictate transcribe <folder> <file>   text <JSON string> for a recorded file (the tests, a check by hand)
//   pilot-dictate type <folder>           typed <JSON object> for words given on stdin, as listen answers them: a check by
//                                         hand; a first line of JSON is the TakeContext
//   pilot-dictate hark <folder> [<file>]   waits with the microphone open for "Hey Pilot, mark up" (Hark): listening,
//                                         then heard and exit 0; input lost when the microphone went away; ends with
//                                         stdin. With a file, reads that instead: heard, or nothing
//   pilot-dictate speak <folder> <voice> <speed> [--out <file>]   Read aloud's Kokoro voice (Speak): reads the text from
//                                         stdin to its end, says loaded once the voice is up and speaking with the first
//                                         sound, and exits 0 once all of it played; Pilot stops it by ending the process.
//                                         With --out, a WAV of it instead of the speakers. Kokoro's folder takes
//                                         download <folder> kokoro/english, and prepare, too.
//   pilot-dictate samples <folder> <voice> <line> [<voice> <line>]...   each Kokoro voice's ▶ line to
//                                         <folder>/samples/<voice>.wav unless it is there; exits 0 once all are.
// The model's name is Pilot's to give (SpeechModel.Choice, Dictate.Model reads it); the other commands read it from the
// folder's ready file.
// listen and transcribe give Whisper the words Sven taught as its prompt: Pilot keeps them in vocabulary.json in the
// folder that holds <folder> (the Speech folder), never in the arguments; Parakeet gets none.
// A take whose model is not up at the stop, or fails on it, waits as take-<pid>.wav in that folder too; once written
// down, the text goes to Pilot, or into take-<pid>.txt there when Pilot is gone (quit or relaunched meanwhile), and the
// WAV goes. A take macOS wrote down is take-<pid>.macos.txt then, and leaves its WAV, for the model to write down too. A
// transcribe of a kept WAV takes it as take-<its own pid>.wav, answers the same way, and its WAV goes on a failure too:
// Pilot retries a kept take once. Pilot adds both to Voice › Recent takes (PilotDictation.collectKept).
// Any failure is error <reason> and a non-zero exit; error microphone when macOS has not allowed Pilot to record, and
// error no input device, exit 4, when the Mac has no microphone. A microphone gone mid-take says input lost, then the
// take so far as text.
import Dictate
import Foundation
import os

/// One line at a time: level lines come from the audio thread and partials from their own task, and a pipe keeps only
/// writes under 512 bytes whole.
let saying = OSAllocatedUnfairLock()

func say(_ line: String) {
    saying.withLock { try? FileHandle.standardOutput.write(contentsOf: Data((line + "\n").utf8)) }
}

func text(_ value: String) -> String {
    "text " + String(decoding: (try? JSONEncoder().encode(value)) ?? Data("\"\"".utf8), as: UTF8.self)
}

/// The take's text to Pilot, or beside the models when Pilot is gone; then the take's kept WAV, if any, goes, but one
/// macOS wrote down stays for the model.
func answer(_ value: String, typed: Typed? = nil, base: URL, kept: URL?, byMacOS: Bool = false) {
    if getppid() != 1 {
        if let typed, !value.isEmpty { say(typed.line) }
        say(text(value))
    } else if !value.isEmpty {
        let file = Dictate.kept(byMacOS ? "macos.txt" : "txt", beside: base)
        try? Data(value.utf8).write(to: file)
        Dictate.excludeFromBackup(file)
    }
    if let kept, !byMacOS { try? FileManager.default.removeItem(at: kept) }
}

/// Pilot gone mid-load: a line said then must not end a take's helper before its words are kept. Only `listen` and
/// `transcribe`: a download whose Pilot quit ends at its next progress line, and one already compiling holds the folder's
/// lock (Dictate.alone), so the relaunch's resume waits for it rather than run a second one into the same folder.
func outliveParent() { signal(SIGPIPE, SIG_IGN) }

// The takes, words and lock files are Sven's alone (0600, folders 0700).
umask(0o077)

func usage() -> Never {
    FileHandle.standardError.write(Data("usage: pilot-dictate download <folder> <model> | listen <folder> [--words] [--private] [--sound lower|mute] | sound-back <Speech folder> | hark <folder> [<file>] | prepare <folder> | transcribe <folder> <file> | type <folder> | speak <folder> <voice> <speed> [--out <file>] | samples <folder> (<voice> <line>)...\n".utf8))
    exit(2)
}

/// What Pilot said about this take on stdin; the last one counts.
let context = OSAllocatedUnfairLock(initialState: TakeContext())

/// Waits for stdin to end, or for a line saying cancel; true when cancelled. Ten minutes at most: a take left running
/// stops itself.
func stopOrCancel() async -> Bool {
    await withCheckedContinuation { done in
        let answered = OSAllocatedUnfairLock(initialState: false)
        let answer: @Sendable (Bool) -> Void = { cancelled in
            if answered.withLock({ was in defer { was = true }; return !was }) { done.resume(returning: cancelled) }
        }
        Thread.detachNewThread {
            var cancelled = false
            while let line = readLine() {
                if line == "cancel" { cancelled = true; break }
                if let said = TakeContext(line: line) { context.withLock { $0 = said } }
            }
            answer(cancelled)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 600) { answer(false) }
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2 else { usage() }
let base = URL(filePath: arguments[1])
if arguments[0] == "sound-back" {
    OtherSound(in: base).putBack(last: true)
    exit(0)
}
// Every model's files, FluidAudio's caches and Core ML's compile of them stay in its folder (Speak.useFolder), out of
// ~/Library/Caches, which cleaners empty (Dictate).
Speak.useFolder(base)
/// A transcribe of a take's kept WAV: Pilot's one retry of it (PilotDictation.collectKept), so it goes whether it answers
/// or fails, and audio never piles up beside the models.
var retried: URL? = {
    guard arguments[0] == "transcribe", arguments.count == 3 else { return nil }
    let file = URL(filePath: arguments[2])
    return file.lastPathComponent.hasPrefix(Dictate.keptPrefix) && file.pathExtension == "wav"
        && file.deletingLastPathComponent().standardizedFileURL == base.deletingLastPathComponent().standardizedFileURL ? file : nil
}()
do {
    switch arguments[0] {
    case "download" where arguments.count == 3:
        // The last whole percent said, so Pilot hears a hundred lines, not one per chunk.
        let shown = OSAllocatedUnfairLock(initialState: -1)
        let progress: @Sendable (Double) -> Void = { fraction in
            let percent = Int(fraction * 100)
            if shown.withLock({ last in defer { last = percent }; return percent != last }) { say("progress \(String(format: "%.2f", fraction))") }
        }
        try await Dictate.alone(base) {
            if arguments[2] == Speak.modelName { try await Speak.download(to: base, progress: progress, preparing: { say("preparing") }) }
            else { try await Dictate.download(to: base, model: arguments[2], progress: progress, preparing: { say("preparing") }) }
        }
    case "listen":
        // No microphone at all: said before the grant is read, which could ask for it.
        guard Dictate.hasInputDevice else { say(Dictate.noInput); exit(4) }
        guard Dictate.microphoneAllowed else { say("error microphone"); exit(3) }
        outliveParent()
        // Pilot gone while he speaks ends the take as a stop does, its text kept beside the models (`answer`); only a
        // cancel drops it.
        let mode = arguments.firstIndex(of: "--sound").flatMap { arguments.dropFirst($0 + 1).first }.flatMap(OtherSound.Mode.init)
        let sound = OtherSound(in: base.deletingLastPathComponent())
        // A logout, a restart or Pilot ending this helper: the sound comes back first.
        let ended = mode.map { _ in
            signal(SIGTERM, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
            source.setEventHandler { sound.putBack(last: true); _exit(128 + SIGTERM) }
            source.resume()
            return source
        }
        defer { ended?.cancel() }
        // Talk and mark up's: never a dictation take, so nothing of it stays on disk, Pilot gone or not.
        let isPrivate = arguments.dropFirst(2).contains("--private")
        let take = try await Dictate.listen(base, words: arguments.dropFirst(2).contains("--words"), keeps: !isPrivate, sound: mode.map { (sound, $0) },
                                            said: say, stop: stopOrCancel)
        if let take, !isPrivate || getppid() != 1 {
            let typed = Typed.inTime(said: take.text, context: context.withLock { $0 }, replacements: Replacement.read(beside: base))
            answer(take.text, typed: typed, base: base, kept: Dictate.kept("wav", beside: base), byMacOS: take.byMacOS)
        }
        if mode != nil, !sound.putBack() {
            try? await Task.sleep(for: .seconds(0.5))
            sound.putBack(last: true)
        }
    case "hark" where arguments.count == 3:
        if try await Hark.isPhrase(in: Dictate.samples(of: URL(filePath: arguments[2])), base) { say("heard") }
    case "hark":
        guard Dictate.hasInputDevice else { say(Dictate.noInput); exit(4) }
        guard Dictate.microphoneAllowed else { say("error microphone"); exit(3) }
        // Pilot gone, or the switch turned off: the microphone closes at once.
        Thread.detachNewThread { while readLine() != nil {}; _exit(0) }
        say(try await Hark.phrase(base, said: say) ? "heard" : Dictate.inputLost)
    case "prepare":
        // A background chore: efficiency cores, so it never competes with what Sven is doing.
        setpriority(PRIO_DARWIN_PROCESS, 0, PRIO_DARWIN_BG)
        if try await Speak.isKokoro(base) ? Speak.prepare(base) : Dictate.prepare(base) { say("prepared") }
    case "transcribe" where arguments.count == 3:
        outliveParent()
        if let kept = retried {
            retried = nil
            retried = try Dictate.claimed(kept, beside: base)
        }
        let kit = try await Dictate.load(base)
        answer(try await Dictate.transcribe(kit, try Dictate.samples(of: retried ?? URL(filePath: arguments[2]))), base: base, kept: retried)
    case "type" where arguments.count == 2:
        var said = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .newlines)
        var given = TakeContext()
        if let end = said.firstIndex(of: "\n"), let first = TakeContext(line: String(said[..<end])) {
            given = first
            said = String(said[said.index(after: end)...])
        }
        say(Typed.inTime(said: said, context: given, replacements: Replacement.read(beside: base)).line)
    case "speak" where arguments.count == 4 || arguments.count == 6 && arguments[4] == "--out":
        guard let speed = Float(arguments[3]) else { usage() }
        let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        try await Speak.speak(base, text: text, voice: arguments[2], speed: speed,
                              to: arguments.count == 6 ? URL(filePath: arguments[5]) : nil, said: say)
    case "samples" where arguments.count >= 4 && arguments.count % 2 == 0:
        try await Speak.samples(base, stride(from: 2, to: arguments.count, by: 2).map { (arguments[$0], arguments[$0 + 1]) })
    default: usage()
    }
} catch is Hark.NoLanguage {
    say("error no language")
    exit(5)
} catch is Dictate.NoInputDevice {
    say(Dictate.noInput)
    exit(4)
} catch {
    // A live take's WAV stays for Pilot's one retry; the retry's goes now.
    if let retried { try? FileManager.default.removeItem(at: retried) }
    say("error \(String(describing: error).replacingOccurrences(of: "\n", with: " "))")
    exit(1)
}
