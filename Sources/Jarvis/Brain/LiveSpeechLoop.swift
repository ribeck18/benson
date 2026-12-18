import Foundation

/// Pure rules for the live-speech action loop (no I/O, unit-tested).
///
/// While the user is still talking, the orchestrator sends a short request every ~250–300 ms with the newest
/// transcript and the newest screen frame. Each request may stream actions; each action runs the moment it streams.
/// Several requests can be in flight at once, so this planner decides:
/// - when the next request may launch (`launchDecision`), and
/// - whether a streamed action is still valid (`accept`): an action is only run if its request already knew about
///   every action executed so far. That is what makes "click A. No, wait, click B" click A first (the request that
///   saw only "click A" wins), then click B (a later request that saw "A already done" plus the correction).
public struct LiveSpeechPlanner: Sendable {
    /// Minimum spacing between two live requests (the user asked for roughly every 250–300 ms).
    public static let minTickIntervalSeconds: Double = 0.25
    /// Requests allowed in flight at once (model latency is longer than the tick interval).
    public static let maxInFlightTicks = 3
    /// Hard cap per utterance so a long monologue can't run up cost.
    public static let maxTicksPerUtterance = 48
    /// Don't spend a request on a single word.
    public static let minWords = 2

    public enum LaunchDecision: Equatable, Sendable {
        case launchNow
        case wait(seconds: Double)
        case idle
    }

    public enum AcceptResult: Equatable, Sendable {
        /// Run it. `previousOwner` is the tick whose actions ran before this one (its runner must drain first).
        case accepted(previousOwner: Int?)
        /// The request did not know about an action that already ran: drop it (a newer request will cover it).
        case stale
    }

    public private(set) var ticksLaunched = 0
    public private(set) var lastLaunchAt: Double = -.infinity
    public private(set) var lastLaunchedTranscript = ""
    public private(set) var lastLaunchedLedgerCount = 0
    /// Number of live actions accepted for execution this utterance (the ledger length).
    public private(set) var acceptedCount = 0
    /// Tick whose actions are currently the ones being executed.
    public private(set) var ownerTick: Int?

    private var baseLedgerByTick: [Int: Int] = [:]
    private var acceptedByTick: [Int: Int] = [:]

    public init() {}

    public static func normalize(_ text: String) -> String {
        let scalars = text.lowercased().unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "'" ? Character(scalar) : " "
        }
        return String(scalars).split(whereSeparator: { $0 == " " }).joined(separator: " ")
    }

    public static func wordCount(_ text: String) -> Int {
        normalize(text).split(separator: " ").count
    }

    /// - Parameters:
    ///   - inFlight: live requests still streaming.
    ///   - executorBusy: a live action is still executing (wait so the next frame shows its effect).
    ///   - ownerStillStreaming: the request that owns the running actions may still stream more of them.
    ///   - ended: the user stopped talking (endpoint): stop looping.
    ///   - blocked: a live action needed confirmation or hit secure input: leave the rest to the final turn.
    public func launchDecision(
        now: Double,
        transcript: String,
        inFlight: Int,
        executorBusy: Bool,
        ownerStillStreaming: Bool,
        ended: Bool,
        blocked: Bool
    ) -> LaunchDecision {
        if ended || blocked { return .idle }
        if ticksLaunched >= Self.maxTicksPerUtterance { return .idle }
        if Self.wordCount(transcript) < Self.minWords { return .idle }

        let transcriptChanged = Self.normalize(transcript) != lastLaunchedTranscript
        let ledgerChanged = acceptedCount != lastLaunchedLedgerCount
        if !transcriptChanged && !ledgerChanged { return .idle }
        // Only the ledger moved and the owning request may still be streaming its next step: let it finish.
        if !transcriptChanged && ownerStillStreaming { return .idle }
        if executorBusy { return .idle }
        if inFlight >= Self.maxInFlightTicks { return .idle }

        let elapsed = now - lastLaunchAt
        if elapsed < Self.minTickIntervalSeconds {
            return .wait(seconds: Self.minTickIntervalSeconds - elapsed)
        }
        return .launchNow
    }

    /// Records a launched request and returns its tick index.
    public mutating func recordLaunch(now: Double, transcript: String) -> Int {
        let index = ticksLaunched
        ticksLaunched += 1
        lastLaunchAt = now
        lastLaunchedTranscript = Self.normalize(transcript)
        lastLaunchedLedgerCount = acceptedCount
        baseLedgerByTick[index] = acceptedCount
        acceptedByTick[index] = 0
        return index
    }

    /// Ledger length the given tick was launched with.
    public func baseLedgerCount(of tick: Int) -> Int {
        baseLedgerByTick[tick] ?? 0
    }

    /// Consistency rule: a tick's next action runs only if nothing ran that the tick didn't know about.
    public mutating func accept(tick: Int) -> AcceptResult {
        guard let base = baseLedgerByTick[tick] else { return .stale }
        let mine = acceptedByTick[tick] ?? 0
        guard acceptedCount == base + mine else { return .stale }
        let previous = (ownerTick != nil && ownerTick != tick) ? ownerTick : nil
        acceptedCount += 1
        acceptedByTick[tick] = mine + 1
        ownerTick = tick
        return .accepted(previousOwner: previous)
    }

    // MARK: - What may run while the user is still talking

    /// Ops that are safe to run mid-sentence. Typing text, Return, shell, scripts and anything with side effects
    /// wait for the end of the utterance (the final turn), where SafetyGate can also ask for confirmation.
    public static let liveSafeOps: Set<String> = [
        "click", "double_click", "right_click", "ax_press", "ocr_click",
        "scroll", "hover", "open_app", "open_url", "key", "hotkey"
    ]

    public static let liveSafeKeys: Set<String> = [
        "up", "down", "left", "right", "arrowup", "arrowdown", "arrowleft", "arrowright",
        "up_arrow", "down_arrow", "left_arrow", "right_arrow",
        "tab", "escape", "esc", "space", "pageup", "pagedown", "page_up", "page_down", "home", "end"
    ]

    /// Navigation-only shortcuts (new tab, address bar, find, back/forward, tab switching, zoom).
    public static let liveSafeHotkeys: Set<String> = [
        "cmd+t", "cmd+l", "cmd+f", "cmd+[", "cmd+]", "cmd+left", "cmd+right",
        "cmd+shift+[", "cmd+shift+]", "ctrl+tab", "ctrl+shift+tab",
        "cmd+1", "cmd+2", "cmd+3", "cmd+4", "cmd+5", "cmd+6", "cmd+7", "cmd+8", "cmd+9",
        "cmd+=", "cmd+plus", "cmd+-", "cmd+minus", "cmd+0"
    ]

    public static func canonicalHotkey(_ keys: [String]) -> String {
        let modifierOrder = ["cmd", "ctrl", "option", "shift"]
        var mods: [String] = []
        var rest: [String] = []
        for raw in keys {
            let k = raw.lowercased().trimmingCharacters(in: .whitespaces)
            switch k {
            case "cmd", "command", "⌘", "meta", "super": mods.append("cmd")
            case "ctrl", "control", "⌃": mods.append("ctrl")
            case "option", "opt", "alt", "⌥": mods.append("option")
            case "shift", "⇧": mods.append("shift")
            default: rest.append(k)
            }
        }
        let orderedMods = modifierOrder.filter { mods.contains($0) }
        return (orderedMods + rest).joined(separator: "+")
    }

    public static func isLiveSafe(_ step: ActionStep) -> Bool {
        guard liveSafeOps.contains(step.op) else { return false }
        switch step.op {
        case "key":
            guard let key = step.key?.lowercased().trimmingCharacters(in: .whitespaces) else { return false }
            return liveSafeKeys.contains(key)
        case "hotkey":
            guard let keys = step.keys, !keys.isEmpty else { return false }
            return liveSafeHotkeys.contains(canonicalHotkey(keys))
        default:
            return true
        }
    }

    // MARK: - Prompt text

    /// One-line description of an executed live action for the "already done" list sent to the next request.
    public static func describe(_ step: ActionStep, result: String?) -> String {
        var parts = [step.op]
        if let id = step.id { parts.append("#\(id)") }
        if let label = step.label, !label.isEmpty { parts.append("\"\(label.prefix(40))\"") }
        if let t = step.target, !t.isEmpty { parts.append(String(t.prefix(60))) }
        if let u = step.url, !u.isEmpty { parts.append(String(u.prefix(80))) }
        if let k = step.key, !k.isEmpty { parts.append(k) }
        if let keys = step.keys, !keys.isEmpty { parts.append(keys.joined(separator: "+")) }
        if let dy = step.dy { parts.append("dy=\(dy)") }
        if let x = step.x, let y = step.y, x.isFinite, y.isFinite {
            parts.append("at (\(Int(x.rounded())),\(Int(y.rounded()))) in an earlier screenshot")
        }
        var line = parts.joined(separator: " ")
        if let result, !result.isEmpty {
            line += " → \(result.prefix(120))"
        }
        return line
    }

    /// Header prepended to a live request's turn text (the system prompt stays byte-identical for caching).
    public static func liveTurnHeader(executed: [String], fromOpenSession: Bool) -> String {
        var lines: [String] = []
        lines.append("LIVE PARTIAL SPEECH: the user is STILL TALKING; the command below may be cut off mid-sentence.")
        lines.append("- Act ONLY on what is already unambiguous. If the intent or target isn't clear yet, return `actions: []`, `done: false`, empty `say`.")
        lines.append("- While they talk, ONLY these run: click, double_click, right_click, ax_press, ocr_click, scroll, hover, open_app, open_url, navigation key/hotkey. Leave typing, Return, deleting, sending and everything else for after they finish (don't emit them yet).")
        lines.append("- If they corrected themselves (\"no, wait…\"), do the corrected action next; never undo unless asked.")
        if fromOpenSession {
            lines.append("- Open mic: if this isn't addressed to you, set `ignore: true` with no actions.")
        }
        if executed.isEmpty {
            lines.append("ALREADY DONE WHILE THEY TALKED: nothing yet.")
        } else {
            lines.append("ALREADY DONE WHILE THEY TALKED (never repeat these; they ran even if the screenshot doesn't show it yet):")
            for (i, item) in executed.enumerated() {
                lines.append("\(i + 1). \(item)")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Note for the final (post-endpoint) turn so it continues instead of redoing live actions.
    public static func handoffNote(executed: [String]) -> String? {
        guard !executed.isEmpty else { return nil }
        var lines = ["ALREADY DONE LIVE WHILE THE USER WAS TALKING (do NOT repeat; continue from here, finish anything left, and correct course if the full command changed the intent):"]
        for (i, item) in executed.enumerated() {
            lines.append("\(i + 1). \(item)")
        }
        return lines.joined(separator: "\n")
    }
}
