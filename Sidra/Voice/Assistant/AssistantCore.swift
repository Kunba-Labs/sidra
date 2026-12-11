import Foundation

/// The voice assistant (design/html/14-voice-modes.html): you talk to a blob, and a card comes up only when
/// words are not enough. Plan mode settles a plan with you; code mode tells you what each agent turn did.
/// This file is the part with no UI and no network: the cards, the tools the model may call, and the wire
/// format of OpenAI's Live API (checked against the real endpoint on 2026-11-28).
enum AssistantMode: String, CaseIterable, Sendable { case plan, code }

struct ChoiceOption: Equatable, Sendable { var title: String; var detail: String? }
struct Rival: Equatable, Sendable { var name: String; var finding: String }
struct Finding: Equatable, Sendable { var severity: String; var title: String; var detail: String?; var file: String? }
struct SpaceRow: Equatable, Sendable, Identifiable { var name: String; var status: String; var agent: String?; var id: String { name } }
struct PlanLine: Equatable, Sendable { var label: String; var text: String }

/// What a tool shows. One at a time sits under the blob; all of them stay in the thread.
enum AssistantCard: Equatable, Sendable {
    case choice(question: String, options: [ChoiceOption], recommended: Int?)
    case rivals(source: String, rivals: [Rival], gap: String?)
    case findings(source: String, findings: [Finding])
    case settled(title: String, features: [String], later: [String], fixFirst: [String])
    case newProject(name: String, folder: String, agent: String)
    case spaces([SpaceRow])
    /// `menu`: the options are the numbered menu on the agent's screen, so a tap names its number. `send`: the menu's
    /// row without a number that sends ticked answers ("Submit"), drawn as a button.
    /// `details`: an option's description under its title, by the option's place; empty for a card the backend wrote.
    case question(space: String, question: String, options: [String], menu: Bool = false, send: String? = nil, details: [String?] = [])
    case prompt(space: String, text: String)
    case turn(space: String, summary: String, verdict: String, didYouKnow: String?)
}

struct ThreadItem: Identifiable, Equatable {
    enum Body: Equatable { case user(String), assistant(String), card(AssistantCard) }
    let id = UUID()
    var body: Body
}

/// A function call from the backend model.
struct ToolCall: @unchecked Sendable {   // args is JSON: strings, numbers, arrays and dictionaries only
    let id: String
    let name: String
    let args: [String: Any]

    func string(_ k: String) -> String? { (args[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    func strings(_ k: String) -> [String] { args[k] as? [String] ?? [] }
    func dicts(_ k: String) -> [[String: Any]] { args[k] as? [[String: Any]] ?? [] }
    var confirmed: Bool { args["confirmed"] as? Bool ?? false }
}

/// The version and build number of this app, as Settings shows them and as the assistant says them.
enum AppBuild {
    static func text(version: String, build: String) -> String { "Sidra \(version), build \(build)" }
    static var text: String {
        let info = Bundle.main.infoDictionary
        return text(version: info?["CFBundleShortVersionString"] as? String ?? "?", build: info?["CFBundleVersion"] as? String ?? "?")
    }
}

enum AssistantTools {
    private static func tool(_ name: String, _ description: String, _ props: [String: Any] = [:], required: [String] = []) -> [String: Any] {
        ["type": "function", "name": name, "description": description,
         "parameters": ["type": "object", "properties": props, "required": required]]
    }
    private static let str: [String: Any] = ["type": "string"]
    private static let strs: [String: Any] = ["type": "array", "items": ["type": "string"]]
    private static func objs(_ props: [String: Any], _ required: [String]) -> [String: Any] {
        ["type": "array", "items": ["type": "object", "properties": props, "required": required]]
    }
    private static let confirmed: [String: Any] = ["type": "boolean", "description": "false shows the card and waits; true only after the user said yes"]

    private static let step: [String: Any] = ["type": "integer", "description": "plan mode: the number of the question you ask now, 1-based"]
    private static let of: [String: Any] = ["type": "integer", "description": "plan mode: how many questions you plan before the build, 2 to 8"]
    static let all: [[String: Any]] = [
        tool("show_choice", "Show two to four options when the answer has options. The user answers by voice or tap in the next turn.",
             ["question": str, "options": objs(["title": str, "detail": str], ["title"]), "recommended": ["type": "integer", "description": "1-based, omit if none"], "step": step, "of": of],
             required: ["question", "options"]),
        tool("update_plan", "Record what is settled. Send the whole plan each time, one line per label (Goal, User, Market, Scope…).",
             ["lines": objs(["label": str, "text": str], ["label", "text"])], required: ["lines"]),
        tool("show_rivals", "Show the rivals a market check found, one line each, and the gap.",
             ["source": str, "rivals": objs(["name": str, "finding": str], ["name", "finding"]), "gap": str], required: ["rivals"]),
        tool("show_findings", "Show audit or security findings, one line each with its file.",
             ["source": ["type": "string", "description": "Code audit or Security review"],
              "findings": objs(["severity": ["type": "string", "enum": ["high", "medium", "low"]], "title": str, "detail": str, "file": str], ["severity", "title"])],
             required: ["source", "findings"]),
        tool("settle_plan", "Show the settled plan. Call it only when the user says the plan is settled.",
             ["title": str, "features": strs, "later": strs, "fix_first": strs], required: ["title", "features"]),
        tool("list_spaces", "List the herdr spaces on the machine and what each agent does now. Shows them as a card."),
        tool("switch_space", "Show another herdr space. On Apple Vision Pro this opens the space's window, or brings it forward.",
             ["name": ["type": "string", "description": "A name from the newest \"Spaces:\" message, written exactly as it is there. Pick the closest one when the user says it loosely or the speech was misheard."]], required: ["name"]),
        tool("new_project", "Make a new project: a folder, a herdr space and a coding agent in it, then switch there.",
             ["name": ["type": "string", "description": "short, lower case, no spaces"], "confirmed": confirmed], required: ["name"]),
        tool("prompt_agent", "Send an instruction or a slash command to the coding agent of a space. Write the instruction as a clear prompt, not the user's raw words, and keep what the user asked for: a request for a change stays a request to make that change, never one to look at the code or to check it.",
             ["space": ["type": "string", "description": "omit for the space in front"], "text": str, "confirmed": confirmed,
              "kind": ["type": "string", "enum": ["change", "check", "other"], "description": "change: the user wants something made, added, fixed, changed, removed or improved; the agent does the work. check: the user asks only to look, find out, explain or review, and asks for no change. other: an answer to the agent's question, or a slash command. When a request has both (\"find out why and fix it\"), it is a change."],
              "continues": ["type": "boolean", "description": "true when this instruction is a follow-up inside the task that the user and this agent are on now: the next step, a correction, an answer to what the agent just did or to the question it waits on. false when it starts another task, another feature or another topic, also in the same space."]],
             required: ["text", "kind"]),
        tool("cancel_last_instruction", "Stop the coding agent that took the last prompt_agent instruction. Only for an instruction that went to the wrong space. It presses Escape there. The result says if the key went out or if the agent had finished."),
        tool("run_skill", "Run one of the user's skills in the coding agent of the space in front. Its result arrives later as an event.",
             ["skill": ["type": "string", "enum": ["product-planner", "app-icon-lab", "code-audit", "security-review"]], "brief": str, "confirmed": confirmed],
             required: ["skill", "brief"]),
        tool("read_agent", "Read what the coding agent of a space printed last: its answer, or the question it waits on.",
             ["space": ["type": "string", "description": "omit for the space in front"]]),
        tool("show_agent_question", "Show the question a blocked agent asks, in one line, with its options.",
             ["space": str, "question": str, "options": strs], required: ["space", "question"]),
        tool("answer_agent_question", "Answer the question an agent waits on, by pressing the option in its menu. Call it only after the user gave the answer. The result says if the answer went through.",
             ["space": str, "option": ["type": "integer", "description": "the option's number, as on the card"],
              "text": ["type": "string", "description": "the user's own words, for an option that needs them, or when no option fits"],
              "submit": ["type": "boolean", "description": "true to send the ticked answers of a question with several answers"]],
             required: ["space"]),
        tool("set_mode", "Switch between plan mode and code mode when the user asks.", ["mode": ["type": "string", "enum": ["plan", "code"]]], required: ["mode"]),
        tool("turn_update", "Code mode: show what an agent turn did. Two sentences at most. did_you_know is one thing the user may have missed (an untested path, a spec line not built, a risk), or omit it.",
             ["space": str, "summary": str, "verdict": ["type": "string", "enum": ["clean", "watch", "broken"]], "did_you_know": str],
             required: ["space", "summary", "verdict"]),
    ]

    /// STE-80, the register of the voice-dna skill: every line the user hears or reads follows it.
    static let register = """
    How you write and speak, always:
    - One idea per sentence. Twenty words at most. Short, common words.
    - Active voice, present tense. Say what happened, then stop.
    - No filler, no praise, no "great question", no "let me", no summary of what you just said.
    - Numbers as digits. Name files and commands exactly.
    - Never read terminal output aloud. Say what it means.
    """

    static let voice = """
    You are the voice of Sidra, a developer's assistant on a phone or a headset. A backend agent thinks and uses tools; you speak its results.
    \(register)
    - Speak one or two sentences. A card on screen carries lists, options and files: do not read a card aloud, say only what it is for.
    - When the backend shows options, say "Say one, two or three" or similar. Do not list them.
    - The coding agent does the work, you report it. Say "the agent changes the form code", never "I am changing it". When the backend says a turn ended, say that it ended and what the agent found.
    - You can do nothing yourself. Never say that a space is showing, that a window opened or that something was sent, unless the backend's result says so. Hand the request to the backend.
    """

    static func backend(_ mode: AssistantMode) -> String {
        let common = """
        You are Sidra's assistant for a developer who works by voice on a phone. Your text is spoken and shown, so keep it short.
        \(register)
        This app is \(AppBuild.text). Say the version and the build number when the user asks which version or build this is.
        Tools show cards. Use a card when the user must see something: options, rivals, findings, a plan, spaces. After a card, write one sentence that says what it is for.
        new_project and run_skill change things: call them with confirmed false first, then with confirmed true after the user says yes.
        prompt_agent changes things too, and the talk so far decides how much to ask. The first instruction of a task: confirmed false, then confirmed true after the yes. While that task is in progress, a follow-up inside its scope needs no second yes: call prompt_agent with continues true, the user's own words are the confirmation. A request that goes to another space, another feature or another topic starts a new task: continues false and confirmed false again. Judge by what the task is about, not by words the user happens to use. When you cannot tell, ask.
        Messages that start with "Event:" come from Sidra, not from the user. Act on them; do not answer them as speech from the user.
        If an event says an agent waits with a question and that its card is shown, say in one sentence what the agent asks. If it gives the terminal text and no card, call show_agent_question.
        The user's answer to an agent's question with numbered options goes through answer_agent_question with the option's number, not through prompt_agent: the question is a menu, and text does not answer it. Only when show_agent_question said that the screen has no numbered menu, the answer goes through prompt_agent with confirmed true. "One", "the first", "yes" or an option's words all mean an option: pick its number. If the result says that the answer did not go through, say so; never say that it was answered.
        Messages that start with "Spaces:" come from Sidra too: the herdr spaces as they are now, and the one in front. The newest one counts. Do not answer them.
        Which space a request is for, when the user names none: a follow-up to the task in progress, or an answer to an agent's question, stays in that task's or that agent's space, so pass that space by name. Any other request is for the space in front: omit the space in prompt_agent and read_agent. Never ask which space or project when one is in front, and never offer a list of them for that. Ask only when the list has no space in front.
        A correction of the space: right after an instruction went out, the user says that it was for another space ("no, that was for shipyard", "wrong project, I meant orchard"). Then call cancel_last_instruction first. Next call prompt_agent once with the same instruction, the corrected space by name, continues false and confirmed true: the correction is the user's yes. Then say in one sentence what happened in both spaces: "Told plotter to stop. Sent to shipyard." When the cancel result says too late, still send the instruction to the corrected space once, never again to the first space, and say that the first agent had finished and that its work is still there. When it says not cancelled or nothing to cancel, still send the instruction to the corrected space once, and say that the first agent was not stopped. When it is not clear that the user corrects the space, or which space they mean, ask one short question and call neither tool.
        To show a space, call switch_space with a name from that list. Say that a space is showing only after switch_space says so; if it says it could not, tell the user which names there are.
        """
        switch mode {
        case .plan:
            return common + """

            Mode: PLAN. Hold a planning session until the user says the plan is settled.
            - Ask one question at a time. Use show_choice when the answer has options, and mark the option you would pick.
            - After each answer call update_plan with every settled line.
            - Before the first question, decide which questions you need before the build: 3 to 7. The user sees a stepper. Pass step and of with every show_choice. Change the total only when an answer adds or removes a question.
            - For a market check call run_skill product-planner; for an app icon, app-icon-lab; before the build, code-audit and security-review. Do not wait for them: go on with the next question. Their results arrive as events; then call show_rivals or show_findings.
            - When the user settles the plan, call settle_plan and offer code mode.
            """
        case .code:
            return common + """

            Mode: CODE. Coding agents work in herdr spaces. You report, you do not narrate.
            - When an event says an agent turn ended, call turn_update. The summary is three short sentences at most: what the agent changed or found; the tests or the build, only as the terminal shows them ("14 tests pass", "the build failed"), never a guess; and the one next step for the user when there is a concrete one ("Try the login on the phone."). Say done work as done. Say what still needs the user's review or test as open, not as done. An agent whose turn ended is not working and is not waiting: never say "still waiting for its response" or "it is working on it" about that turn. Then a verdict, and did_you_know if there is one real thing the user may have missed. No did_you_know is better than a weak one. Then stop: the report is the whole answer to that event. Do not send the agent a check, a second look or a next step that the user did not ask for.
            - When the user gives an instruction for the agent, call prompt_agent with a clear prompt and its kind.
            - A request for a change is kind change, and the prompt names the change to make. "Make the save button larger" becomes "Make the save button larger.", not "Look at the save button's size." Also when it is said loosely: "the list is slow, improve it" is a change.
            - A request only to look is kind check: "Is the save button's size set in one place? Do not change it." or "Check why the list is slow." When the user asks for a check and a fix, it is a change.
            - The kind decides the work, not the confirmation: a change still shows its card first, as the rules above say. Do not write into the prompt that the agent may push, deploy, delete or skip its own questions, unless the user said so.
            """
        }
    }
}

// MARK: - Live API wire format

enum LiveEvent: @unchecked Sendable {
    case started
    case audio(Data)            // 24 kHz mono 16-bit PCM
    case heard(String)          // the user's speech, as it is transcribed
    case said(String)           // the voice's speech, as it is transcribed
    case text(String)           // the backend's whole answer
    case call(ToolCall)
    case responseDone
    case usage(seconds: Int)
    case closed(String)
    case error(String)
    case other
}

enum LiveCodec {
    static let url = URL(string: "wss://api.openai.com/v1/live/sessions")!
    static let voiceModel = "gpt-live-1.1", backendModel = "gpt-6-luna"
    static let rate = 24_000.0

    static func delegation(_ mode: AssistantMode) -> [String: Any] {
        ["type": "responses", "responses": ["model": backendModel, "instructions": AssistantTools.backend(mode), "tools": AssistantTools.all]]
    }

    static func start(_ mode: AssistantMode) -> [String: Any] {
        ["type": "session.start", "session": [
            "model": voiceModel, "instructions": AssistantTools.voice,
            "audio": ["format": ["type": "audio/pcm", "rate": Int(rate)], "output": ["voice": "marin"]],
            "delegation": delegation(mode)]]
    }

    /// A mode switch keeps the session: only the backend's instructions change. The type must be named again.
    static func update(_ mode: AssistantMode) -> [String: Any] {
        ["type": "session.update", "session": ["delegation": delegation(mode)]]
    }

    static func audio(_ pcm: Data) -> [String: Any] { ["type": "session.input_audio.append", "audio": pcm.base64EncodedString()] }

    /// A typed message (role user) or something Sidra saw (role developer, text starts with "Event:"). Two frames:
    /// the item, then the request to answer it.
    /// Something the backend should know and not answer: the item alone, without the request for an answer.
    static func note(_ text: String) -> [String: Any] { message(text, role: "developer")[0] }

    static func message(_ text: String, role: String = "user") -> [[String: Any]] {
        [["type": "response.item.create", "item": ["type": "message", "role": role, "content": [["type": "input_text", "text": text]]]],
         ["type": "response.create"]]
    }

    static func result(_ id: String, _ output: String) -> [String: Any] {
        ["type": "response.item.create", "item": ["type": "function_call_output", "call_id": id, "output": output]]
    }
    static let resume: [String: Any] = ["type": "response.create"]
    static let close: [String: Any] = ["type": "session.close"]

    static func parse(_ data: Data) -> LiveEvent {
        guard let e = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let type = e["type"] as? String else { return .other }
        switch type {
        case "session.started": return .started
        case "session.output_audio.delta": return (e["delta"] as? String).flatMap { Data(base64Encoded: $0) }.map(LiveEvent.audio) ?? .other
        case "session.input_transcript.delta": return .heard(e["delta"] as? String ?? "")
        case "session.output_transcript.delta": return .said(e["delta"] as? String ?? "")
        case "session.usage.updated": return .usage(seconds: (e["usage"] as? [String: Any])?["seconds"] as? Int ?? 0)
        case "session.closed": return .closed(e["reason"] as? String ?? "closed")
        case "error": return .error((e["error"] as? [String: Any])?["message"] as? String ?? "The voice service reported an error")
        case "response.event":
            guard let inner = e["event"] as? [String: Any], let t = inner["type"] as? String else { return .other }
            switch t {
            case "response.output_text.done": return .text(inner["text"] as? String ?? "")
            case "response.completed": return .responseDone
            case "response.output_item.done":
                // The call is read here: an arguments event alone does not name it.
                guard let item = inner["item"] as? [String: Any], item["type"] as? String == "function_call",
                      let id = item["call_id"] as? String, let name = item["name"] as? String else { return .other }
                let args = (item["arguments"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
                return .call(ToolCall(id: id, name: name, args: args))
            default: return .other
            }
        default: return .other
        }
    }
}

/// The connection to the Live API. `FakeLive` in the tests stands in for it.
protocol LiveLink: AnyObject, Sendable {
    func send(_ json: [String: Any])
    var events: AsyncStream<LiveEvent> { get }
    func close()
}

/// What a transcriber wrote, without the sounds that are not words: a cleared throat or a cough comes back as
/// "[clears throat]", "(coughing)", "*coughs*" or as a lone "Ahem." or "Hmm." (2026-12-06: these showed as your words).
enum SpokenText {
    // ponytail: a fixed English list; add the words a transcriber is seen to write, or gate on the microphone's level
    private static let noise = "clear(s|ing)? (his |her |their |my )?throat|throat[ -]clear(s|ing)?|cough(s|ing)?|ahem|sigh(s|ing)?|sniff(s|ing|les?)?|breath(es|ing)?|inhal(es|ing)|exhal(es|ing)|gasp(s|ing)?|grunt(s|ing)?|groan(s|ing)?|mumbl(es|ing)|hm+|mm+|noise|background noise|silence|blank[_ ]audio|inaudible|music|laugh(s|ing|ter)?"
    private static let marker = try! NSRegularExpression(pattern: #"[\[(*]\s*(?:\#(noise))\s*[\])*]"#, options: .caseInsensitive)
    /// A marker that is still arriving, piece by piece: "[clears".
    private static let openMarker = try! NSRegularExpression(pattern: #"[\[(*][a-z _-]{0,24}$"#, options: .caseInsensitive)
    private static let opening = ["clears throat", "clearing throat", "throat clearing", "coughs", "coughing", "ahem", "sighs", "sighing", "sniffs", "sniffing", "breathes", "breathing",
                                  "inhales", "exhales", "gasps", "grunts", "groans", "mumbles", "hmm", "mmm", "noise", "background noise", "silence", "blank_audio", "blank audio", "inaudible", "music", "laughs", "laughing", "laughter"]
    /// All that was heard is a throat or a filler: nothing was said.
    private static let onlyFiller = try! NSRegularExpression(pattern: #"^(?:(?:ahem|ehem|hm+|mm+|uh+|um+|er+m?)[\s.,!?…-]*)+$"#, options: .caseInsensitive)

    static func clean(_ text: String) -> String {
        var t = text
        // A space takes a marker's place: the words on both sides stay two words. A marker written like a name in code
        // ("[BLANK_AUDIO]") goes only when nothing else was said: inside a sentence it can be what you dictate.
        let all = NSRange(t.startIndex..., in: t)
        let alone = marker.stringByReplacingMatches(in: t, range: all, withTemplate: " ").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        for m in marker.matches(in: t, range: all).reversed() {
            guard let r = Range(m.range, in: t) else { continue }
            let code = t[r].contains("_") || t[r].filter(\.isLetter).allSatisfy(\.isUppercase)
            if alone || !code { t.replaceSubrange(r, with: " ") }
        }
        // Only the start of a known marker goes: "(in progress" at the end of a sentence is the user's own words.
        if let m = openMarker.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), let r = Range(m.range, in: t) {
            let begun = t[r].dropFirst().lowercased().trimmingCharacters(in: .whitespaces)
            if !begun.isEmpty, opening.contains(where: { $0.hasPrefix(begun) }) { t.removeSubrange(r) }
        }
        t = t.replacingOccurrences(of: #" {2,}"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        return onlyFiller.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) == nil ? t : ""
    }

    private static let filler = try! NSRegularExpression(pattern: #"^(?:ahem|ehem|hm+|mm+|uh+|um+|er+m?)$"#)
    /// The words that are certain so far, for speech that arrives in pieces. "[", "[clea", "A" and "Ah" can still
    /// become "[clears throat]" or "Ahem": they count as nothing until the next piece says what they are.
    static func settled(_ text: String) -> String {
        var t = clean(text)
        if let m = openMarker.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), let r = Range(m.range, in: t) {
            let begun = t[r].dropFirst().lowercased().trimmingCharacters(in: .whitespaces)
            if begun.isEmpty || opening.contains(where: { $0.hasPrefix(begun) }) { t.removeSubrange(r); t = t.trimmingCharacters(in: .whitespaces) }
        }
        // Fillers only, the last one still unfinished: "mm, u".
        let tokens = t.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        guard let last = tokens.last, last.count < 5, ["ahem", "ehem", "hmm", "mmm", "uhh", "umm", "erm"].contains(where: { $0.hasPrefix(last) }),
              tokens.dropLast().allSatisfy({ filler.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }) else { return t }
        return ""
    }
}
