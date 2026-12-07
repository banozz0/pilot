import Foundation
import Synchronization
import Testing
@testable import PilotCore

/// Ask AI about a capture (story 191): a chat turn carries a picture to every route, the shapes each takes checked
/// offline: claude's stream-json message, codex's `--image` file, the Messages API's image block and Chat Completions'
/// data URL. Nothing runs a CLI or touches the network.
@Suite("AI chat pictures")
struct AIChatImageTests {
    static let picture = AIChat.Image(Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]))
    static let second = AIChat.Image(Data([0xFF, 0xD8, 0xFF, 4, 5]), mediaType: "image/jpeg")
    static let both = [picture, second]

    static func json(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("The pictures ride with their turn into the history an API is sent again")
    func history() {
        var chat = AIChat.Conversation()
        let first = chat.send("what is this error", images: Self.both)
        #expect(first.images == Self.both)
        #expect(first.turns.last?.images == Self.both)
        chat.answered(AIChat.Reply("a missing file"))
        let next = chat.send("and the fix?")
        #expect(next.images.isEmpty)
        #expect(next.turns.map(\.images) == [Self.both, [], []])
    }

    @Test("claude's stream-json message is one line: an image block for each picture, then the text")
    func claudeMessage() throws {
        let data = QuickAI.message("Explain this", images: Self.both)
        #expect(data.last == UInt8(ascii: "\n"))
        #expect(!data.dropLast().contains(UInt8(ascii: "\n")))
        let line = try Self.json(data)
        #expect(line["type"] as? String == "user")
        let message = try #require(line["message"] as? [String: Any])
        #expect(message["role"] as? String == "user")
        let content = try #require(message["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["image", "image", "text"])
        let source = try #require(content[0]["source"] as? [String: Any])
        #expect(source["type"] as? String == "base64" && source["media_type"] as? String == "image/png")
        #expect(source["data"] as? String == Self.picture.base64)
        #expect((content[1]["source"] as? [String: Any])?["media_type"] as? String == "image/jpeg")
        #expect(content[2]["text"] as? String == "Explain this")
        #expect(QuickAI.chatArguments(session: nil, picture: true).suffix(2) == ["--input-format", "stream-json"])
        #expect(!QuickAI.chatArguments(session: nil).contains("--input-format"))
    }

    @Test("The Messages API gets an image block for each picture before the text; a turn without one stays a string")
    func anthropic() throws {
        let turns = [AIChat.Turn(.user, "what is this", images: Self.both), AIChat.Turn(.assistant, "a dialog"), AIChat.Turn(.user, "translate it")]
        let body = AnthropicAPI.body(system: "s", turns: turns, model: AIModelChoice("claude-haiku-4-5", "Haiku 4.5", effort: false))
        let messages = try #require(body["messages"] as? [[String: Any]])
        let first = try #require(messages[0]["content"] as? [[String: Any]])
        #expect(first.map { $0["type"] as? String } == ["image", "image", "text"])
        #expect((first[0]["source"] as? [String: Any])?["data"] as? String == Self.picture.base64)
        #expect((first[1]["source"] as? [String: Any])?["data"] as? String == Self.second.base64)
        #expect(messages[1]["content"] as? String == "a dialog")
        #expect(messages[2]["content"] as? String == "translate it")
    }

    @Test("Chat Completions gets the text, then each picture as a data URL, on every OpenAI-shaped provider")
    func openAI() throws {
        for provider in [AIProvider.openAI, .ollama, .openAICompatible] {
            let body = OpenAIChat.body(system: "s", turns: [AIChat.Turn(.user, "read it", images: Self.both)], model: "m", provider: provider)
            let messages = try #require(body["messages"] as? [[String: Any]])
            #expect(messages[0]["content"] as? String == "s")
            let content = try #require(messages[1]["content"] as? [[String: Any]])
            #expect(content.map { $0["type"] as? String } == ["text", "image_url", "image_url"])
            #expect((content[1]["image_url"] as? [String: Any])?["url"] as? String == "data:image/png;base64," + Self.picture.base64)
            #expect((content[2]["image_url"] as? [String: Any])?["url"] as? String == "data:image/jpeg;base64," + Self.second.base64)
        }
        let plain = OpenAIChat.body(system: "s", turns: [AIChat.Turn(.user, "hi")], model: "m", provider: .openAI)
        #expect((plain["messages"] as? [[String: Any]])?[1]["content"] as? String == "hi")
    }

    @Test("codex takes each picture through its own --image, before the prompt, and the files go once the turn ends")
    func codex() async throws {
        let seen = Mutex<(arguments: [String], existed: Bool)>(([], false))
        let codex = PlanCLI(.codex, path: "/opt/homebrew/bin/codex", spawn: { _, arguments, _, _, _, line in
            let files = arguments.indices.filter { arguments[$0] == "--image" }.map { arguments[$0 + 1] }
            seen.withLock { $0 = (arguments, files.count == 2 && files.allSatisfy { FileManager.default.fileExists(atPath: $0) }) }
            [#"{"type":"thread.started","thread_id":"t1"}"#,
             #"{"type":"item.completed","item":{"id":"item_1","type":"agent_message","text":"ENOENT"}}"#,
             #"{"type":"turn.completed"}"#].forEach(line)
            return ""
        })
        let reply = try await codex.chat(AIChat.Request(message: "what does it say", images: Self.both)) { _ in }
        #expect(reply.answer == "ENOENT")
        let (arguments, existed) = seen.withLock { $0 }
        #expect(Array(arguments.prefix(3)) == ["exec", "--json", "--image"])
        #expect(arguments[4] == "--image")
        #expect(existed)
        let files = [arguments[3], arguments[5]]
        #expect(files[0].hasSuffix(".png") && files[1].hasSuffix(".jpg"))
        #expect(files.allSatisfy { !FileManager.default.fileExists(atPath: $0) })
        // A follow-up resumes the thread; a plain message carries no file.
        #expect(!PlanCLI.chatArguments(.codex, session: "t1").contains("--image"))
        #expect(PlanCLI.chatArguments(.codex, session: "t1", images: ["/tmp/p.png", "/tmp/q.jpg"]).prefix(7)
                == ["exec", "resume", "--json", "--image", "/tmp/p.png", "--image", "/tmp/q.jpg"])
    }

    @Test("The capture's starters name the Mac's language for Translate")
    func starters() {
        let starters = AIChat.Starter.capture(language: "Spanish")
        #expect(starters.map(\.title) == ["Explain this error", "Translate", "Extract text"])
        #expect(starters[1].prompt.contains("into Spanish"))
        #expect(AIChat.Starter.language(Locale(identifier: "es_CO")) == "Spanish")
        #expect(AIChat.Starter.language(Locale(identifier: "en_MT")) == "English")
    }
}
