import XCTest
import SidraTerminal
@testable import Sidra

/// Records what the assistant sends; the tests feed events to `Assistant.handle` themselves.
final class FakeLive: LiveLink, @unchecked Sendable {
    private(set) var sent: [[String: Any]] = []
    let events: AsyncStream<LiveEvent> = AsyncStream { _ in }
    func send(_ json: [String: Any]) { sent.append(json) }
    private(set) var closed = false
    func close() { closed = true }
    var types: [String] { sent.compactMap { $0["type"] as? String } }
    /// The text of the last message item sent (a typed line or an event).
    var lastMessage: String? {
        sent.last { ($0["item"] as? [String: Any])?["type"] as? String == "message" }
            .flatMap { ($0["item"] as? [String: Any])?["content"] as? [[String: Any]] }?.first?["text"] as? String
    }
    var results: [String] { sent.compactMap { ($0["item"] as? [String: Any]).flatMap { $0["type"] as? String == "function_call_output" ? $0["output"] as? String : nil } } }
}

@MainActor
final class FakeHost: AssistantHost {
    var list = [AgentState(space: "plotter", pane: "p1", status: .working), AgentState(space: "shipyard", pane: "p2", status: .idle)]
    var made: [String] = [], prompts: [String] = [], shown: [String] = []
    var screen = "9 passed, 1 failed"
    func spaces() -> [SpaceRow] { list.map { SpaceRow(name: $0.space, status: $0.status.rawValue, agent: "claude") } }
    func agents() -> [AgentState] { list }
    var front: String? = "plotter"
    var holdsOtherSpaces = false
    func frontSpace() -> String? { front }
    func folder(forNew name: String) -> String { "~/Development/" + name }
    func switchSpace(_ name: String) async -> Bool { shown.append(name); return list.contains { $0.space == name } }
    func newProject(_ name: String) async -> Bool { made.append(name); return true }
    /// How long herdr takes to deliver a prompt: an SSH round trip in the app.
    var promptDelay: Duration = .zero
    func prompt(space: String?, text: String) async -> Bool {
        try? await Task.sleep(for: promptDelay); prompts.append((space ?? "front") + ": " + text)
        if records, let pane = list.first(where: { $0.space.lowercased() == (space ?? front ?? "").lowercased() })?.pane { transcript[pane]?.append(AgentPrompt(id: UUID().uuidString, text: text)) }
        return true
    }
    func prompt(pane: String, text: String) async -> Bool {
        prompts.append("pane " + pane + ": " + text)
        if records { transcript[pane]?.append(AgentPrompt(id: UUID().uuidString, text: text)) }
        return true
    }
    func read(space: String?) async -> String? { screen }
    /// A pane with a screen of its own; the others show `screen`.
    var screens: [String: String] = [:]
    func read(pane: String) async -> String? { screens[pane] ?? screen }
    /// Each agent's transcript: its prompts. `prompt(space:)` adds the text as a new one when `records` is on.
    var transcript: [String: [AgentPrompt]] = ["p1": [], "p2": []]
    var records = true
    func prompts(pane: String) async -> [AgentPrompt]? { transcript[pane] }
    var pressed: [[TerminalNote.PickKey]] = [], takesKeys = true
    /// What the screen shows after keys were taken.
    var screenAfterKeys: String?
    var pressedPanes: [String] = []
    func press(pane: String, keys: [TerminalNote.PickKey]) async -> Bool {
        guard takesKeys else { return false }
        pressed.append(keys); pressedPanes.append(pane)
        if let screenAfterKeys { if screens[pane] != nil { screens[pane] = screenAfterKeys } else { screen = screenAfterKeys } }
        return true
    }
}

@MainActor
final class AssistantTests: XCTestCase {
    private static let defaults = UserDefaults(suiteName: "sidra.assistant.tests")!
    private func json(_ s: String) -> LiveEvent { LiveCodec.parse(Data(s.utf8)) }
    override func setUp() { Self.defaults.set(true, forKey: Assistant.consentKey); Self.defaults.removeObject(forKey: "sidra.assistant.background") }

    // MARK: Wire format (shapes copied from the real service, 2026-11-28)

    func testParsesAFunctionCallFromItsDoneItem() {
        let e = json(#"{"type":"response.event","delegation_id":"d","event":{"type":"response.output_item.done","output_index":0,"item":{"type":"function_call","id":"fc_1","call_id":"call_9","name":"new_project","arguments":"{\"name\":\"plotter\",\"confirmed\":true}","status":"completed"}}}"#)
        guard case .call(let c) = e else { return XCTFail("not a call: \(e)") }
        XCTAssertEqual(c.id, "call_9"); XCTAssertEqual(c.name, "new_project")
        XCTAssertEqual(c.string("name"), "plotter"); XCTAssertTrue(c.confirmed)
    }

    func testAReasoningItemIsNotACall() {
        if case .call = json(#"{"type":"response.event","event":{"type":"response.output_item.done","item":{"type":"reasoning","id":"rs_1"}}}"#) { XCTFail("a reasoning item read as a call") }
    }

    func testParsesTextAudioTranscriptsAndErrors() {
        if case .text(let t) = json(#"{"type":"response.event","event":{"type":"response.output_text.done","text":"The plotter space is open."}}"#) { XCTAssertEqual(t, "The plotter space is open.") } else { XCTFail() }
        if case .audio(let d) = json(#"{"type":"session.output_audio.delta","delta":"AAECAw=="}"#) { XCTAssertEqual(d.count, 4) } else { XCTFail() }
        if case .heard(let h) = json(#"{"type":"session.input_transcript.delta","delta":" numbers","start_ms":0,"end_ms":200}"#) { XCTAssertEqual(h, " numbers") } else { XCTFail() }
        if case .error(let m) = json(#"{"type":"error","error":{"code":"missing_required_parameter","message":"Missing required parameter: 'session.delegation.type'."}}"#) { XCTAssertTrue(m.contains("delegation.type")) } else { XCTFail() }
        if case .closed(let r) = json(#"{"type":"session.closed","reason":"expired"}"#) { XCTAssertEqual(r, "expired") } else { XCTFail() }
        if case .other = json("not json") {} else { XCTFail("bad input must not crash or match") }
    }

    func testStartAndModeSwitchNameTheDelegationType() throws {
        let start = try XCTUnwrap((LiveCodec.start(.plan)["session"] as? [String: Any])?["delegation"] as? [String: Any])
        XCTAssertEqual(start["type"] as? String, "responses")
        let r = try XCTUnwrap(start["responses"] as? [String: Any])
        XCTAssertEqual((r["tools"] as? [[String: Any]])?.count, AssistantTools.all.count)
        XCTAssertTrue((r["instructions"] as? String ?? "").contains("Mode: PLAN"))
        // The service rejects an update without the type ("Missing required parameter: 'session.delegation.type'").
        let update = try XCTUnwrap((LiveCodec.update(.code)["session"] as? [String: Any])?["delegation"] as? [String: Any])
        XCTAssertEqual(update["type"] as? String, "responses")
        XCTAssertTrue(((update["responses"] as? [String: Any])?["instructions"] as? String ?? "").contains("Mode: CODE"))
        XCTAssertTrue(JSONSerialization.isValidJSONObject(LiveCodec.start(.code)), "the tools must be plain JSON")
    }

    // MARK: Logic

    func testAgentChanges() {
        let old: [String: MuxStatus] = ["a": .working, "b": .idle, "c": .working, "d": .done]
        let (ended, blocked) = Assistant.changes(from: old, to: [
            AgentState(space: "one", pane: "a", status: .done), AgentState(space: "two", pane: "b", status: .blocked),
            AgentState(space: "three", pane: "c", status: .working), AgentState(space: "four", pane: "d", status: .idle),
            AgentState(space: "new", pane: "e", status: .blocked)])
        XCTAssertEqual(ended.map(\.space), ["one"], "only a turn that was working ends")
        XCTAssertEqual(blocked.map(\.space), ["two"], "an agent first seen blocked is history, not news")
    }

    func testSpokenNamesFindSpaces() {
        let labels = ["🚀 shipyard", "plotter", "mailroom"]
        XCTAssertEqual(HerdrHost.match("ship yard", in: labels), "🚀 shipyard")
        XCTAssertEqual(HerdrHost.match("Plotter.", in: labels), "plotter")
        XCTAssertEqual(HerdrHost.match("the mailroom space", in: labels), "mailroom")
        XCTAssertNil(HerdrHost.match("sidra", in: labels))
        XCTAssertNil(HerdrHost.match("  ", in: labels))
    }

    func testProjectNamesAreSafeForAShell() {
        XCTAssertEqual(Assistant.projectName("My Plotter!"), "my-plotter")
        XCTAssertEqual(Assistant.projectName("a; rm -rf ~"), "a-rm-rf")
        XCTAssertEqual(Assistant.projectName("$(x)"), "x")
        XCTAssertEqual(Assistant.tail(String(repeating: "x", count: 5000)).count, 4000)
    }

    // MARK: A session, end to end against the fakes

    private func session(_ mode: AssistantMode = .plan) async -> (Assistant, FakeLive, FakeHost) {
        Self.defaults.removeObject(forKey: Assistant.digestKey)
        let a = Assistant(defaults: Self.defaults), live = FakeLive(), host = FakeHost()
        a.voiceOn = false   // no microphone in the tests
        a.start(mode, host: host, link: live)
        await a.handle(.started)
        return (a, live, host)
    }

    func testStartOpensTheSessionAndAsksTheFirstQuestion() async {
        let (a, live, _) = await session()
        XCTAssertEqual(a.phase, .ready)
        XCTAssertEqual(live.types.prefix(3), ["session.start", "response.item.create", "response.create"])
        XCTAssertTrue(live.lastMessage?.hasPrefix("Event: the session started in plan mode") == true)
        a.stop()
    }

    func testANewProjectWaitsForTheUsersYes() async {
        let (a, live, host) = await session()
        await a.handle(.call(ToolCall(id: "c1", name: "new_project", args: ["name": "My Plotter"])))
        XCTAssertEqual(a.card, .newProject(name: "my-plotter", folder: "~/Development/my-plotter", agent: CodingAgent.startOnNewSpace ?? "none"))
        XCTAssertTrue(host.made.isEmpty, "nothing is made before the user confirms")
        await a.handle(.responseDone)
        XCTAssertEqual(live.types.last, "response.create", "the results go back, then one resume")

        a.send("Yes, create it.")
        await a.handle(.call(ToolCall(id: "c2", name: "new_project", args: ["name": "My Plotter", "confirmed": true])))
        XCTAssertEqual(host.made, ["my-plotter"])
        XCTAssertNil(a.card)
        XCTAssertEqual(live.results.last, "Made my-plotter and switched to it.")
        await a.handle(.responseDone)
        await a.handle(.text("The project is made."))
        XCTAssertEqual(a.said, "The project is made.")
        XCTAssertFalse(a.thinking)
        XCTAssertEqual(a.thread.last?.body, .assistant("The project is made."))
        a.stop()
    }

    func testACorrectedSpaceStopsTheFirstAgentAndOnlyThatOne() async {
        let (a, live, host) = await session(.code)
        /// The agent in plotter is free when the text goes out and works on it after: only then can it be stopped.
        func send(_ id: String, _ space: String, free: Bool = true) async {
            host.list[0].status = free ? .idle : .working
            await a.handle(.call(ToolCall(id: id, name: "prompt_agent", args: ["space": space, "text": "Add a unit label.", "confirmed": true])))
            host.list[0].status = .working
        }
        func cancel(_ id: String) async -> String { await a.handle(.call(ToolCall(id: id, name: "cancel_last_instruction", args: [:]))); return live.results.last ?? "" }
        var said = await cancel("x0")
        XCTAssertTrue(said.hasPrefix("Nothing to cancel"), "no instruction went out: no agent is stopped")
        // Sent, and no status poll since: nothing says that the agent works on it, so no key goes out.
        await send("p1", "Plotter")   // a loose name from the backend still finds the agent that took the text
        said = await cancel("x1")
        XCTAssertTrue(said.contains("cannot tell"))
        // Seen at work, but its transcript got a second prompt since, with the same words: another turn runs there.
        await send("p2", "plotter"); await a.checkAgents()
        host.transcript["p1"]?.append(AgentPrompt(id: "again", text: "Add a unit label."))
        said = await cancel("x2")
        XCTAssertTrue(said.contains("cannot tell"))
        XCTAssertTrue(host.pressed.isEmpty)
        // Seen at work, and the one prompt since the send is this instruction: Escape goes to that agent, once.
        await send("p3", "plotter"); await a.checkAgents()
        host.takesKeys = false
        said = await cancel("x3")
        XCTAssertTrue(said.hasPrefix("Not cancelled"))
        host.takesKeys = true
        await send("p4", "plotter"); await a.checkAgents()
        said = await cancel("x4")
        XCTAssertEqual(host.pressed, [[.escape]])
        XCTAssertEqual(host.pressedPanes, ["p1"], "the agent that took the instruction, no other")
        XCTAssertTrue(said.hasPrefix("Escape went to the agent in plotter"))
        said = await cancel("x5")
        XCTAssertTrue(said.hasPrefix("Nothing to cancel"), "one try per instruction")
        // The turn ended, and the agent works again on something else: that is not stopped.
        await send("p5", "plotter"); await a.checkAgents()
        host.list[0].status = .blocked; await a.checkAgents()   // it ends from a question too
        host.list[0].status = .done; await a.checkAgents()
        host.list[0].status = .working; await a.checkAgents()
        said = await cancel("x6")
        XCTAssertTrue(said.hasPrefix("Too late"))
        // A refresh that failed has no agents: that is not the end of the turn, and no key goes out either.
        await send("p10", "plotter"); await a.checkAgents()
        let all = host.list; host.list = []; await a.checkAgents()
        said = await cancel("x10")
        XCTAssertTrue(said.contains("cannot tell"))
        host.list = all
        // Sent to an agent that was at work: the text is queued, and Escape would stop the turn before it.
        await send("p9", "plotter", free: false); await a.checkAgents()
        said = await cancel("x9")
        XCTAssertTrue(said.hasPrefix("Nothing to cancel"))
        // A skill, or an instruction to a space with no known agent, leaves the one before it out of reach.
        await send("p6", "plotter"); await a.checkAgents()
        await a.handle(.call(ToolCall(id: "s1", name: "run_skill", args: ["skill": "code-audit", "brief": "", "confirmed": true])))
        said = await cancel("x7")
        XCTAssertTrue(said.hasPrefix("Nothing to cancel"))
        await send("p7", "plotter"); await a.checkAgents()
        await send("p8", "orchard")
        said = await cancel("x8")
        XCTAssertTrue(said.hasPrefix("Nothing to cancel"))
        XCTAssertEqual(host.pressed.count, 1)
        // The transcript names the turn: the last prompt the agent took, and none while one waits in its queue.
        let took = #"{"type":"user","uuid":"u1","message":{"content":"Add a unit\n label."}}"#, queue = #"{"type":"queue-operation","operation":"enqueue","content":"Add a unit label."}"#
        XCTAssertTrue(Assistant.sameTurn(known: ["u0"], now: HerdrHost.prompts(in: AgentTranscript.parse(took)), text: "Add a unit label."))
        XCTAssertFalse(Assistant.sameTurn(known: ["u1"], now: HerdrHost.prompts(in: AgentTranscript.parse(took)), text: "Add a unit label."), "no prompt since the send")
        XCTAssertFalse(Assistant.sameTurn(known: ["u1"], now: HerdrHost.prompts(in: AgentTranscript.parse(took + "\n" + queue)), text: "Add a unit label."), "it still waits in the queue")
        XCTAssertFalse(Assistant.sameTurn(known: [], now: HerdrHost.prompts(in: AgentTranscript.parse(took + "\n" + took.replacingOccurrences(of: "u1", with: "u2"))), text: "Add a unit label."), "two turns with the same words")
        XCTAssertTrue(AssistantTools.backend(.code).contains("cancel_last_instruction"))
        XCTAssertTrue(AssistantTools.all.contains { $0["name"] as? String == "cancel_last_instruction" })
        a.stop()
    }

    func testAPromptAndASkillWaitToo() async {
        let (a, live, host) = await session()
        await a.handle(.call(ToolCall(id: "c1", name: "prompt_agent", args: ["text": "Fix the empty-line test."])))
        XCTAssertEqual(a.card, .prompt(space: "plotter", text: "Fix the empty-line test."))
        XCTAssertTrue(host.prompts.isEmpty)
        await a.handle(.call(ToolCall(id: "c2", name: "prompt_agent", args: ["text": "Fix the empty-line test.", "confirmed": true])))
        XCTAssertEqual(host.prompts, ["plotter: Fix the empty-line test."])
        await a.handle(.call(ToolCall(id: "c3", name: "run_skill", args: ["skill": "code-audit", "brief": "the serial code", "confirmed": true])))
        XCTAssertEqual(host.prompts.last, "plotter: /code-audit the serial code")
        XCTAssertEqual(live.results.count, 3)
        a.stop()
    }

    func testCodeModeReportsATurnThatEnded() async {
        let (a, live, host) = await session(.code)
        host.list[0].status = .done
        await a.checkAgents()
        XCTAssertTrue(live.lastMessage?.hasPrefix("Event: the agent in space plotter ended a turn.") == true)
        XCTAssertTrue(live.lastMessage?.contains("9 passed, 1 failed") == true, "the backend gets the terminal text to summarise")
        await a.handle(.call(ToolCall(id: "c1", name: "turn_update", args: ["space": "plotter", "summary": "Wrote the parser. One test fails.", "verdict": "watch", "did_you_know": "No test covers long lines."])))
        XCTAssertEqual(a.card, .turn(space: "plotter", summary: "Wrote the parser. One test fails.", verdict: "watch", didYouKnow: "No test covers long lines."))
        a.stop()
    }

    func testVoiceModeSaysTheHintWhenTheUserIsFreeAndDropsItWithoutAnAnswer() async {
        let (a, live, _) = await voiceSession(Badge())
        let turn = ToolCall(id: "c1", name: "turn_update", args: ["space": "plotter", "summary": "Wrote the parser.", "verdict": "watch", "did_you_know": "No test covers long lines."])
        a.setListening(false)
        await a.handle(.call(turn))
        XCTAssertEqual(a.card, .turn(space: "plotter", summary: "Wrote the parser.", verdict: "watch", didYouKnow: "No test covers long lines."), "a muted microphone keeps the hint on the card")
        a.setListening(true)
        await a.handle(.call(turn))
        XCTAssertEqual(a.card, .turn(space: "plotter", summary: "Wrote the parser.", verdict: "watch", didYouKnow: nil), "no hint on the card with the voice on")
        for _ in 0..<3 { await a.handle(.responseDone) }   // the calls' resume, then the answers' end
        let t = Date()
        a.checkHint(now: t.addingTimeInterval(1))
        XCTAssertFalse(live.lastMessage?.contains("free now") == true, "the user spoke a second ago: not free yet")
        a.checkHint(now: t.addingTimeInterval(Assistant.hintQuiet + 1))
        XCTAssertTrue(live.lastMessage?.hasPrefix("Event: the user is free now.") == true, live.lastMessage ?? "")
        XCTAssertFalse(live.lastMessage?.contains("long lines") == true, "the hint's text is not sent again: the backend wrote it")
        let asked = live.sent.count
        await a.handle(.responseDone)
        a.checkHint(now: t.addingTimeInterval(Assistant.hintQuiet + 10))
        XCTAssertEqual(live.sent.count, asked, "it waits for an answer")
        a.checkHint(now: t.addingTimeInterval(Assistant.hintQuiet + Assistant.hintWait + 2))
        XCTAssertTrue(live.lastMessage?.hasPrefix("The user did not answer about the hint.") == true)
        XCTAssertNotEqual(live.types.last, "response.create", "the drop asks for no answer")
        let after = live.sent.count
        a.checkHint(now: t.addingTimeInterval(500))
        XCTAssertEqual(live.sent.count, after, "said once")
        // A hint that waits when the microphone is muted goes back on its card.
        await a.handle(.call(turn)); a.setListening(false); a.checkHint()
        XCTAssertEqual(a.card, .turn(space: "plotter", summary: "Wrote the parser.", verdict: "watch", didYouKnow: "No test covers long lines."))
        XCTAssertEqual(a.thread.last?.body, .card(.turn(space: "plotter", summary: "Wrote the parser.", verdict: "watch", didYouKnow: "No test covers long lines.")))
        a.stop()
    }

    func testPlanModeStaysQuietAboutTurnsButReportsASkillAndAQuestion() async {
        let (a, live, host) = await session(.plan)
        let before = live.sent.count
        host.list[0].status = .done
        await a.checkAgents()
        XCTAssertEqual(live.sent.count, before, "an ordinary turn is not news in plan mode")

        host.list[0].status = .working
        await a.checkAgents()
        await a.handle(.call(ToolCall(id: "c1", name: "run_skill", args: ["skill": "product-planner", "brief": "a serial plotter", "confirmed": true])))
        host.list[0].status = .done
        await a.checkAgents()
        XCTAssertTrue(live.lastMessage?.hasPrefix("Event: the skill product-planner finished in space plotter.") == true)

        host.list[1].status = .blocked
        await a.checkAgents()
        XCTAssertTrue(live.lastMessage?.hasPrefix("Event: the agent in space shipyard waits with a question.") == true)
        a.stop()
    }

    func testAnAnswerToAnAgentsQuestionPressesItsOption() async {
        let (a, live, host) = await session()
        Assistant.settle = .zero
        let menu = "Which colour for the plot?\n\n❯ 1. Blue\n  2. Green\n  3. Type something.\n"
        await a.checkAgents()
        host.screen = menu; host.list[0].status = .blocked
        await a.checkAgents()
        XCTAssertEqual(a.card, .question(space: "plotter", question: "Which colour for the plot?", options: ["Blue", "Green", "Type something."], menu: true, details: [nil, nil, nil]), "the card is the menu itself")
        XCTAssertTrue(live.lastMessage?.contains("1. Blue; 2. Green") == true)

        // Before the user answers, nothing is pressed.
        await a.handle(.call(ToolCall(id: "q0", name: "answer_agent_question", args: ["space": "plotter", "option": 1])))
        XCTAssertEqual(host.pressed.count, 0)
        XCTAssertTrue(live.results.last?.contains("has not answered") == true)
        a.send("Option 2: Green")

        // The keys were taken but the menu did not move: the backend hears that, not "answered".
        await a.handle(.call(ToolCall(id: "q1", name: "answer_agent_question", args: ["space": "plotter", "option": 2])))
        XCTAssertEqual(host.pressed, [[.down, .enter]])
        XCTAssertTrue(live.results.last?.contains("did not go through") == true)

        host.screenAfterKeys = "⏺ Working on it"
        await a.handle(.call(ToolCall(id: "q2", name: "answer_agent_question", args: ["space": "plotter", "option": 2])))
        XCTAssertTrue(live.results.last?.hasPrefix("Answered with option 2.") == true)
        XCTAssertNil(a.card)

        // The user's own words go to the option that takes them; a number the menu does not have presses nothing.
        // One answer is used up: the same keys are not pressed again without the user.
        // The agent asks again: a new question, with its own event.
        func asksAgain() async {
            host.list[0].status = .working; await a.checkAgents()
            host.screen = menu; host.list[0].status = .blocked; await a.checkAgents()
        }
        await asksAgain(); host.pressed = []
        await a.handle(.call(ToolCall(id: "q2b", name: "answer_agent_question", args: ["space": "plotter", "option": 2])))
        XCTAssertEqual(host.pressed.count, 0)
        a.send("red")
        await a.handle(.call(ToolCall(id: "q3", name: "answer_agent_question", args: ["space": "plotter", "text": "red"])))
        XCTAssertEqual(host.pressed, [[.down, .down, .text("red"), .enter]])
        await asksAgain(); host.pressed = []; a.send("seven")
        await a.handle(.call(ToolCall(id: "q4", name: "answer_agent_question", args: ["space": "plotter", "option": 7])))
        XCTAssertEqual(host.pressed.count, 0)
        XCTAssertTrue(live.results.last?.contains("no such option") == true)

        // The screen moved on to another question since the card: nothing is pressed, the new one is shown.
        host.screen = "Which size?\n\n❯ 1. Small\n  2. Large\n"; host.pressed = []; a.send("two")
        await a.handle(.call(ToolCall(id: "q4b", name: "answer_agent_question", args: ["space": "plotter", "option": 2])))
        XCTAssertEqual(host.pressed.count, 0)
        XCTAssertTrue(live.results.last?.contains("another question") == true)
        // Text does not go into a numbered menu.
        await a.handle(.call(ToolCall(id: "p0", name: "prompt_agent", args: ["space": "plotter", "text": "large", "confirmed": true])))
        XCTAssertTrue(live.results.last?.hasPrefix("Not sent") == true)
        XCTAssertEqual(host.prompts.count, 0)

        // Several answers: a tick counts only when its row changed, and the card has the row that sends them.
        let boxes = "Which checks?\n\n❯ 1. [ ] Lint\n  2. [ ] Tests\n  3. [ ] Type something\n     Submit\n"
        host.screen = boxes; host.pressed = []; host.screenAfterKeys = nil
        await a.handle(.call(ToolCall(id: "s1", name: "show_agent_question", args: ["space": "plotter", "question": "Which checks?"])))
        a.send("tests")
        await a.handle(.call(ToolCall(id: "q5", name: "answer_agent_question", args: ["space": "plotter", "option": 2])))
        XCTAssertTrue(live.results.last?.contains("did not change") == true)
        host.screenAfterKeys = boxes.replacingOccurrences(of: "2. [ ] Tests", with: "2. [✔] Tests")
        await a.handle(.call(ToolCall(id: "q6", name: "answer_agent_question", args: ["space": "plotter", "option": 2])))
        XCTAssertTrue(live.results.last?.hasPrefix("Option 2 now reads") == true)
        guard case .question(_, _, let rows, let menu, let send, _)? = a.card else { return XCTFail("the card stays for the next tick") }
        XCTAssertEqual(rows, ["[ ] Lint", "[✔] Tests", "[ ] Type something"])
        XCTAssertEqual(send, "Submit", "the row without a number is the card's button")
        XCTAssertEqual(Assistant.tap(0, of: rows, menu: menu), "Option 1: [ ] Lint")
        XCTAssertEqual(Assistant.tap(0, of: ["Yes"], menu: false), "Yes", "a card the backend wrote says the option's words")

        // Two agents in one space: the answer goes to the one that asked, not to the space's first.
        host.list = [AgentState(space: "shipyard", pane: "p2", status: .working), AgentState(space: "shipyard", pane: "p3", status: .working)]
        host.front = "shipyard"; host.screen = "⏺ Working"; host.screenAfterKeys = "⏺ Working"
        await a.checkAgents()
        host.screens["p3"] = "Run the build?\n  It takes 4 minutes.\n\n❯ 1. Yes\n     Starts now\n  2. No\n"; host.list[1].status = .blocked
        await a.checkAgents()
        guard case .question("shipyard", _, ["Yes", "No"], true, nil, let details)? = a.card else { return XCTFail("the second agent's question is the card") }
        XCTAssertEqual(details, ["Starts now", nil], "an option keeps its description")
        a.send("yes")
        await a.handle(.call(ToolCall(id: "r1", name: "read_agent", args: ["space": "shipyard"])))
        XCTAssertTrue(live.results.last?.contains("Run the build?") == true, "a read is of the agent that asked")
        host.pressedPanes = []
        await a.handle(.call(ToolCall(id: "q7", name: "answer_agent_question", args: ["space": "shipyard", "option": 1])))
        XCTAssertEqual(host.pressedPanes, ["p3"])
        XCTAssertTrue(live.results.last?.hasPrefix("Answered with option 1.") == true)
        // Two agents asked in one poll: the first one's card comes back when the second is answered.
        host.screenAfterKeys = nil; host.screens = ["p2": "Deploy now?\n\n❯ 1. Yes\n  2. No\n", "p3": "Run the tests?\n\n❯ 1. Yes\n  2. No\n"]
        host.list[0].status = .blocked; host.list[1].status = .working
        await a.checkAgents()
        host.list[1].status = .blocked
        await a.checkAgents()
        a.send("yes"); host.screenAfterKeys = "⏺ Working"
        await a.handle(.call(ToolCall(id: "q8", name: "answer_agent_question", args: ["space": "shipyard", "option": 1])))
        XCTAssertTrue(live.results.last?.contains("Another agent in shipyard waits too") == true)
        guard case .question("shipyard", "Deploy now?", _, _, _, _)? = a.card else { return XCTFail("the other agent's question is back") }
        host.list[0].status = .working; host.list[1].status = .blocked; host.screenAfterKeys = nil
        await a.checkAgents()
        // A question without a menu: the typed answer goes to the agent that asked, too.
        host.screens["p3"] = "Which port?"; a.send("8080")
        await a.handle(.call(ToolCall(id: "p1", name: "prompt_agent", args: ["space": "shipyard", "text": "8080", "confirmed": true, "continues": true])))
        XCTAssertEqual(host.prompts.last, "pane p3: 8080")
        // The card of a question without a menu is up: the answer goes to the agent that asked, without the flag.
        await a.handle(.call(ToolCall(id: "s1", name: "show_agent_question", args: ["space": "shipyard", "question": "Which port?"])))
        await a.handle(.call(ToolCall(id: "p3", name: "prompt_agent", args: ["space": "shipyard", "text": "9090", "confirmed": true])))
        XCTAssertEqual(host.prompts.last, "pane p3: 9090")
        XCTAssertNil(a.card)
        // Another task for the space is not typed into the agent that happens to wait.
        await a.handle(.call(ToolCall(id: "p2", name: "prompt_agent", args: ["space": "shipyard", "text": "Add a changelog.", "confirmed": true])))
        XCTAssertEqual(host.prompts.last, "shipyard: Add a changelog.")
        a.stop()
    }

    func testSpeechBecomesOneThreadItemBeforeTheAnswer() async {
        let (a, _, _) = await session()
        await a.handle(.heard("numbers first,")); await a.handle(.heard(" the labels can wait"))
        XCTAssertEqual(a.heard, "numbers first, the labels can wait")
        await a.handle(.text("Version 1 plots numbers."))
        XCTAssertEqual(a.thread.map(\.body), [.user("numbers first, the labels can wait"), .assistant("Version 1 plots numbers.")])
        XCTAssertEqual(a.heard, "")
        a.stop()
    }

    func testModeSwitchKeepsTheSession() async {
        let (a, live, _) = await session()
        a.setMode(.code)
        XCTAssertEqual(a.mode, .code)
        XCTAssertTrue(live.types.contains("session.update"))
        XCTAssertFalse(live.types.dropFirst().contains("session.start"), "no second session")
        a.stop()
    }

    func testNoKeyAndALostConnectionSayWhatToDo() async {
        let (a, _, _) = await session()
        await a.handle(.closed("connection_lost"))
        XCTAssertEqual(a.phase, .failed("The connection was lost. Start the session again."))
        XCTAssertEqual(Assistant.closeText("expired"), "The session reached its time limit. Start it again.")
        // The socket's end names its cause: an empty balance, a wrong key, the service's own words, no network.
        let down = URLError(.notConnectedToInternet), posix = NSError(domain: NSPOSIXErrorDomain, code: 57)
        XCTAssertTrue(LiveSocket.endText(status: 429, said: nil, error: posix).contains("no credit left"))
        XCTAssertTrue(LiveSocket.endText(status: 401, said: nil, error: posix).contains("refused the key"))
        XCTAssertEqual(LiveSocket.endText(status: 101, said: "You exceeded your current quota", error: posix), "OpenAI ended the session: You exceeded your current quota")
        XCTAssertTrue(LiveSocket.endText(status: nil, said: nil, error: down).hasPrefix("No connection to OpenAI"))
        XCTAssertTrue(LiveSocket.endText(status: 101, said: nil, error: posix).hasPrefix("The connection to OpenAI closed"))
    }

    func testHidingEndsTheSessionAndTheNextOneKnowsWhereYouWere() async {
        let (a, live, host) = await session()
        XCTAssertTrue(live.lastMessage?.contains("Space in front: plotter.") == true, "a first session is told what is open")
        XCTAssertFalse(live.lastMessage?.contains("started again") == true)
        await a.handle(.call(ToolCall(id: "c1", name: "update_plan", args: ["lines": [["label": "Goal", "text": "A serial plotter for iPad."]]])))
        a.send("Numbers first.")
        await a.handle(.text("Version 1 plots numbers."))
        a.stop()   // the chevron, or a swipe on the sheet
        XCTAssertEqual(a.phase, .off); XCTAssertFalse(a.open)
        XCTAssertEqual(a.plan.count, 1, "the plan stays for the next session")

        let again = FakeLive()
        a.start(.plan, host: host, link: again)
        await a.handle(.started)
        let first = again.lastMessage ?? ""
        XCTAssertTrue(first.hasPrefix("Event: the session started again in plan mode."))
        XCTAssertTrue(first.contains("Goal: A serial plotter for iPad."))
        XCTAssertTrue(first.contains("User: Numbers first.") && first.contains("Sidra: Version 1 plots numbers."))
        XCTAssertTrue(first.contains("shipyard (claude, idle)"))
        // The session that starts again says nothing by itself: the backend gets the context and no request to answer.
        XCTAssertFalse(again.types.contains("response.create"), "a summary was asked for at the start")
        XCTAssertTrue(first.contains("Do not say or show a summary"))
        XCTAssertTrue(a.offerSummary, "no Give me a summary button"); XCTAssertEqual(a.said, "")
        a.summarize()
        XCTAssertFalse(a.offerSummary)
        XCTAssertTrue(again.lastMessage?.contains("asks for a summary") == true); XCTAssertEqual(again.types.filter { $0 == "response.create" }.count, 1)
        a.summarize()   // the button is gone: a second press asks for nothing
        XCTAssertEqual(again.types.filter { $0 == "response.create" }.count, 1)

        a.stop(forget: true)   // the cross
        XCTAssertTrue(a.thread.isEmpty && a.plan.isEmpty)
        let fresh = FakeLive()
        a.start(.code, host: host, link: fresh)
        await a.handle(.started)
        XCTAssertFalse(fresh.lastMessage?.contains("started again") == true, "a forgotten session starts clean")
        a.stop(forget: true)
    }

    func testTheDigestKeepsTheLastLinesShort() {
        let long = String(repeating: "x", count: 500)
        let thread = (0..<12).map { ThreadItem(body: .user("line \($0) " + long)) }
        let d = Assistant.digest(plan: [], thread: thread, spaces: [], front: nil)
        XCTAssertFalse(d.contains("line 3 "), "only the last 8 lines go along")
        XCTAssertTrue(d.contains("line 4 ") && d.contains("line 11 "))
        XCTAssertLessThan(d.count, 8 * 240 + 40)
    }

    // MARK: Live (needs TEST_RUNNER_OPENAI_API_KEY; costs a few cents)

    func testTheRealServiceAnswersAndCallsATool() async throws {
        guard let key = ProcessInfo.processInfo.environment["OPENAI_API_KEY"], !key.isEmpty else { throw XCTSkip("no OPENAI_API_KEY") }
        let live = LiveSocket(key: key)
        live.send(LiveCodec.start(.code))
        var started = false, called: String?, text: String?
        let deadline = Date().addingTimeInterval(40)
        for await event in live.events {
            switch event {
            case .started:
                started = true
                live.send(LiveCodec.update(.code))   // a mode switch must not be refused
                LiveCodec.message("Which spaces are open?").forEach(live.send)
            case .call(let c):
                called = c.name
                live.send(LiveCodec.result(c.id, "plotter: claude working; shipyard: claude blocked"))
            case .responseDone where called != nil && text == nil:
                live.send(LiveCodec.resume)
            case .text(let t): text = t
            case .error(let m): XCTFail("the service refused something: \(m)")
            case .closed(let r): XCTFail("closed early: \(r)")
            default: break
            }
            if text != nil || Date() > deadline { break }
        }
        live.close()
        XCTAssertTrue(started)
        XCTAssertEqual(called, "list_spaces")
        XCTAssertNotNil(text, "the backend answered after the tool result")
    }
    /// The whole loop with the real models and a fake machine: the first question, a confirm card, then the action.
    func testARealSessionMakesAProjectOnlyAfterYes() async throws {
        guard let key = ProcessInfo.processInfo.environment["OPENAI_API_KEY"], !key.isEmpty else { throw XCTSkip("no OPENAI_API_KEY") }
        Self.defaults.removeObject(forKey: Assistant.digestKey)
        let a = Assistant(defaults: Self.defaults), host = FakeHost()
        a.voiceOn = false
        a.start(.plan, host: host, link: LiveSocket(key: key))
        func wait(_ what: String, _ done: () -> Bool) async throws {
            for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(200)) }
            XCTAssertTrue(done(), "timed out waiting for " + what + "; phase \(a.phase), thread \(a.thread.map(\.body))")
        }
        try await wait("the first question") { a.thread.contains { if case .assistant = $0.body { true } else { false } } }
        // Not "plotter": the fake machine already has that space, and the backend rightly asks for another name.
        a.send("Start a new project called orbit.")
        try await wait("the confirm card") { if case .newProject = a.card { true } else { false } }
        XCTAssertTrue(host.made.isEmpty, "nothing is made before yes")
        try await wait("the answer after the card") { !a.thinking }
        a.send("Yes, create it.")
        try await wait("the project") { !host.made.isEmpty }
        XCTAssertEqual(host.made, ["orbit"])
        try await wait("the last answer") { !a.thinking }
        // STE-80: the lines are short.
        for case .assistant(let t) in a.thread.map(\.body) { XCTAssertLessThan(t.split(separator: " ").count, 45, "too long for a spoken line: " + t) }
        a.stop()
    }

    // MARK: Consent and the background

    /// Counts what the session asks of the Live Activity.
    private final class Badge {
        var up = false, modes: [VoiceBadgeMode] = [], ends = 0, allowed = true
        var value: VoiceBadge {
            VoiceBadge(show: { [self] m in guard allowed else { return false }; up = true; modes.append(m); return true },
                       update: { [self] m in modes.append(m) }, end: { [self] in up = false; ends += 1 })
        }
    }

    // MARK: Another app takes the audio

    /// The session's audio without an engine: it counts what the assistant asks of it.
    final class FakeAudio: VoiceAudio {
        var running = false
        var onChunk: (@Sendable (Data) -> Void)?
        var onLevel: (@MainActor (Double) -> Void)?
        var onBands: (@MainActor (_ mine: Bool, _ bands: [Double]) -> Void)?
        var onChange: (@MainActor (AssistantAudio.Change) -> Void)?
        var open = false, resumes = 0, starts = 0, refuse = false, played = 0, interrupts = 0
        func allowed() async -> Bool { true }
        func start() throws { running = true; starts += 1 }
        func stop() { running = false }
        func listen(_ on: Bool) { open = on }
        func interrupt() { interrupts += 1 }
        func play(_ pcm: Data) { played += 1 }
        func resume() throws {
            if refuse { running = false; throw VoiceInput.VoiceError.audioFormat }
            running = true; resumes += 1
        }
        /// Another app starts its video: the system takes the audio.
        func otherAppPlays() { onChange?(.paused) }
    }

    private func audioSession() async throws -> (Assistant, FakeAudio) {
        let audio = FakeAudio()
        let a = Assistant(defaults: Self.defaults, audio: audio), live = FakeLive()
        a.voiceOn = true
        a.start(.code, host: FakeHost(), link: live)
        await a.handle(.started)
        for _ in 0..<100 where !audio.running { try await Task.sleep(for: .milliseconds(20)) }   // the permission answer is async
        XCTAssertTrue(audio.running); XCTAssertTrue(a.listening); XCTAssertTrue(audio.open)
        return (a, audio)
    }

    func testATapResumesAfterEachVideoInterruption() async throws {
        let (a, audio) = try await audioSession()
        for round in 1...3 {
            audio.otherAppPlays()
            XCTAssertTrue(a.paused, "round \(round): the video did not pause the session")
            XCTAssertEqual(a.phase, .ready, "round \(round): a pause is not the end of the session")
            XCTAssertEqual(audio.resumes, round - 1, "round \(round): nothing takes the audio back before the tap")
            a.toggleMic()   // the orb's tap
            XCTAssertFalse(a.paused, "round \(round): the tap did not resume")
            XCTAssertEqual(audio.resumes, round, "round \(round): the audio session was not taken again")
            XCTAssertTrue(a.listening, "round \(round): the tap that resumes must not mute")
            XCTAssertTrue(audio.open)
        }
        XCTAssertEqual(audio.starts, 1, "one session through all three interruptions")
        a.stop()
    }

    func testAMutedMicrophoneStaysMutedThroughAResume() async throws {
        let (a, audio) = try await audioSession()
        a.toggleMic()
        XCTAssertFalse(a.listening)
        audio.otherAppPlays()
        a.resume()
        XCTAssertFalse(a.paused); XCTAssertEqual(audio.resumes, 1)
        XCTAssertFalse(a.listening, "resume opened a microphone the user had muted"); XCTAssertFalse(audio.open)
        a.toggleMic()
        XCTAssertTrue(a.listening, "after the resume a tap is a mute tap again")
        a.stop()
    }

    func testAFailedResumeStaysPausedAndTheNextTapWorks() async throws {
        let (a, audio) = try await audioSession()
        audio.otherAppPlays()
        audio.refuse = true   // the other app still holds the audio
        a.resume()
        XCTAssertTrue(a.paused); XCTAssertTrue(a.resumeFailed); XCTAssertEqual(a.phase, .ready, "a failed resume ended the session")
        XCTAssertEqual(OrbLayer.micLine(voiceOn: true, listening: true, paused: true, resumeFailed: true, thinking: false, heard: ""),
                       .status("Could not resume. Tap the orb again.", live: false))
        audio.refuse = false
        a.resume()
        XCTAssertFalse(a.paused); XCTAssertFalse(a.resumeFailed); XCTAssertEqual(audio.resumes, 1)
        // A resume with nothing paused does nothing.
        a.resume()
        XCTAssertEqual(audio.resumes, 1)
        a.stop()
    }

    func testAnInterruptionsEndWaitsForTheTapOnTheHeadset() {
        typealias A = AssistantAudio
        XCTAssertEqual(A.afterInterruption(mayResume: true, appActive: false, headset: true), .restart)
        XCTAssertEqual(A.afterInterruption(mayResume: false, appActive: true, headset: true), .restart)
        XCTAssertEqual(A.afterInterruption(mayResume: false, appActive: false, headset: true), .wait, "the session ended behind another app's video")
        XCTAssertEqual(A.afterInterruption(mayResume: false, appActive: false, headset: false), .end, "a phone's session does not start itself again")
    }

    /// A link whose events the test sends, as the socket does.
    final class StreamLive: LiveLink, @unchecked Sendable {
        let events: AsyncStream<LiveEvent>
        let feed: AsyncStream<LiveEvent>.Continuation
        private(set) var sent: [[String: Any]] = []
        init() { (events, feed) = AsyncStream.makeStream() }
        func send(_ json: [String: Any]) { sent.append(json) }
        func close() { feed.finish() }
        var results: Int { sent.filter { ($0["item"] as? [String: Any])?["type"] as? String == "function_call_output" }.count }
    }

    /// As the socket sends it: a cough's transcript comes in pieces, and no piece of it stops the voice.
    func testACoughInPiecesDoesNotStopTheVoice() async throws {
        for (_, text) in [("[", "["), ("A", "A"), ("mm, u", "mm, u"), ("[clea", "[clea")] { XCTAssertEqual(SpokenText.settled(text), "", text) }
        XCTAssertEqual(SpokenText.settled("A new"), "A new"); XCTAssertEqual(SpokenText.settled("stop ["), "stop"); XCTAssertEqual(SpokenText.settled("Add"), "Add")
        let audio = FakeAudio(), live = StreamLive(), host = FakeHost()
        let a = Assistant(defaults: Self.defaults, audio: audio)
        a.voiceOn = true
        a.start(.code, host: host, link: live)
        live.feed.yield(.started)
        for _ in 0..<100 where !audio.running { try await Task.sleep(for: .milliseconds(20)) }
        for piece in ["[", "clears", " throat", "]", " A", "hem", "."] { live.feed.yield(.heard(piece)) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(audio.interrupts, 0, "a piece of a cough stopped the voice")
        live.feed.yield(.heard(" Wait")); live.feed.yield(.heard(" [coughs]"))
        for _ in 0..<50 where audio.interrupts == 0 { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(audio.interrupts, 1, "a real word stops it, once")
        a.stop()
    }

    func testTheVoicePlaysWhileAMessageGoesToAnAgent() async throws {
        let audio = FakeAudio(), live = StreamLive(), host = FakeHost()
        let a = Assistant(defaults: Self.defaults, audio: audio)
        a.voiceOn = true
        a.start(.code, host: host, link: live)
        live.feed.yield(.started)
        for _ in 0..<100 where !audio.running { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(audio.running)
        host.promptDelay = .seconds(2)   // the message's way to the agent
        live.feed.yield(.call(ToolCall(id: "p1", name: "prompt_agent", args: ["space": "plotter", "text": "Add a unit label.", "confirmed": true])))
        for _ in 0..<5 { live.feed.yield(.audio(Data(count: 480))) }   // the voice goes on speaking meanwhile
        for _ in 0..<50 where audio.played < 5 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(audio.played, 5, "the voice's sound waited behind the tool call")
        XCTAssertEqual(live.results, 0, "the message was still on its way: the sound did not wait for it")
        // You speak while the message is on its way: the voice stops at once, not after the call.
        live.feed.yield(.heard("wait"))
        for _ in 0..<50 where audio.interrupts == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(audio.interrupts, 1, "the voice kept speaking over the user"); XCTAssertEqual(live.results, 0)
        // The same phrase goes on in more pieces: the voice is not stopped again.
        live.feed.yield(.heard(" a")); live.feed.yield(.heard(" moment"))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(audio.interrupts, 1, "each piece of one phrase stopped the player")
        for _ in 0..<200 where live.results == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(live.results, 1); XCTAssertEqual(host.prompts.count, 1, "the tool call still ran, once")
        for _ in 0..<50 where a.heard.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        for _ in 0..<50 where a.heard != "wait a moment" { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(a.heard, "wait a moment", "the words are in the caption, after the call, in order"); XCTAssertEqual(audio.interrupts, 1, "one stop for one phrase")
        // Another app holds the audio: speech that arrives then is dropped, and does not play after the resume.
        live.feed.yield(.text("Noted."))   // the answer to what was said: that phrase is over
        try await Task.sleep(for: .milliseconds(150))
        let before = audio.played
        audio.otherAppPlays()
        for _ in 0..<3 { live.feed.yield(.audio(Data(count: 480))) }
        try await Task.sleep(for: .milliseconds(150))
        a.resume()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(audio.played, before, "speech from the interruption played after the resume")
        live.feed.yield(.audio(Data(count: 480)))
        for _ in 0..<50 where audio.played == before { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(audio.played, before + 1, "after the resume the voice plays again")
        // The answer comes, then you speak again: a new phrase stops the voice again.
        live.feed.yield(.text("One moment.")); live.feed.yield(.heard("go on"))
        for _ in 0..<50 where audio.interrupts < 2 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(audio.interrupts, 2)
        // The session stops and a new one starts: what the old link still sends reaches no one.
        a.stop()
        let next = StreamLive(), played = audio.played, stops = audio.interrupts
        a.start(.code, host: host, link: next)
        live.feed.yield(.audio(Data(count: 480))); live.feed.yield(.heard("old"))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(audio.played, played, "sound of the old session played in the new one"); XCTAssertEqual(audio.interrupts, stops)
        a.stop()
    }

    // MARK: The headset comes off and goes on again

    /// Apple Vision Pro: the orb's window closes while the session is up. The session ends and the microphone
    /// closes, and Sidra coming to the front again does not open it: only the orb's window does.
    func testClosingTheOrbsWindowEndsTheSessionAndTheMicrophone() async throws {
        let none = Badge(); none.allowed = false
        let sound = FakeAudio()
        let a = Assistant(defaults: Self.defaults, badge: none.value, audio: sound), host = FakeHost(), first = FakeLive()
        a.voiceOn = true; a.reconnects = true
        var links: [FakeLive] = []
        a.makeLink = { let l = FakeLive(); links.append(l); return l }
        a.start(.code, host: host, link: first)
        await a.handle(.started)
        for _ in 0..<100 where !sound.running { try await Task.sleep(for: .milliseconds(20)) }   // the permission answer is async
        XCTAssertTrue(sound.running); XCTAssertTrue(a.listening)
        a.windowHidden()
        XCTAssertEqual(a.phase, .off); XCTAssertFalse(a.listening); XCTAssertFalse(a.active)
        XCTAssertTrue(first.closed, "the link stays open"); XCTAssertFalse(sound.running, "the microphone stays open")
        a.enterBackground(); a.enterForeground()   // Sidra leaves and comes back, the orb's window still closed
        XCTAssertEqual(a.phase, .off, "a session came back without its window"); XCTAssertTrue(links.isEmpty)
        a.windowHidden()   // a second report of the same close changes nothing
        XCTAssertEqual(a.phase, .off)
        // A text-only session ends too, and does not come back with the window.
        a.voiceOn = false
        a.start(.code, host: host, link: FakeLive()); await a.handle(.started)
        a.windowHidden(); a.windowShown()
        XCTAssertEqual(a.phase, .off); XCTAssertTrue(links.isEmpty)
    }

    func testTheSessionConnectsAgainEachTimeTheHeadsetIsWornAgain() async {
        let none = Badge(); none.allowed = false   // the headset has no Live Activity: a session ends when Sidra leaves the screen
        let a = Assistant(defaults: Self.defaults, badge: none.value), host = FakeHost()
        a.microphone = false; a.voiceOn = true; a.reconnects = true
        var links: [FakeLive] = []
        a.makeLink = { let l = FakeLive(); links.append(l); return l }
        a.start(.code, host: host, link: FakeLive())
        await a.handle(.started)
        for round in 1...3 {
            a.enterBackground()   // the headset comes off: no Live Activity there, so the session ends
            XCTAssertEqual(a.phase, .off, "round \(round)")
            XCTAssertEqual(links.count, round - 1, "round \(round): nothing connects while the headset is off")
            a.windowShown()   // worn again
            XCTAssertEqual(a.phase, .connecting, "round \(round): the session did not connect again")
            XCTAssertEqual(links.count, round); XCTAssertEqual(links.last?.types.first, "session.start")
            XCTAssertEqual(a.mode, .code, "the mode of the session before"); XCTAssertTrue(a.open, "the voice screen is up again")
            await a.handle(.started)
            XCTAssertEqual(a.phase, .ready)
        }
        XCTAssertFalse(a.thread.contains { if case .assistant(let t) = $0.body { return t.contains("left the screen") } else { return false } },
                       "a session that comes back says no goodbye")
        a.stop()
    }

    func testNoReconnectAfterTheUsersOwnStopOrOnAPhone() async {
        let none = Badge(); none.allowed = false   // the headset has no Live Activity: a session ends when Sidra leaves the screen
        let a = Assistant(defaults: Self.defaults, badge: none.value), host = FakeHost()
        a.microphone = false; a.voiceOn = true; a.reconnects = true
        var made = 0
        a.makeLink = { made += 1; return FakeLive() }
        a.start(.plan, host: host, link: FakeLive())
        await a.handle(.started)
        a.enterBackground()
        a.stop()   // the user ends it while away
        a.windowShown()
        XCTAssertEqual(a.phase, .off); XCTAssertEqual(made, 0, "a stopped session connected again")
        // A phone or iPad: leaving the screen ends the session for good, as before.
        a.reconnects = false
        a.start(.plan, host: host, link: FakeLive())
        await a.handle(.started)
        a.enterBackground(); a.windowShown()
        XCTAssertEqual(a.phase, .off); XCTAssertEqual(made, 0)
        // A return with no session before it starts nothing.
        a.reconnects = true
        a.windowShown()
        XCTAssertEqual(made, 0)
        // A muted microphone stays muted in the session that connects again.
        a.start(.plan, host: host, link: FakeLive())
        await a.handle(.started)
        a.toggleMic()
        XCTAssertFalse(a.listening)
        a.enterBackground(); a.windowShown()
        XCTAssertEqual(a.phase, .connecting); XCTAssertEqual(made, 1)
        await a.handle(.started)
        XCTAssertFalse(a.listening, "the session that connected again opened a muted microphone")
        a.stop(); made = 0
        // A text-only session and one that is still connecting end for good.
        a.voiceOn = false
        a.start(.plan, host: host, link: FakeLive())
        await a.handle(.started)
        a.enterBackground(); a.windowShown()
        XCTAssertEqual(a.phase, .off); XCTAssertEqual(made, 0, "a text-only session connected again")
        a.voiceOn = true
        a.start(.plan, host: host, link: FakeLive())
        a.enterBackground(); a.windowShown()
        XCTAssertEqual(a.phase, .off); XCTAssertEqual(made, 0, "a session that never got ready connected again")
        // Worn again after more than the away limit: the microphone does not open by itself.
        a.start(.plan, host: host, link: FakeLive())
        await a.handle(.started)
        a.enterBackground()
        a.windowShown(now: Date().addingTimeInterval(Assistant.awayLimit + 60))
        XCTAssertEqual(a.phase, .off); XCTAssertEqual(made, 0, "a session connected again after \(Int(Assistant.awayLimit / 60)) minutes away")
    }

    func testASessionAVideoPausedDoesNotConnectAgainOnTheHeadset() async throws {
        let none = Badge(); none.allowed = false
        let audio = FakeAudio(), a = Assistant(defaults: Self.defaults, badge: none.value, audio: audio)
        a.voiceOn = true; a.reconnects = true
        var made = 0
        a.makeLink = { made += 1; return FakeLive() }
        a.start(.code, host: FakeHost(), link: FakeLive())
        await a.handle(.started)
        for _ in 0..<100 where !audio.running { try await Task.sleep(for: .milliseconds(20)) }
        audio.otherAppPlays()
        a.enterBackground(); a.windowShown()
        XCTAssertEqual(made, 0, "the return started audio over the video that paused the session")
        XCTAssertEqual(a.phase, .off)
    }

    func testAPausedSessionWaitsForTheTapAlsoAfterTheReturn() async throws {
        let badge = Badge(), audio = FakeAudio()
        let a = Assistant(defaults: Self.defaults, badge: badge.value, audio: audio)
        a.voiceOn = true; a.reconnects = true
        var made = 0
        a.makeLink = { made += 1; return FakeLive() }
        a.start(.code, host: FakeHost(), link: FakeLive())
        await a.handle(.started)
        for _ in 0..<100 where !audio.running { try await Task.sleep(for: .milliseconds(20)) }
        // A pause before Sidra leaves the screen, and one after it left (another app's video can do both):
        // the return never takes the audio back by itself.
        for early in [true, false] {
            if early { audio.otherAppPlays() }
            a.enterBackground()
            if !early { audio.otherAppPlays() }
            a.windowShown()
            XCTAssertTrue(a.paused, "the return took the audio from a video the user chose")
            a.toggleMic()
            XCTAssertFalse(a.paused, "the tap after the return did not resume")
        }
        XCTAssertEqual(audio.resumes, 2); XCTAssertEqual(a.phase, .ready); XCTAssertEqual(made, 0, "a session that is still up needs no new link")
        // Away past the idle limit: that end is final, and the return opens no microphone.
        a.enterBackground()
        a.checkIdle(now: Date().addingTimeInterval(Assistant.awayLimit + 60))
        guard case .failed = a.phase else { return XCTFail("the idle limit did not end the session") }
        a.windowShown()
        guard case .failed = a.phase else { return XCTFail("a session that timed out connected again") }
        XCTAssertEqual(made, 0)
    }

    /// A voice session against the fakes, without the real microphone.
    private func voiceSession(_ badge: Badge) async -> (Assistant, FakeLive, FakeHost) {
        let a = Assistant(defaults: Self.defaults, badge: badge.value), live = FakeLive(), host = FakeHost()
        a.microphone = false; a.voiceOn = true
        a.start(.code, host: host, link: live)
        await a.handle(.started)
        return (a, live, host)
    }

    func testExplainOptionsAsksForBackgroundAndPicksNothing() async {
        let (a, live, host) = await session()
        Assistant.settle = .zero
        await a.checkAgents()
        host.screen = "Which colour for the plot?\n\n❯ 1. Blue\n  2. Green\n  3. Type something.\n"; host.list[0].status = .blocked
        await a.checkAgents()
        let card = a.card
        XCTAssertNotNil(card)
        a.send("Hm, which one.")   // words from before the explanation: they must not let an option be pressed during it
        let threadBefore = a.thread.count
        a.explainOptions()
        let asked = live.lastMessage ?? ""
        XCTAssertTrue(asked.hasPrefix("Event: the user asks you to explain the options"), asked)
        // The terminal's text goes as data in a user-role item of its own; the instructions hold none of it.
        XCTAssertFalse(asked.contains("Blue") || asked.contains("Which colour"), "terminal text sits in the instructions")
        let data = live.sent.compactMap { $0["item"] as? [String: Any] }.last { ($0["content"] as? [[String: Any]])?.first?["text"] as? String != asked && $0["type"] as? String == "message" }
        XCTAssertEqual(data?["role"] as? String, "user")
        XCTAssertTrue(((data?["content"] as? [[String: Any]])?.first?["text"] as? String)?.contains("1. Blue; 2. Green; 3. Type something.") == true, "the question and its options go with the request")
        XCTAssertTrue(asked.contains("read_agent") && asked.contains("the space \"plotter\""), "the background comes from the screen of the agent that asked")
        XCTAssertEqual(a.thread.count, threadBefore, "an explanation is not the user's answer")
        // The backend may read the screen, and may not answer for the user.
        await a.handle(.call(ToolCall(id: "e1", name: "read_agent", args: ["space": "plotter"])))
        XCTAssertTrue(live.results.last?.contains("Which colour for the plot?") == true)
        await a.handle(.call(ToolCall(id: "e2", name: "answer_agent_question", args: ["space": "plotter", "option": 1])))
        XCTAssertEqual(host.pressed.count, 0, "Explain options pressed an option")
        XCTAssertTrue(live.results.last?.contains("has not answered") == true)
        await a.handle(.text("Blue matches the app. Green is easier to tell from the grid."))
        XCTAssertEqual(a.card, card, "the choices are still there after the explanation")
        // The user chooses afterwards, and then the option is pressed.
        host.screenAfterKeys = "⏺ Working on it"
        a.send("Option 2: Green")
        await a.handle(.call(ToolCall(id: "e3", name: "answer_agent_question", args: ["space": "plotter", "option": 2])))
        XCTAssertEqual(host.pressed, [[.down, .enter]])
        // Sidra's own choice card: the same action, and no agent to read.
        await a.handle(.call(ToolCall(id: "c1", name: "show_choice", args: ["question": "What does version 1 plot?", "options": [["title": "Numbers"], ["title": "Named values"]]])))
        if case .choice? = a.card {
            a.explainOptions()
            XCTAssertTrue(live.sent.contains { String(describing: $0).contains("1. Numbers; 2. Named values") })
            XCTAssertFalse(live.lastMessage?.contains("Numbers") == true, "the choice's text sits in the instructions")
            XCTAssertFalse(live.lastMessage?.contains("read_agent") == true)
        }
        // No card: nothing is asked.
        a.dismissCard()
        let n = live.sent.count
        a.explainOptions()
        XCTAssertEqual(live.sent.count, n)
        a.stop(forget: true)
    }

    func testANewTaskGoesFirstAndTheSummaryOfferGoesWithIt() async {
        let (a, _, host) = await session()
        XCTAssertFalse(a.offerSummary, "a first session has nothing to sum up")
        // Stopped with nothing said or planned: the next session knows the spaces and has no work to sum up.
        a.stop()
        a.start(.plan, host: host, link: FakeLive())
        await a.handle(.started)
        XCTAssertFalse(a.offerSummary, "a summary is offered of a session in which nothing happened")
        a.send("Numbers first.")
        a.stop()
        let again = FakeLive()
        a.start(.plan, host: host, link: again)
        // Typed while Sidra connects: on the screen at once, sent when the session is up, with no summary before it.
        a.send("Add a unit label to the axis.")
        XCTAssertEqual(a.phase, .connecting)
        XCTAssertTrue(a.thread.contains { $0.body == .user("Add a unit label to the axis.") })
        XCTAssertNil(again.lastMessage, "a task left the device before the session was up")
        await a.handle(.started)
        XCTAssertEqual(again.lastMessage, "Add a unit label to the axis.", "the queued task did not go out")
        XCTAssertEqual(again.types.filter { $0 == "response.create" }.count, 1, "only the task asks for an answer")
        XCTAssertFalse(a.offerSummary, "the user went on with new work")
        // Stopped before the session was up: the unsent task is not in the thread, so it does not read as sent.
        a.stop()
        let third = FakeLive()
        a.start(.plan, host: host, link: third)
        a.send("Never sent.")
        a.stop()
        XCTAssertFalse(a.thread.contains { $0.body == .user("Never sent.") })
        XCTAssertNil(third.lastMessage)
        // A first session with a task typed while it connects is still a first session, and the task is not "earlier work".
        a.stop(forget: true)
        let first = FakeLive()
        a.start(.plan, host: host, link: first)
        a.send("Plot the battery voltage."); a.send("And the current.")
        await a.handle(.started)
        XCTAssertEqual(first.types.filter { $0 == "response.create" }.count, 1, "two queued tasks and the start: one request to answer, no opening line")
        let texts = first.sent.compactMap { (($0["item"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String }
        XCTAssertTrue(texts.first?.hasPrefix("Event: the session started in plan mode") == true, "a queued task made the session one that starts again")
        XCTAssertFalse(texts.first?.contains("Plot the battery voltage.") == true, "the unsent task is in the context")
        XCTAssertEqual(Array(texts.suffix(2)), ["Plot the battery voltage.", "And the current."]); XCTAssertFalse(a.offerSummary)
        a.stop(forget: true)
        // The connection fails while a task waits: the same, and the next session does not send it late.
        let fourth = FakeLive(), fifth = FakeLive()
        a.start(.plan, host: host, link: fourth)
        a.send("Lost with the connection.")
        await a.handle(.closed("connection_lost"))
        XCTAssertFalse(a.thread.contains { $0.body == .user("Lost with the connection.") })
        a.start(.plan, host: host, link: fifth)
        await a.handle(.started)
        XCTAssertFalse(fifth.sent.contains { String(describing: $0).contains("Lost with the connection.") }, "a task from a failed session went out later")
        a.stop(forget: true)
    }

    func testNoSessionBeforeTheUserAgrees() {
        Self.defaults.removeObject(forKey: Assistant.consentKey)
        let a = Assistant(defaults: Self.defaults), live = FakeLive()
        a.start(.plan, host: FakeHost(), link: live)
        XCTAssertTrue(a.askConsent); XCTAssertEqual(a.phase, .off); XCTAssertTrue(live.sent.isEmpty, "nothing leaves the device before consent")
        a.consent(false)
        XCTAssertFalse(a.askConsent); XCTAssertEqual(a.phase, .off); XCTAssertTrue(live.sent.isEmpty)
        a.start(.plan, host: FakeHost(), link: live)
        a.consent(true)
        XCTAssertEqual(a.phase, .connecting); XCTAssertEqual(live.types.first, "session.start")
        XCTAssertTrue(Self.defaults.bool(forKey: Assistant.consentKey), "asked once")
        a.stop()
    }

    func testAVoiceSessionGoesOnInTheBackgroundWithItsStopButton() async {
        let badge = Badge()
        let (a, _, _) = await voiceSession(badge)
        XCTAssertTrue(badge.up, "the Live Activity is up while the session may leave the screen")
        a.enterBackground()
        XCTAssertEqual(a.phase, .ready); XCTAssertTrue(a.away)
        a.enterForeground()
        XCTAssertFalse(a.away)
        a.stop()
        XCTAssertFalse(badge.up, "no card without a session")
    }

    func testLeavingEndsTheSessionWhenItMayNotListen() async {
        // The setting is off.
        var badge = Badge()
        var (a, _, _) = await voiceSession(badge)
        a.backgroundOn = false
        XCTAssertFalse(badge.up)
        a.enterBackground()
        XCTAssertEqual(a.phase, .off)
        Self.defaults.removeObject(forKey: "sidra.assistant.background")
        // No Stop button on the Lock Screen: Live Activities are off for Sidra.
        badge = Badge(); badge.allowed = false
        (a, _, _) = await voiceSession(badge)
        a.enterBackground()
        XCTAssertEqual(a.phase, .off)
        if case .assistant(let t)? = a.thread.last?.body { XCTAssertTrue(t.contains("Live Activities")) } else { XCTFail("no reason given") }
        // A session without voice has no audio to keep Sidra awake.
        let (b, _, _) = await session()
        b.enterBackground()
        XCTAssertEqual(b.phase, .off)
    }

    func testASilentBackgroundSessionEndsAndAForegroundOneDoesNot() async {
        let badge = Badge()
        let (a, _, host) = await voiceSession(badge)
        let late = Date().addingTimeInterval(Assistant.idleLimit + 5)
        a.checkIdle(now: late)
        XCTAssertEqual(a.phase, .ready, "in front, silence ends nothing")
        a.enterBackground()
        a.checkIdle(now: Date().addingTimeInterval(Assistant.idleLimit - 5))
        XCTAssertEqual(a.phase, .ready)
        // Speech, the voice, or an agent at work counts as use.
        host.list[0].status = .working
        await a.checkAgents()
        a.checkIdle(now: Date().addingTimeInterval(Assistant.idleLimit - 5))
        XCTAssertEqual(a.phase, .ready)
        a.checkIdle(now: late)
        guard case .failed(let why) = a.phase else { return XCTFail("still \(a.phase)") }
        XCTAssertTrue(why.contains("10 minutes"))
        XCTAssertFalse(badge.up, "the card goes with the session")
    }

    func testBusyAgentsDoNotKeepTheMicrophoneOpenForHours() async {
        let badge = Badge()
        let (a, _, host) = await voiceSession(badge)
        a.enterBackground()
        host.list[0].status = .working
        let start = Date()
        // An agent works the whole time: that outlasts the 10 minutes, not the 30.
        for minute in stride(from: 5.0, through: 29, by: 4) {
            let t = start.addingTimeInterval(minute * 60)
            await a.checkAgents(at: t); a.checkIdle(now: t)
            XCTAssertEqual(a.phase, .ready, "ended at minute \(minute)")
        }
        let t = start.addingTimeInterval(Assistant.awayLimit + 5)
        await a.checkAgents(at: t); a.checkIdle(now: t)
        guard case .failed(let why) = a.phase else { return XCTFail("still \(a.phase)") }
        XCTAssertTrue(why.contains("30 minutes after you last spoke"))
        XCTAssertFalse(badge.up)
    }

    func testADropInTheBackgroundEndsTheSessionAndStaysEnded() async {
        let badge = Badge()
        let (a, live, _) = await voiceSession(badge)
        a.enterBackground()
        let sent = live.sent.count
        await a.handle(.closed("connection_lost"))
        XCTAssertEqual(a.phase, .failed("The connection was lost. Start the session again."))
        XCTAssertFalse(badge.up); XCTAssertFalse(a.listening)
        XCTAssertEqual(live.sent.count, sent, "no new session.start from the background")
    }

    func testTheCardFollowsTheMicrophone() async {
        let badge = Badge()
        let (a, _, _) = await voiceSession(badge)
        a.setListening(false)
        a.setListening(true)
        XCTAssertEqual(badge.modes, [.listening, .muted, .listening])
        a.stop()
    }

    // MARK: The orb says what the microphone does

    func testACaptionOnlyWhileTheMicrophoneIsOpen() {
        func line(voiceOn: Bool = true, listening: Bool, paused: Bool = false, thinking: Bool = false, heard: String = "") -> OrbLayer.MicLine {
            OrbLayer.micLine(voiceOn: voiceOn, listening: listening, paused: paused, thinking: thinking, heard: heard)
        }
        // Unmuted.
        XCTAssertEqual(line(listening: true, heard: " numbers first "), .caption("numbers first"))
        XCTAssertEqual(line(listening: true), .status("Listening", live: true))
        XCTAssertEqual(line(listening: true, thinking: true), .status("Working", live: true))
        XCTAssertEqual(line(listening: true, heard: "   "), .status("Listening", live: true), "blank audio is no caption")
        // Muted: the state wins over words left from before the tap.
        XCTAssertEqual(line(listening: false, heard: "numbers first"), .status("Muted. Tap the orb.", live: false))
        XCTAssertEqual(line(listening: false, thinking: true), .status("Muted. Tap the orb.", live: false))
        // A call holds the microphone, or voice is off.
        XCTAssertEqual(line(listening: true, paused: true, heard: "numbers"), .status("Paused by another app. Tap the orb to resume.", live: false))
        XCTAssertEqual(line(voiceOn: false, listening: false, heard: "numbers"), .status("Voice is off. Tap Aa to type.", live: false))
    }

    func testTheCaptionShowsTheNewestWords() {
        XCTAssertEqual(OrbLayer.captionTail("numbers first", limit: 60), "numbers first")
        let long = "numbers first, the labels can wait, and I want one line per sensor with the newest value at the right edge of the plot"
        let tail = OrbLayer.captionTail(long, limit: 60)
        XCTAssertTrue(tail.hasPrefix("…") && tail.hasSuffix("right edge of the plot"), tail)
        XCTAssertLessThanOrEqual(tail.count, 61)
        XCTAssertTrue(long.hasSuffix(String(tail.dropFirst())), "cut at a word, nothing changed")
        XCTAssertEqual(OrbLayer.captionTail(String(repeating: "a", count: 90), limit: 60).count, 61, "one long word still fits")
    }

    func testAStepOutsideTheTotalShowsNoStepper() {
        XCTAssertEqual(Assistant.steps(["step": 2, "of": 5]).map { [$0.at, $0.of] }, [2, 5])
        XCTAssertNil(Assistant.steps(["step": 6, "of": 5]))
        XCTAssertNil(Assistant.steps(["step": 1, "of": 30]), "30 capsules do not fit the bubble")
        XCTAssertNil(Assistant.steps(["question": "Which one?"]))
    }

    func testALineSaidInAnotherSpaceIsMarked() {
        XCTAssertEqual(OrbLayer.otherSpace(said: "shipyard", front: "plotter"), "shipyard")
        XCTAssertNil(OrbLayer.otherSpace(said: "plotter", front: "plotter"))
        XCTAssertNil(OrbLayer.otherSpace(said: nil, front: "plotter"), "a line with no space has no mark")
        XCTAssertNil(OrbLayer.otherSpace(said: "shipyard", front: nil), "no space in front: no other space")
    }

    /// 2026-12-04: the voice reads the backend's line aloud, and those words stayed in the buffer. The next line then
    /// counted as "already begun" and kept the first line's space: a line about one project showed another's logo.
    func testANewLineTakesTheSpaceInFrontAfterASwitch() async {
        let (a, _, host) = await voiceSession(Badge())
        host.front = "shipyard"
        await a.handle(.text("The build in shipyard is green."))
        await a.handle(.said("The build in shipyard is green."))   // the voice reads it
        XCTAssertEqual(a.saidSpace, "shipyard")
        host.front = "plotter"
        await a.handle(.text("The new task in plotter has started."))
        XCTAssertEqual(a.saidSpace, "plotter", "the new line kept the old space")
        XCTAssertNil(OrbLayer.otherSpace(said: a.saidSpace, front: host.front), "a line about the space in front has no other project's mark")
        // A line that stays while the user switches still shows where it was said.
        host.front = "shipyard"
        XCTAssertEqual(OrbLayer.otherSpace(said: a.saidSpace, front: host.front), "plotter")
    }

    /// The spoken line grows word by word. The words do not change the card, so the options under it are not made again.
    func testSpokenWordsLeaveTheCardAlone() async {
        let (a, _, _) = await voiceSession(Badge())
        a.demo("plan", host: FakeHost())
        let card = a.card, items = a.thread.count
        XCTAssertNotNil(card)
        for word in ["Which ", "format ", "do ", "you ", "plot?"] { await a.handle(.said(word)) }
        XCTAssertEqual(a.card, card); XCTAssertEqual(a.thread.count, items)
        XCTAssertEqual(OrbLayer.saidLines, 3)
        XCTAssertEqual(OrbLayer.saidWindow(fontSize: 18), 66, "three lines of the 18 pt line")
    }

    /// The confirmation card is a setting on iPhone, iPad and Apple Vision Pro. On the Mac it always comes.
    func testAPromptGoesAtOnceOnlyWhereTheSettingIsAndIsOff() async {
        XCTAssertTrue(Assistant.asksFirst(setting: true, settable: true))
        XCTAssertFalse(Assistant.asksFirst(setting: false, settable: true))
        XCTAssertTrue(Assistant.asksFirst(setting: false, settable: false), "the setting does nothing on the Mac")
        let (a, live, host) = await voiceSession(Badge())
        XCTAssertTrue(a.askBeforePrompt, "the card is the default")
        // On: the card with its project comes first, and nothing is sent.
        a.hasAskSetting = true
        await a.handle(.call(ToolCall(id: "c1", name: "prompt_agent", args: ["space": "shipyard", "text": "Add a changelog."])))
        XCTAssertEqual(a.card, .prompt(space: "shipyard", text: "Add a changelog.")); XCTAssertEqual(a.card?.space, "shipyard")
        XCTAssertTrue(host.prompts.isEmpty)
        // Off: no card, sent at once.
        a.askBeforePrompt = false
        await a.handle(.call(ToolCall(id: "c2", name: "prompt_agent", args: ["space": "shipyard", "text": "Add a licence."])))
        XCTAssertEqual(host.prompts.last, "pane p2: Add a licence.")
        XCTAssertEqual(a.card, .prompt(space: "shipyard", text: "Add a changelog."), "another prompt closed a confirmation that still waits")
        XCTAssertTrue(live.results.last?.hasPrefix("Sent at once") == true)
        // The same words for another space leave it open.
        await a.handle(.call(ToolCall(id: "c2a", name: "prompt_agent", args: ["space": "plotter", "text": "Add a changelog."])))
        XCTAssertEqual(host.prompts.last, "plotter: Add a changelog."); XCTAssertEqual(a.card, .prompt(space: "shipyard", text: "Add a changelog."))
        // A next step of the task in progress leaves it open too.
        await a.handle(.call(ToolCall(id: "c2b", name: "prompt_agent", args: ["space": "shipyard", "text": "Use MIT.", "continues": true])))
        XCTAssertEqual(host.prompts.last, "pane p2: Use MIT."); XCTAssertEqual(a.card, .prompt(space: "shipyard", text: "Add a changelog."))
        a.dismissCard(); XCTAssertNil(a.card)
        // Off, but on the Mac: the card comes.
        a.hasAskSetting = false
        await a.handle(.call(ToolCall(id: "c3", name: "prompt_agent", args: ["space": "shipyard", "text": "Add a readme."])))
        XCTAssertEqual(a.card, .prompt(space: "shipyard", text: "Add a readme.")); XCTAssertEqual(host.prompts.last, "pane p2: Use MIT.")
        a.askBeforePrompt = true; a.stop()
    }

    /// 2026-12-05: "which build is this?" The assistant knows the build it runs in, and Settings shows the same text.
    func testTheAssistantKnowsItsBuild() {
        XCTAssertEqual(AppBuild.text(version: "1.2", build: "345"), "Sidra 1.2, build 345")
        XCTAssertTrue(AssistantTools.backend(.code).contains(AppBuild.text)); XCTAssertTrue(AssistantTools.backend(.plan).contains(AppBuild.text))
    }

    /// 2026-12-04: an update from another space came in while "send this?" was open, and took its place.
    func testAConfirmationStaysWhenAnUpdateComesIn() async {
        let (a, _, host) = await voiceSession(Badge())
        a.voiceOn = false   // the hint stays on the card
        await a.handle(.call(ToolCall(id: "c1", name: "prompt_agent", args: ["space": "shipyard", "text": "Add a changelog."])))
        let ask = AssistantCard.prompt(space: "shipyard", text: "Add a changelog.")
        XCTAssertEqual(a.card, ask)
        await a.handle(.call(ToolCall(id: "t1", name: "turn_update", args: ["space": "plotter", "summary": "The parser is in.", "verdict": "clean"])))
        XCTAssertEqual(a.card, ask, "the update took the confirmation's place")
        XCTAssertTrue(a.thread.last.map { a.waits($0.id) } == true, "the update's buttons wait for their turn")
        XCTAssertEqual(a.thread.first { $0.id == a.cardItem }?.body, .card(ask), "the confirmation keeps its buttons in the text view")
        XCTAssertTrue(a.thread.contains { $0.body == .card(.turn(space: "plotter", summary: "The parser is in.", verdict: "clean", didYouKnow: nil)) }, "the update is in the text view")
        // The yes sends the prompt; then the update shows.
        await a.handle(.call(ToolCall(id: "c2", name: "prompt_agent", args: ["space": "shipyard", "text": "Add a changelog.", "confirmed": true])))
        XCTAssertEqual(host.prompts.last, "pane p2: Add a changelog.")
        XCTAssertEqual(a.card, .turn(space: "plotter", summary: "The parser is in.", verdict: "clean", didYouKnow: nil))
        // A dismissal shows what waited, too. Then nothing is left behind.
        await a.handle(.call(ToolCall(id: "c3", name: "prompt_agent", args: ["space": "shipyard", "text": "Add a licence."])))
        await a.handle(.call(ToolCall(id: "t2", name: "turn_update", args: ["space": "plotter", "summary": "9 tests pass.", "verdict": "clean"])))
        await a.handle(.call(ToolCall(id: "t3", name: "turn_update", args: ["space": "plotter", "summary": "10 tests pass.", "verdict": "clean"])))
        a.dismissCard()
        XCTAssertEqual(a.card, .turn(space: "plotter", summary: "9 tests pass.", verdict: "clean", didYouKnow: nil), "the first that waited shows first")
        // One that comes now does not pass the one that still waits.
        await a.handle(.call(ToolCall(id: "t4", name: "turn_update", args: ["space": "plotter", "summary": "11 tests pass.", "verdict": "clean"])))
        XCTAssertEqual(a.card, .turn(space: "plotter", summary: "9 tests pass.", verdict: "clean", didYouKnow: nil))
        a.dismissCard()
        XCTAssertEqual(a.card, .turn(space: "plotter", summary: "10 tests pass.", verdict: "clean", didYouKnow: nil), "the second was lost")
        a.dismissCard()
        XCTAssertEqual(a.card, .turn(space: "plotter", summary: "11 tests pass.", verdict: "clean", didYouKnow: nil))
        XCTAssertEqual(a.cardItem, a.thread.last?.id, "the open card is its own thread item")
        a.dismissCard(); XCTAssertNil(a.card)
        a.stop()
    }

    func testTheWordsNameOneOptionOrNone() {
        XCTAssertEqual(Assistant.namedOption("Option 2: Keep 3 retries"), 2, "a tap names its own number")
        XCTAssertEqual(Assistant.namedOption("two"), 2)
        XCTAssertEqual(Assistant.namedOption("Number 3, please."), 3)
        XCTAssertNil(Assistant.namedOption("yes, go ahead"))
        XCTAssertNil(Assistant.namedOption("one or two, you choose"), "two numbers name no option")
        XCTAssertNil(Assistant.namedOption("use port 8080"))
    }

    func testGreyMeansMutedAndConnectingIsNotMuted() {
        XCTAssertFalse(OrbLayer.orbMuted(.connecting, voiceOn: true, listening: false), "connecting drew as muted")
        XCTAssertTrue(OrbLayer.orbMuted(.ready, voiceOn: true, listening: false))
        XCTAssertFalse(OrbLayer.orbMuted(.ready, voiceOn: true, listening: true))
        XCTAssertFalse(OrbLayer.orbMuted(.ready, voiceOn: false, listening: false), "voice off is not mute")
        XCTAssertEqual(OrbLayer.orbLabel(.connecting, voiceOn: true, listening: false, paused: false), "Voice orb, connecting.")
        XCTAssertEqual(OrbLayer.orbLabel(.ready, voiceOn: true, listening: false, paused: false), "Voice orb, muted. Activate to listen.")
        XCTAssertEqual(OrbLayer.orbLabel(.ready, voiceOn: true, listening: true, paused: false), "Voice orb, listening. Activate to mute.")
        XCTAssertEqual(OrbLayer.orbLabel(.ready, voiceOn: false, listening: false, paused: false), "Voice orb. Voice is off.")
    }

    func testMuteKeepsTheSessionAndStopsTheFrames() async {
        let (a, live, _) = await voiceSession(Badge())
        XCTAssertTrue(a.listening)
        a.toggleMic()
        XCTAssertFalse(a.listening); XCTAssertEqual(a.phase, .ready, "muting does not end the session")
        XCTAssertEqual(live.types.last, "session.input_audio.append", "the half second of silence that ends the turn")
        a.toggleMic()
        XCTAssertTrue(a.listening)
        a.stop()
    }

    // MARK: The bars in the orb

    func testBarsShowSoundAndNothingElse() {
        XCTAssertEqual(VoiceOrb.bars([Double](repeating: 0, count: 7)), [Double](repeating: 0, count: 7), "silence drew bars")
        XCTAssertEqual(VoiceOrb.bars([0.03, 0.05, 0, 0.01, 0.02, 0.04, 0.059]), [Double](repeating: 0, count: 7), "room noise drew bars")
        XCTAssertEqual(VoiceOrb.bars([0.5, 0.8, 0.03, 1.4, 0.2, 0.6, 0.4]), [0.5, 0.8, 0, 1, 0.2, 0.6, 0.4])
        XCTAssertEqual(VoiceOrb.bars([0.5]), [0.5, 0, 0, 0, 0, 0, 0], "a short list must not crash")
        // Reduce Motion: four levels, and a sound that passes the floor is never rounded away.
        XCTAssertEqual(VoiceOrb.bars([0.07, 0.3, 0.55, 0.9, 0, 1, 0.13], steps: 4), [0.25, 0.25, 0.5, 1, 0, 1, 0.25])
    }

    func testTheBandsGateSilenceAndRoomNoise() {
        let n = VoiceInput.fftSize
        func tone(_ amp: Float) -> [Float] { (0..<n).map { amp * sin(Float($0) * 0.3) } }
        XCTAssertEqual(AssistantAudio.bands(tone(0.008), gate: AssistantAudio.micGate).reduce(0, +), 0, "room noise moved the orb")
        XCTAssertGreaterThan(AssistantAudio.bands(tone(0.3), gate: AssistantAudio.micGate).reduce(0, +), 0)
        XCTAssertGreaterThan(AssistantAudio.bands(tone(0.008)).reduce(0, +), 0, "quiet playback still shows")
        XCTAssertEqual(AssistantAudio.bands([Float](repeating: 0, count: n)).reduce(0, +), 0)
    }

    func testTheOrbFollowsTheMicrophoneThePlaybackAndTheMute() async {
        let (a, _, _) = await voiceSession(Badge())
        let loud = [0.5, 0.8, 0.3, 0.7, 0.2, 0.6, 0.4], soft = [0.2, 0.1, 0.3, 0.1, 0.2, 0.1, 0.2], zero = [Double](repeating: 0, count: 7)
        a.setBands(mine: true, loud)
        XCTAssertEqual(a.bands, loud, "your voice")
        a.setBands(mine: true, zero); a.setBands(mine: false, soft)
        XCTAssertEqual(a.bands, soft, "Sidra's voice")
        // Muted: the microphone shows nothing, the voice still does.
        a.setBands(mine: true, loud); a.toggleMic()
        XCTAssertEqual(a.bands, soft)
        a.setBands(mine: true, loud)
        XCTAssertEqual(a.bands, soft, "a muted microphone moved the orb")
        a.toggleMic()
        // Off the screen nothing is stored, and what was there is cleared.
        a.enterBackground()
        XCTAssertEqual(a.bands, zero)
        a.setBands(mine: false, loud)
        XCTAssertEqual(a.bands, zero)
        a.enterForeground()
        a.setBands(mine: false, loud)
        XCTAssertEqual(a.bands, loud)
        // The audio stops: no stale motion.
        a.voiceOn = false
        XCTAssertEqual(a.bands, zero)
        a.stop()
    }

    // MARK: Spaces by name (made-up names; the app reads the real ones from herdr while it runs)

    private static let spaces = ["shipyard", "Atlas", "kanvas", "ledger", "harbor", "clinic", "sidra", "orchard_nl", "lumen", "tidy", "depot2",
                                 "baazar-v3", "ruby", "vault-app", "teepee", "relay", "oak", "lingo", "cutter", "~"]

    func testASpokenNameFindsItsSpace() {
        func m(_ s: String) -> String? { HerdrHost.match(s, in: Self.spaces) }
        // As said.
        XCTAssertEqual(m("Orchard"), "orchard_nl"); XCTAssertEqual(m("orchard nl"), "orchard_nl"); XCTAssertEqual(m("orchard_nl"), "orchard_nl")
        XCTAssertEqual(m("the Orchard space"), "orchard_nl"); XCTAssertEqual(m("switch to my Orchard workspace please"), "orchard_nl")
        XCTAssertEqual(m("ship yard"), "shipyard"); XCTAssertEqual(m("Atlas"), "Atlas"); XCTAssertEqual(m("vault"), "vault-app")
        XCTAssertEqual(m("depot two"), "depot2"); XCTAssertEqual(m("tee pee"), "teepee"); XCTAssertEqual(m("baazar"), "baazar-v3")
        XCTAssertEqual(m("home"), "~"); XCTAssertEqual(m("tilde"), "~"); XCTAssertEqual(m("~"), "~")
        // As misheard.
        XCTAssertEqual(m("orchad"), "orchard_nl"); XCTAssertEqual(m("lumin"), "lumen"); XCTAssertEqual(m("canvas"), "kanvas")
        XCTAssertEqual(m("Bazar"), "baazar-v3"); XCTAssertEqual(m("tidi"), "tidy")
        XCTAssertNil(m("rubie"), "two letters off in a short name is too far to guess")
        // Not a space: nothing is better than the wrong window.
        XCTAssertNil(m("the weather")); XCTAssertNil(m("")); XCTAssertNil(m("space"))
        XCTAssertNil(HerdrHost.match("api", in: ["app", "abi"]), "two names as near as each other: no guess")
        XCTAssertEqual(HerdrHost.distance("orchad", "orchard"), 1); XCTAssertEqual(HerdrHost.distance("", "abc"), 3); XCTAssertEqual(HerdrHost.distance("same", "same"), 0)
    }

    func testTheBackendIsToldTheSpacesAndAFailedSwitchSaysSo() async {
        let (a, live, host) = await session(.code)
        func notes() -> [String] {
            live.sent.compactMap { ($0["item"] as? [String: Any]).flatMap { i in (i["content"] as? [[String: Any]])?.first?["text"] as? String } }.filter { $0.hasPrefix("Spaces:") }
        }
        XCTAssertEqual(notes(), [], "the start's own context lists the spaces")
        XCTAssertTrue(live.lastMessage?.contains("Spaces: plotter") == true)
        let before = live.types.filter { $0 == "response.create" }.count
        await a.checkAgents(); await a.checkAgents()
        XCTAssertEqual(notes().count, 0, "nothing changed: not told again")
        // A space is made during the session: the backend hears, and is not asked to answer.
        host.list.append(AgentState(space: "orchard_nl", pane: "p3", status: .idle))
        await a.checkAgents()
        XCTAssertEqual(notes().last, "Spaces: plotter, shipyard, orchard_nl. In front: plotter.")
        XCTAssertEqual(live.types.filter { $0 == "response.create" }.count, before, "the list of spaces asks for no answer")
        // A switch that fails says that nothing changed, and which names there are.
        let failed = await a.run(ToolCall(id: "s1", name: "switch_space", args: ["name": "nowhere"]))
        XCTAssertTrue(failed.hasPrefix("Could not show nowhere") && failed.contains("Nothing changed") && failed.contains("orchard_nl"), failed)
        let ok = await a.run(ToolCall(id: "s2", name: "switch_space", args: ["name": "orchard_nl"]))
        XCTAssertEqual(ok, "Now showing orchard_nl."); XCTAssertEqual(host.shown, ["nowhere", "orchard_nl"])
        a.stop()
    }

    /// The real backend with twenty made-up spaces: "Switch to Orchard" must call the tool with a name that is in the
    /// list it was sent, also for a name said loosely or misheard. No name is in the prompt.
    func testTheRealBackendSwitchesByTheListedName() async throws {
        guard let key = ProcessInfo.processInfo.environment["OPENAI_API_KEY"], !key.isEmpty else { throw XCTSkip("no OPENAI_API_KEY") }
        Self.defaults.removeObject(forKey: Assistant.digestKey)
        let a = Assistant(defaults: Self.defaults), host = FakeHost()
        host.list = Self.spaces.enumerated().map { AgentState(space: $1, pane: "p\($0)", status: .idle) }
        a.voiceOn = false
        a.start(.code, host: host, link: LiveSocket(key: key))
        func wait(_ what: String, _ done: () -> Bool) async throws {
            for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(200)) }
            XCTAssertTrue(done(), "timed out waiting for " + what + "; phase \(a.phase), thread \(a.thread.map(\.body))")
        }
        try await wait("the first line") { a.thread.contains { if case .assistant = $0.body { true } else { false } } && !a.thinking }
        a.send("Switch to Orchard.")
        try await wait("the switch") { !host.shown.isEmpty }
        XCTAssertEqual(host.shown.last, "orchard_nl", "the backend must pass the listed name, not what was said")
        try await wait("the answer") { !a.thinking }
        a.send("Now go to the lumin one.")
        try await wait("the second switch") { host.shown.count >= 2 }
        XCTAssertEqual(host.shown.last, "lumen")
        a.stop()
    }

    // MARK: What another space has for you waits until you go there (Apple Vision Pro, iPad, Mac)

    func testReportsFromAnotherSpaceWaitUntilYouGoThere() {
        func q(_ space: String, _ pane: String) -> AgentReport { AgentReport(agent: AgentState(space: space, pane: pane, status: .blocked), question: true) }
        func t(_ space: String, _ pane: String, skill: String? = nil) -> AgentReport { AgentReport(agent: AgentState(space: space, pane: pane, status: .done), question: false, skill: skill) }
        let now = [AgentState(space: "orchard", pane: "p9", status: .blocked), AgentState(space: "plotter", pane: "p1", status: .blocked),
                   AgentState(space: "lumen", pane: "p3", status: .done)]
        // The space in front: at once. Other spaces: held, a question with the chime, a finished turn without.
        var r = Assistant.route(new: [q("plotter", "p1"), q("orchard", "p9")], held: [], now: now, front: "plotter", holds: true)
        XCTAssertEqual(r.deliver, [q("plotter", "p1")]); XCTAssertEqual(r.held, [q("orchard", "p9")]); XCTAssertTrue(r.chime)
        r = Assistant.route(new: [t("lumen", "p3", skill: "code-audit")], held: r.held, now: now, front: "plotter", holds: true)
        XCTAssertEqual(r.deliver, []); XCTAssertEqual(r.held, [q("orchard", "p9"), t("lumen", "p3", skill: "code-audit")]); XCTAssertFalse(r.chime, "a finished turn waits without a sound")
        // Nothing new: both still wait, once each, and the chime does not play again.
        let both = r.held
        r = Assistant.route(new: [], held: both, now: now, front: "plotter", holds: true)
        XCTAssertEqual(r.held, both); XCTAssertFalse(r.chime)
        // You go to one of them: its report goes out, the other still waits.
        r = Assistant.route(new: [], held: both, now: now, front: "lumen", holds: true)
        XCTAssertEqual(r.deliver, [t("lumen", "p3", skill: "code-audit")]); XCTAssertEqual(r.held, [q("orchard", "p9")])
        // The agent got its answer in the terminal, or works again: what was held is old, and goes without a word.
        let moved = [AgentState(space: "orchard", pane: "p9", status: .working), AgentState(space: "lumen", pane: "p3", status: .working)]
        r = Assistant.route(new: [], held: both, now: moved, front: "plotter", holds: true)
        XCTAssertEqual(r.deliver, []); XCTAssertEqual(r.held, [])
        // iPhone, or no space in front yet: at once, as before.
        XCTAssertEqual(Assistant.route(new: [q("orchard", "p9")], held: [], now: now, front: "plotter", holds: false).deliver, [q("orchard", "p9")])
        XCTAssertEqual(Assistant.route(new: [q("orchard", "p9")], held: [], now: now, front: nil, holds: true).deliver, [q("orchard", "p9")])
    }

    func testHeldReportsAreNotSpokenChimeOnceAndGoOutOnFocus() async {
        let (a, live, host) = await session(.code)
        host.holdsOtherSpaces = true
        func events(_ part: String) -> [String] {
            live.sent.compactMap { ($0["item"] as? [String: Any]).flatMap { i in (i["content"] as? [[String: Any]])?.first?["text"] as? String } }.filter { $0.hasPrefix("Event:") && $0.contains(part) }
        }
        let answers = { live.types.filter { $0 == "response.create" }.count }
        let before = answers()
        // The agent of a space you are not in asks.
        host.list[1].status = .working; await a.checkAgents()
        host.list[1].status = .blocked; await a.checkAgents()
        XCTAssertEqual(a.heldSpaces.map(\.name), ["shipyard"]); XCTAssertEqual(a.heldSpaces.first?.question, true)
        XCTAssertEqual(events("waits with a question"), [], "a held question is not sent to be spoken")
        XCTAssertEqual(answers(), before, "no answer is asked for: the focused work is not interrupted")
        XCTAssertEqual(a.chimes, 1, "one chime for the question")
        await a.checkAgents(); await a.checkAgents()
        XCTAssertEqual(a.chimes, 1, "and not again while it waits")
        // It answers itself in its terminal and ends its turn: the question is gone, the finished turn waits, silently.
        host.list[1].status = .working; await a.checkAgents()
        XCTAssertEqual(a.heldSpaces.map(\.name), [], "the question is no longer open")
        host.list[1].status = .done; await a.checkAgents()
        XCTAssertEqual(a.heldSpaces.map(\.name), ["shipyard"]); XCTAssertEqual(a.heldSpaces.first?.question, false)
        XCTAssertEqual(events("ended a turn"), []); XCTAssertEqual(a.chimes, 1, "a finished turn has no chime")
        // The space in front ends a turn: reported at once.
        host.list[0].status = .done; await a.checkAgents()
        XCTAssertEqual(events("ended a turn").count, 1); XCTAssertTrue(events("ended a turn")[0].contains("space plotter"))
        // You go to the other space: its turn is reported now.
        host.front = "shipyard"; await a.checkAgents()
        XCTAssertEqual(a.heldSpaces.map(\.name), []); XCTAssertEqual(events("ended a turn").count, 2); XCTAssertTrue(events("ended a turn")[1].contains("space shipyard"))
        a.stop()
    }

    func testTheChimeIsShortAndDoesNotClick() {
        let d = Assistant.chime
        let n = d.count / 2
        XCTAssertEqual(Double(n) / LiveCodec.rate, 0.2, accuracy: 0.01, "a fifth of a second")
        let s = d.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        XCTAssertLessThan(abs(Int(s[0])), 200); XCTAssertLessThan(abs(Int(s[n - 1])), 400, "it starts and ends near silence")
        let peak = s.map { abs(Int($0)) }.max() ?? 0
        XCTAssertGreaterThan(peak, 3000, "audible"); XCTAssertLessThan(peak, 9000, "and quieter than the voice")
    }

    // MARK: Confirming an instruction: once for a task, again when the task changes

    func testAFollowUpNeedsBothTheBackendsReadingAndTheSameSpace() {
        XCTAssertTrue(Assistant.continuesTask(space: "plotter", task: "plotter", says: true))
        XCTAssertFalse(Assistant.continuesTask(space: "plotter", task: "plotter", says: false), "the backend reads it as another task")
        XCTAssertFalse(Assistant.continuesTask(space: "shipyard", task: "plotter", says: true), "another space is another task, whatever the backend says")
        XCTAssertFalse(Assistant.continuesTask(space: "plotter", task: nil, says: true), "no task yet: the first instruction asks")
        XCTAssertFalse(Assistant.continuesTask(space: nil, task: nil, says: true))
    }

    func testOneYesCoversTheTaskAndAChangeOfTaskAsksAgain() async {
        let (a, _, host) = await session(.code)
        func prompt(_ text: String, space: String? = nil, confirmed: Bool = false, continues: Bool = false) async -> String {
            var args: [String: Any] = ["text": text, "confirmed": confirmed, "continues": continues]
            if let space { args["space"] = space }
            return await a.run(ToolCall(id: UUID().uuidString, name: "prompt_agent", args: args))
        }
        // The first instruction of a task: a card, nothing sent, also when the backend claims it continues something.
        var r = await prompt("Add validation to the signup form.", continues: true)
        XCTAssertTrue(r.hasPrefix("Card shown")); XCTAssertEqual(a.card, .prompt(space: "plotter", text: "Add validation to the signup form.")); XCTAssertTrue(host.prompts.isEmpty)
        r = await prompt("Add validation to the signup form.", confirmed: true)
        XCTAssertEqual(r, "Sent."); XCTAssertEqual(host.prompts.count, 1); XCTAssertEqual(a.task, "plotter")
        // A follow-up inside that task: sent, no card.
        r = await prompt("Show the error under each field.", continues: true)
        XCTAssertEqual(r, "Sent, as the next step of the task in progress."); XCTAssertNil(a.card); XCTAssertEqual(host.prompts.count, 2)
        // Another feature in the same space: the backend says it does not continue, so the card comes back.
        r = await prompt("Write release notes for the last version.", continues: false)
        XCTAssertTrue(r.hasPrefix("Card shown")); XCTAssertEqual(host.prompts.count, 2)
        a.dismissCard()
        // Another space: a card, even when the backend calls it a continuation.
        r = await prompt("Restart the build.", space: "shipyard", continues: true)
        XCTAssertTrue(r.hasPrefix("Card shown")); XCTAssertEqual(host.prompts.count, 2)
        r = await prompt("Restart the build.", space: "shipyard", confirmed: true)
        XCTAssertEqual(host.prompts.count, 3); XCTAssertEqual(a.task, "shipyard", "the task in progress is now the one in the other space")
        // Back in the first space the earlier task is not in progress any more: ask.
        r = await prompt("And add a test for it.", space: "plotter", continues: true)
        XCTAssertTrue(r.hasPrefix("Card shown")); XCTAssertEqual(host.prompts.count, 3)
        // A new project, another mode and the end of the session each end the task.
        _ = await a.run(ToolCall(id: "n", name: "new_project", args: ["name": "orbit", "confirmed": true]))
        XCTAssertNil(a.task)
        _ = await prompt("Restart the build.", space: "shipyard", confirmed: true); XCTAssertEqual(a.task, "shipyard")
        a.setMode(.plan); XCTAssertNil(a.task)
        _ = await prompt("Restart the build.", space: "shipyard", confirmed: true)
        a.stop(); XCTAssertNil(a.task)
    }

    /// The real backend, with made-up work: one yes for a task, no card for its follow-up, a card again for a
    /// request about something else. Nothing in the prompt names these requests.
    func testTheRealBackendAsksOncePerTask() async throws {
        guard let key = ProcessInfo.processInfo.environment["OPENAI_API_KEY"], !key.isEmpty else { throw XCTSkip("no OPENAI_API_KEY") }
        Self.defaults.removeObject(forKey: Assistant.digestKey)
        let a = Assistant(defaults: Self.defaults), host = FakeHost()
        a.voiceOn = false
        a.start(.code, host: host, link: LiveSocket(key: key))
        func wait(_ what: String, _ done: () -> Bool) async throws {
            for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(200)) }
            XCTAssertTrue(done(), "timed out waiting for " + what + "; card \(String(describing: a.card)), prompts \(host.prompts), thread \(a.thread.suffix(3).map(\.body))")
        }
        func isPrompt() -> Bool { if case .prompt = a.card { true } else { false } }
        try await wait("the first line") { a.thread.contains { if case .assistant = $0.body { true } else { false } } && !a.thinking }
        a.send("Tell the agent in plotter to add input validation to the signup form.")
        try await wait("the confirm card") { isPrompt() }
        XCTAssertTrue(host.prompts.isEmpty, "the first instruction of a task waits for a yes")
        try await wait("the answer") { !a.thinking }
        a.send("Yes, send it.")
        try await wait("the instruction") { host.prompts.count == 1 }
        try await wait("the answer") { !a.thinking }
        // A natural follow-up inside the same task.
        a.send("Also make it show the error message under each field.")
        try await wait("the follow-up, sent without a second yes") { host.prompts.count == 2 || isPrompt() }
        XCTAssertEqual(host.prompts.count, 2, "a follow-up inside the task asked for a second yes")
        try await wait("the answer") { !a.thinking }
        // Something else entirely, for another space.
        a.send("Separately: ask the agent in shipyard to rotate the deploy keys.")
        try await wait("a card for the new task") { isPrompt() || host.prompts.count == 3 }
        XCTAssertEqual(host.prompts.count, 2, "a request for another space went out without a yes")
        XCTAssertTrue(isPrompt())
        a.stop()
    }

    /// Apple Vision Pro: the orb's window keeps its place because it stays open with a grey orb when the session
    /// ends. In a window that is not its own (iPad, Mac) an ended session shows nothing.
    func testTheOrbStaysInItsOwnWindowWhenTheSessionEnds() {
        XCTAssertTrue(OrbLayer.parked(.off, ownWindow: true))
        XCTAssertFalse(OrbLayer.parked(.off, ownWindow: false))
        for live in [Assistant.Phase.connecting, .ready] { XCTAssertFalse(OrbLayer.parked(live, ownWindow: true)) }
    }

    func testAClearedThroatIsNotWhatYouSaid() {
        for noise in ["[clears throat]", "(coughing)", "*coughs*", "Ahem.", "Hmm", "mm, uh...", "[BLANK_AUDIO]", "[clears"] {
            XCTAssertEqual(SpokenText.clean(noise), "", noise)
            XCTAssertEqual(OrbLayer.micLine(voiceOn: true, listening: true, paused: false, thinking: false, heard: noise), .status("Listening", live: true), noise)
        }
        XCTAssertEqual(SpokenText.clean("[clears throat] open the shipyard space (coughs)"), "open the shipyard space")
        XCTAssertEqual(SpokenText.clean("Hmm, show me the plotter logs"), "Hmm, show me the plotter logs", "a filler inside a sentence stays")
        XCTAssertEqual(SpokenText.clean("call render(frame) then stop"), "call render(frame) then stop", "brackets around other words stay")
        XCTAssertEqual(SpokenText.clean("show the result (in progress"), "show the result (in progress", "an open bracket with the user's own words stays")
        XCTAssertEqual(SpokenText.clean("show the result (cough"), "show the result", "a marker that is still arriving does not show")
        XCTAssertEqual(VoiceInput.tidy("(clears throat)"), "", "nothing is typed for a cough")
        XCTAssertEqual(SpokenText.clean("call render("), "call render(", "a bracket alone is the user's own")
        XCTAssertEqual(SpokenText.clean("show[clears throat]me the log"), "show me the log", "the words around a marker stay apart")
        XCTAssertEqual(SpokenText.clean("Remove [BLANK_AUDIO] from the parser"), "Remove [BLANK_AUDIO] from the parser", "a marker written like code, inside a sentence, is dictated")
    }

    func testACoughDoesNotStopTheVoiceAndARealWordDoes() async {
        let (a, _, _) = await session(.code)
        await a.handle(.said("The build is"))
        await a.handle(.heard("[clears")); await a.handle(.heard(" throat]"))
        XCTAssertFalse(a.thread.contains { $0.body == .assistant("The build is") }, "a cough does not cut the line the voice speaks")
        await a.handle(.heard(" stop"))
        XCTAssertTrue(a.thread.contains { $0.body == .assistant("The build is") }, "a real word does: the cut line goes to the thread")
        XCTAssertEqual(OrbLayer.micLine(voiceOn: true, listening: true, paused: false, thinking: false, heard: a.heard), .caption("stop"))
        // A cough after your words, while the voice answers them itself: no new word, so nothing is cut again.
        await a.handle(.said("Stopped."))
        await a.handle(.heard(" (coughs)"))
        XCTAssertFalse(a.thread.contains { $0.body == .assistant("Stopped.") })
        a.stop()
    }

    func testAChangeGoesToTheAgentAsWorkAndACheckAsALook() async {
        XCTAssertEqual(Assistant.agentPrompt("Make the save button larger.", kind: "change"), "Make the save button larger. " + Assistant.changeLine)
        XCTAssertEqual(Assistant.agentPrompt("Check why the list is slow.", kind: "check"), "Check why the list is slow. " + Assistant.checkLine)
        XCTAssertEqual(Assistant.agentPrompt("Blue", kind: "other"), "Blue", "an answer goes as it is")
        XCTAssertEqual(Assistant.agentPrompt("Blue", kind: nil), "Blue")
        XCTAssertEqual(Assistant.agentPrompt("/compact", kind: "change"), "/compact", "a slash command takes no extra words")
        let once = Assistant.agentPrompt("Fix the login error.", kind: "change")
        XCTAssertEqual(Assistant.agentPrompt(once, kind: "change"), once, "the line is not added twice")
        XCTAssertTrue(Assistant.changeLine.contains("confirmation and review"), "work does not switch the agent's own gates off")
        XCTAssertFalse(Assistant.checkLine.contains("\n") || Assistant.changeLine.contains("\n"), "a new line would send the prompt early")

        // The rules the backend reads: both kinds, an example of each, and the gates.
        let rules = AssistantTools.backend(.code)
        for part in ["kind change", "kind check", "not \"Look at the save button's size.\"", "a change still shows its card first", "confirmed false first"] {
            XCTAssertTrue(rules.contains(part), part)
        }
        let tool = AssistantTools.all.first { $0["name"] as? String == "prompt_agent" }
        XCTAssertEqual((tool?["parameters"] as? [String: Any])?["required"] as? [String], ["text", "kind"])

        // Through the tool: a change still waits for its yes, and the card shows what is sent.
        let (a, _, host) = await session(.code)
        func prompt(_ text: String, kind: String, confirmed: Bool) async -> String {
            await a.run(ToolCall(id: UUID().uuidString, name: "prompt_agent", args: ["text": text, "kind": kind, "confirmed": confirmed]))
        }
        var r = await prompt("Make the save button larger.", kind: "change", confirmed: false)
        XCTAssertTrue(r.hasPrefix("Card shown")); XCTAssertTrue(host.prompts.isEmpty, "a change waits for the yes")
        XCTAssertEqual(a.card, .prompt(space: "plotter", text: "Make the save button larger. " + Assistant.changeLine))
        r = await prompt("Make the save button larger.", kind: "change", confirmed: true)
        XCTAssertEqual(host.prompts, ["plotter: Make the save button larger. " + Assistant.changeLine])
        a.dismissCard()
        _ = await prompt("Is the save button's size set in one place?", kind: "check", confirmed: true)
        XCTAssertEqual(host.prompts.last, "plotter: Is the save button's size set in one place? " + Assistant.checkLine)
    }

    /// A finished turn is reported as a result: the event and the code rules both ask for what changed, the tests,
    /// the next step, and say that the agent does not wait.
    func testAFinishedTurnIsReportedAsAResult() {
        let e = Assistant.turnEnded(space: "plotter", skill: nil, screen: "14 tests pass")
        XCTAssertTrue(e.hasPrefix("the agent in space plotter ended a turn. "))
        XCTAssertTrue(e.contains("nobody waits for its answer")); XCTAssertTrue(e.contains("the tests or the build"))
        XCTAssertTrue(e.contains("next step")); XCTAssertTrue(e.contains("still needs the user's review or test"))
        XCTAssertTrue(e.hasSuffix("Its terminal shows:\n14 tests pass"))
        XCTAssertTrue(Assistant.turnEnded(space: "plotter", skill: "code-audit", screen: "").hasPrefix("the skill code-audit finished in space plotter. "))
        let code = AssistantTools.backend(.code)
        for rule in ["what the agent changed or found", "never a guess", "one next step for the user", "never say \"still waiting for its response\""] {
            XCTAssertTrue(code.contains(rule), "the code rules lost: " + rule)
        }
    }

    /// The real backend, with a made-up terminal: the report names the change and the failed test, and does not wait.
    func testTheRealBackendReportsAFinishedTurnAsAResult() async throws {
        guard let key = ProcessInfo.processInfo.environment["OPENAI_API_KEY"], !key.isEmpty else { throw XCTSkip("no OPENAI_API_KEY") }
        Self.defaults.removeObject(forKey: Assistant.digestKey)
        let a = Assistant(defaults: Self.defaults), host = FakeHost()
        a.voiceOn = false
        a.start(.code, host: host, link: LiveSocket(key: key))
        func wait(_ what: String, _ done: () -> Bool) async throws {
            for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(200)) }
            XCTAssertTrue(done(), "timed out waiting for " + what + "; card \(String(describing: a.card))")
        }
        try await wait("the first line") { a.thread.contains { if case .assistant = $0.body { true } else { false } } && !a.thinking }
        a.event(Assistant.turnEnded(space: "plotter", skill: nil, screen: """
            ⏺ The signup form now refuses an empty email. I changed SignupForm.swift and added a test for it.
              swift test: 41 tests, 40 passed, 1 failed (testLongEmailIsCut)
              I did not run the app on a device.
            ❯
            """))
        func summary() -> String? { if case .turn(_, let s, _, _)? = a.card { s } else { nil } }
        try await wait("the turn report") { summary() != nil && !a.thinking }
        let said = (summary() ?? "").lowercased()
        let spoken = a.thread.compactMap { if case .assistant(let t) = $0.body { t.lowercased() } else { nil } }.suffix(1).joined()
        XCTAssertTrue(said.contains("email"), "the change is missing: " + said)
        XCTAssertTrue(said.contains("fail") || said.contains("40"), "the test state is missing: " + said)
        for text in [said, spoken] { XCTAssertFalse(text.contains("waiting for") || text.contains("still working"), "a finished turn waits: " + text) }
        if case .turn(_, _, let verdict, _)? = a.card { XCTAssertNotEqual(verdict, "clean", "a failed test is not clean") }
        a.stop()
    }

    /// The real backend, with made-up requests: a change is routed as a change, a check as a check.
    func testTheRealBackendTellsAChangeFromACheck() async throws {
        guard let key = ProcessInfo.processInfo.environment["OPENAI_API_KEY"], !key.isEmpty else { throw XCTSkip("no OPENAI_API_KEY") }
        Self.defaults.removeObject(forKey: Assistant.digestKey)
        let a = Assistant(defaults: Self.defaults), host = FakeHost()
        a.voiceOn = false
        a.start(.code, host: host, link: LiveSocket(key: key))
        func wait(_ what: String, _ done: () -> Bool) async throws {
            for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(200)) }
            XCTAssertTrue(done(), "timed out waiting for " + what + "; card \(String(describing: a.card)), prompts \(host.prompts)")
        }
        func cardText() -> String? { if case .prompt(_, let t)? = a.card { t } else { nil } }
        try await wait("the first line") { a.thread.contains { if case .assistant = $0.body { true } else { false } } && !a.thinking }
        a.send("The signup form in plotter lets an empty email through. Sort that out.")
        try await wait("the confirm card") { cardText() != nil }
        XCTAssertTrue(cardText()?.hasSuffix(Assistant.changeLine) == true, "a loose request for a fix went out as: \(cardText() ?? "")")
        XCTAssertTrue(host.prompts.isEmpty, "a change waits for a yes")
        try await wait("the answer") { !a.thinking }
        a.dismissCard()
        a.send("New topic, for shipyard: only tell me whether the deploy script still uses the old key path. Change nothing.")
        try await wait("the confirm card") { cardText() != nil }
        XCTAssertTrue(cardText()?.hasSuffix(Assistant.checkLine) == true, "a check went out as: \(cardText() ?? "")")
        a.stop()
    }
}
