import Foundation
import XCTest
@testable import JarvisCore

final class LiveSpeechLoopTests: XCTestCase {

    // MARK: - Scheduling

    func testLaunchRequiresTwoWordsAndChangedInput() {
        var p = LiveSpeechPlanner()
        XCTAssertEqual(p.launchDecision(now: 0, transcript: "click", inFlight: 0, executorBusy: false, ownerStillStreaming: false, ended: false, blocked: false), .idle)
        XCTAssertEqual(p.launchDecision(now: 0, transcript: "click that", inFlight: 0, executorBusy: false, ownerStillStreaming: false, ended: false, blocked: false), .launchNow)
        _ = p.recordLaunch(now: 0, transcript: "click that")
        // Same words (punctuation/case only) -> nothing new to send.
        XCTAssertEqual(p.launchDecision(now: 1, transcript: "Click that.", inFlight: 0, executorBusy: false, ownerStillStreaming: false, ended: false, blocked: false), .idle)
    }

    func testTickSpacingIsAtLeast250ms() {
        var p = LiveSpeechPlanner()
        _ = p.recordLaunch(now: 10.0, transcript: "click the")
        let d = p.launchDecision(now: 10.1, transcript: "click the button", inFlight: 1, executorBusy: false, ownerStillStreaming: false, ended: false, blocked: false)
        guard case .wait(let secs) = d else { return XCTFail("expected wait, got \(d)") }
        XCTAssertEqual(secs, 0.15, accuracy: 0.0001)
        XCTAssertEqual(p.launchDecision(now: 10.26, transcript: "click the button", inFlight: 1, executorBusy: false, ownerStillStreaming: false, ended: false, blocked: false), .launchNow)
    }

    func testEndpointStopsLoopingAndBusyExecutorWaits() {
        var p = LiveSpeechPlanner()
        _ = p.recordLaunch(now: 0, transcript: "open the")
        XCTAssertEqual(p.launchDecision(now: 5, transcript: "open the settings", inFlight: 0, executorBusy: false, ownerStillStreaming: false, ended: true, blocked: false), .idle)
        XCTAssertEqual(p.launchDecision(now: 5, transcript: "open the settings", inFlight: 0, executorBusy: false, ownerStillStreaming: false, ended: false, blocked: true), .idle)
        XCTAssertEqual(p.launchDecision(now: 5, transcript: "open the settings", inFlight: 0, executorBusy: true, ownerStillStreaming: false, ended: false, blocked: false), .idle)
        XCTAssertEqual(p.launchDecision(now: 5, transcript: "open the settings", inFlight: LiveSpeechPlanner.maxInFlightTicks, executorBusy: false, ownerStillStreaming: false, ended: false, blocked: false), .idle)
    }

    func testLedgerChangeTriggersReplanOnceOwnerFinishedStreaming() {
        var p = LiveSpeechPlanner()
        let t0 = p.recordLaunch(now: 0, transcript: "open youtube and")
        XCTAssertEqual(p.accept(tick: t0), .accepted(previousOwner: nil))
        // Owner still streaming its next step: don't spend a request on "ledger moved" alone.
        XCTAssertEqual(p.launchDecision(now: 1, transcript: "open youtube and", inFlight: 1, executorBusy: false, ownerStillStreaming: true, ended: false, blocked: false), .idle)
        // Owner done, action ran, user still mid-thought: re-plan from the new screen.
        XCTAssertEqual(p.launchDecision(now: 1, transcript: "open youtube and", inFlight: 0, executorBusy: false, ownerStillStreaming: false, ended: false, blocked: false), .launchNow)
    }

    // MARK: - "Click A. No, wait, click B"

    func testClickAThenCorrectionClicksBAfterA() {
        var p = LiveSpeechPlanner()
        // Request 0 heard only "click A"; request 1 (already in flight) heard the correction too.
        let t0 = p.recordLaunch(now: 0.00, transcript: "click A")
        let t1 = p.recordLaunch(now: 0.30, transcript: "click A no wait click B")
        // Request 0 streams "click A" first -> runs.
        XCTAssertEqual(p.accept(tick: t0), .accepted(previousOwner: nil))
        // Request 1 didn't know A ran -> its "click B" is stale and dropped (no double/conflicting clicks).
        XCTAssertEqual(p.accept(tick: t1), .stale)
        // Request 2 launches after A ran, sees "already done: click A" -> its "click B" runs next.
        let t2 = p.recordLaunch(now: 0.60, transcript: "click A no wait click B")
        XCTAssertEqual(p.baseLedgerCount(of: t2), 1)
        XCTAssertEqual(p.accept(tick: t2), .accepted(previousOwner: t0))
        XCTAssertEqual(p.acceptedCount, 2)
    }

    func testOwnerKeepsStreamingMultiStepAndStaleRequestsDrop() {
        var p = LiveSpeechPlanner()
        let t0 = p.recordLaunch(now: 0, transcript: "open youtube and search")
        let t1 = p.recordLaunch(now: 0.3, transcript: "open youtube and search cats")
        XCTAssertEqual(p.accept(tick: t0), .accepted(previousOwner: nil))
        XCTAssertEqual(p.accept(tick: t0), .accepted(previousOwner: nil)) // same request, its 2nd step
        XCTAssertEqual(p.accept(tick: t1), .stale)
        XCTAssertEqual(p.accept(tick: 99), .stale) // unknown tick
    }

    // MARK: - Mid-sentence safety

    func testOnlyNonDestructiveOpsRunWhileTalking() {
        XCTAssertTrue(LiveSpeechPlanner.isLiveSafe(ActionStep(op: "click", x: 10, y: 20)))
        XCTAssertTrue(LiveSpeechPlanner.isLiveSafe(ActionStep(op: "open_url", url: "https://youtube.com")))
        XCTAssertTrue(LiveSpeechPlanner.isLiveSafe(ActionStep(op: "key", key: "Escape")))
        XCTAssertTrue(LiveSpeechPlanner.isLiveSafe(ActionStep(op: "hotkey", keys: ["Command", "T"])))
        XCTAssertFalse(LiveSpeechPlanner.isLiveSafe(ActionStep(op: "key", key: "return")))
        XCTAssertFalse(LiveSpeechPlanner.isLiveSafe(ActionStep(op: "hotkey", keys: ["cmd", "q"])))
        XCTAssertFalse(LiveSpeechPlanner.isLiveSafe(ActionStep(op: "hotkey", keys: ["cmd", "w"])))
        XCTAssertFalse(LiveSpeechPlanner.isLiveSafe(ActionStep(op: "type_text", text: "hello")))
        XCTAssertFalse(LiveSpeechPlanner.isLiveSafe(ActionStep(op: "shell")))
        XCTAssertEqual(LiveSpeechPlanner.canonicalHotkey(["shift", "cmd", "]"]), "cmd+shift+]")
    }

    func testLiveHeaderListsAlreadyDoneActions() {
        let done = LiveSpeechPlanner.describe(ActionStep(op: "click", x: 100.4, y: 200.6, label: "A"), result: "click: clicked A")
        XCTAssertTrue(done.contains("\"A\""))
        XCTAssertTrue(done.contains("(100,201)"))
        let header = LiveSpeechPlanner.liveTurnHeader(executed: [done], fromOpenSession: true)
        XCTAssertTrue(header.contains("STILL TALKING"))
        XCTAssertTrue(header.contains("1. click"))
        XCTAssertTrue(header.contains("ignore: true"))
        XCTAssertNil(LiveSpeechPlanner.handoffNote(executed: []))
        XCTAssertNotNil(LiveSpeechPlanner.handoffNote(executed: [done]))
    }

    // MARK: - Addressed gate in the streaming scanner

    func testGatedScannerHoldsActionsUntilIgnoreFalse() {
        var scanner = StreamingActionScanner(requireAddressedGate: true)
        XCTAssertTrue(scanner.feed("{\"actions\":[{\"op\":\"click\",\"x\":1,\"y\":2}").isEmpty)
        XCTAssertEqual(scanner.heldStepCount, 1)
        let released = scanner.feed("],\"ignore\": false,\"done\":true}")
        XCTAssertEqual(released.map(\.op), ["click"])
        XCTAssertEqual(scanner.ignoreFlag, false)
    }

    func testGatedScannerStreamsImmediatelyWhenIgnoreComesFirst() {
        var scanner = StreamingActionScanner(requireAddressedGate: true)
        XCTAssertTrue(scanner.feed("{\"ignore\":false,\"sleep_listening\":false,\"actions\":[").isEmpty)
        XCTAssertEqual(scanner.feed("{\"op\":\"click\",\"x\":1,\"y\":2},").map(\.op), ["click"])
        XCTAssertEqual(scanner.feed("{\"op\":\"scroll\",\"dy\":-3}]}").map(\.op), ["scroll"])
    }

    func testScannerDropsActionsOnSideChatter() {
        var gated = StreamingActionScanner(requireAddressedGate: true)
        XCTAssertTrue(gated.feed("{\"actions\":[{\"op\":\"click\",\"x\":1,\"y\":2}],\"ignore\":true}").isEmpty)
        XCTAssertEqual(gated.heldStepCount, 0)
        var ungated = StreamingActionScanner()
        XCTAssertTrue(ungated.feed("{\"ignore\":true,\"actions\":[{\"op\":\"click\",\"x\":1,\"y\":2}]}").isEmpty)
    }

    func testUngatedScannerKeepsLegacyBehavior() {
        var scanner = StreamingActionScanner()
        XCTAssertEqual(scanner.feed("{\"actions\":[{\"op\":\"hover\",\"x\":3,\"y\":4}],\"say\":\"ignore\",\"done\":true}").map(\.op), ["hover"])
        XCTAssertNil(scanner.ignoreFlag)
    }

    // MARK: - Schema order on the wire

    func testRequestBodyPutsIgnoreBeforeActions() throws {
        let body = AnthropicClient.shared.buildRequestBody(LLMRequestPayload(
            systemPrompt: "sys",
            messages: [ConversationMessage(role: .user, text: "click A")],
            tier: .fast,
            modelID: "claude-haiku-5-5",
            apiKey: "k"
        ))
        let data = try JarvisPrompts.encodeRequestBody(body)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        let ignoreRange = try XCTUnwrap(json.range(of: "\"ignore\":{"))
        let actionsRange = try XCTUnwrap(json.range(of: "\"actions\":{"))
        XCTAssertLessThan(ignoreRange.lowerBound, actionsRange.lowerBound)
        XCTAssertFalse(json.contains("__benson_ordered_execute_batch_schema"))

        // Still valid JSON with the full schema intact.
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let tools = try XCTUnwrap(parsed["tools"] as? [[String: Any]])
        let schema = try XCTUnwrap(tools.first?["input_schema"] as? [String: Any])
        let props = try XCTUnwrap(schema["properties"] as? [String: Any])
        XCTAssertEqual(Set(props.keys), Set(JarvisPrompts.executeBatchPropertyOrder))
        XCTAssertEqual((schema["required"] as? [String])?.first, "ignore")
    }

    func testOrderedEncodingIsDeterministic() throws {
        let body = AnthropicClient.shared.buildRequestBody(LLMRequestPayload(
            systemPrompt: "sys",
            messages: [ConversationMessage(role: .user, text: "hi")],
            tier: .fast,
            modelID: "claude-haiku-5-5",
            apiKey: "k"
        ))
        XCTAssertEqual(try JarvisPrompts.encodeRequestBody(body), try JarvisPrompts.encodeRequestBody(body))
    }
}
