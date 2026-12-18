import XCTest
@testable import JarvisCore

/// Pure-logic Always Listening gates (no audio, CoreML, or network calls).
final class AlwaysListeningTests: XCTestCase {

    func testStrictSpeakerCheckAppliesOnlyToAlwaysOnOpenMic() {
        XCTAssertTrue(WakeAndSTTManager.requiresStrictSpeakerCheck(alwaysListening: true, fromOpenSession: true, isStopOrScroll: false))
        // Wake word / PTT / manual captures are not open-session and stay lenient (lets the wake word resume after sleep)
        XCTAssertFalse(WakeAndSTTManager.requiresStrictSpeakerCheck(alwaysListening: true, fromOpenSession: false, isStopOrScroll: false))
        // Stop / scroll must always get through
        XCTAssertFalse(WakeAndSTTManager.requiresStrictSpeakerCheck(alwaysListening: true, fromOpenSession: true, isStopOrScroll: true))
        // Mode off: unchanged behavior
        XCTAssertFalse(WakeAndSTTManager.requiresStrictSpeakerCheck(alwaysListening: false, fromOpenSession: true, isStopOrScroll: false))
    }

    func testStrictSpeakerVerdictNeverFailsOpen() {
        // Fail-open results (no score: model missing / not enrolled for this mic) are rejected
        XCTAssertFalse(WakeAndSTTManager.strictSpeakerVerdict((true, nil)).accepted)
        XCTAssertFalse(WakeAndSTTManager.strictSpeakerVerdict((false, 0.31)).accepted)
        let match = WakeAndSTTManager.strictSpeakerVerdict((true, 0.74))
        XCTAssertTrue(match.accepted)
        XCTAssertEqual(match.score, 0.74)
    }

    func testAlwaysOnIndicatorShowsOnlyWhileAlwaysOnMicIsOpen() {
        // On and listening: the orb stays pinned at the top of the screen
        XCTAssertTrue(StatusPillController.shouldShowAlwaysOnIndicator(alwaysListening: true, isSessionAwake: true, isWakeListeningEnabled: true))
        // "Go to sleep" pauses always-on until the wake word, so the reminder goes away
        XCTAssertFalse(StatusPillController.shouldShowAlwaysOnIndicator(alwaysListening: true, isSessionAwake: false, isWakeListeningEnabled: true))
        // Mic switched off: nothing is listening
        XCTAssertFalse(StatusPillController.shouldShowAlwaysOnIndicator(alwaysListening: true, isSessionAwake: true, isWakeListeningEnabled: false))
        // Mode off: an ordinary open session keeps the old show-only-while-busy behavior
        XCTAssertFalse(StatusPillController.shouldShowAlwaysOnIndicator(alwaysListening: false, isSessionAwake: true, isWakeListeningEnabled: true))
    }

    func testTurningOffSleepsNowOnlyWhenIdle() {
        // Idle (including a stale error): toggling Always Listening off goes dormant immediately
        XCTAssertTrue(WakeAndSTTManager.isIdleForSessionSleep(phase: .sleeping, isCommandActive: false, hasRunningTask: false))
        XCTAssertTrue(WakeAndSTTManager.isIdleForSessionSleep(phase: .error, isCommandActive: false, hasRunningTask: false))
        // Busy: never cut off work in progress; the session closes when it ends
        XCTAssertFalse(WakeAndSTTManager.isIdleForSessionSleep(phase: .acting, isCommandActive: false, hasRunningTask: false))
        XCTAssertFalse(WakeAndSTTManager.isIdleForSessionSleep(phase: .listening, isCommandActive: false, hasRunningTask: false))
        XCTAssertFalse(WakeAndSTTManager.isIdleForSessionSleep(phase: .sleeping, isCommandActive: true, hasRunningTask: false))
        XCTAssertFalse(WakeAndSTTManager.isIdleForSessionSleep(phase: .sleeping, isCommandActive: false, hasRunningTask: true))
    }

    func testOpenMicStillCapturesAfterAPIError() {
        XCTAssertTrue(WakeAndSTTManager.canStartOpenMicCapture(phase: .sleeping, hasRunningTask: false))
        // A failed request leaves the phase at .error; the open mic must not go deaf
        XCTAssertTrue(WakeAndSTTManager.canStartOpenMicCapture(phase: .error, hasRunningTask: false))
        XCTAssertFalse(WakeAndSTTManager.canStartOpenMicCapture(phase: .sleeping, hasRunningTask: true))
        XCTAssertFalse(WakeAndSTTManager.canStartOpenMicCapture(phase: .confirming, hasRunningTask: false))
    }

    func testUnverifiedOpenMicPartialsNeverAct() {
        XCTAssertTrue(WakeAndSTTManager.mustVerifyBeforeActing(alwaysListening: true, viaWakeWord: false, viaManualTrigger: false))
        // Wake word / manual / PTT captures keep the live fast paths
        XCTAssertFalse(WakeAndSTTManager.mustVerifyBeforeActing(alwaysListening: true, viaWakeWord: true, viaManualTrigger: false))
        XCTAssertFalse(WakeAndSTTManager.mustVerifyBeforeActing(alwaysListening: true, viaWakeWord: false, viaManualTrigger: true))
        // Mode off: unchanged behavior
        XCTAssertFalse(WakeAndSTTManager.mustVerifyBeforeActing(alwaysListening: false, viaWakeWord: false, viaManualTrigger: false))
    }

    /// Losing any requirement pauses the mode and closes the open mic, but keeps the saved preference.
    @MainActor
    func testModePausesWhenARequirementIsMissing() throws {
        try XCTSkipUnless(SpeakerVerifierController.isSupportedOnThisOS)
        let state = AppState.shared
        let saved = (state.alwaysListeningEnabled, state.useSpeakerVerification, state.isSpeakerEnrolledForCurrentMic,
                     state.hasJevKey, state.hasGeminiDecisionKey, state.isSessionAwake, state.enableChimes)
        let defaults = UserDefaults.standard
        let keys = ["jarvis.alwaysListening", "jarvis.useSpeakerVerification", "jarvis.enableChimes"]
        let savedDefaults = keys.map { defaults.object(forKey: $0) }
        defer {
            state.alwaysListeningEnabled = saved.0
            state.useSpeakerVerification = saved.1
            state.isSpeakerEnrolledForCurrentMic = saved.2
            state.hasJevKey = saved.3
            state.hasGeminiDecisionKey = saved.4
            state.isSessionAwake = saved.5
            state.enableChimes = saved.6
            for (key, value) in zip(keys, savedDefaults) { defaults.set(value, forKey: key) }
        }

        state.enableChimes = false
        state.hasGeminiDecisionKey = false
        let requirements: [(name: String, set: (Bool) -> Void)] = [
            ("decision key", { state.hasJevKey = $0 }),
            ("Voice ID", { state.useSpeakerVerification = $0 }),
            ("profile for this mic", { state.isSpeakerEnrolledForCurrentMic = $0 })
        ]
        requirements.forEach { $0.set(true) }
        for requirement in requirements {
            state.alwaysListeningEnabled = true
            XCTAssertTrue(state.alwaysListeningActive, requirement.name)
            XCTAssertTrue(state.isSessionAwake, requirement.name)

            requirement.set(false)
            XCTAssertFalse(state.alwaysListeningActive, requirement.name)
            XCTAssertFalse(state.isSessionAwake, requirement.name)
            XCTAssertTrue(state.alwaysListeningEnabled, requirement.name)

            // Back again: in effect, but stays dormant until the wake word
            requirement.set(true)
            XCTAssertTrue(state.alwaysListeningActive, requirement.name)
            XCTAssertFalse(state.isSessionAwake, requirement.name)
        }
    }

    func testOnlyUnpromptedOpenMicSpeechIsPassive() {
        XCTAssertTrue(WakeAndSTTManager.isPassiveOpenMicCapture(isCommandActive: true, viaWakeWord: false, viaManualTrigger: false))
        XCTAssertFalse(WakeAndSTTManager.isPassiveOpenMicCapture(isCommandActive: true, viaWakeWord: true, viaManualTrigger: false))
        XCTAssertFalse(WakeAndSTTManager.isPassiveOpenMicCapture(isCommandActive: true, viaWakeWord: false, viaManualTrigger: true))
        XCTAssertFalse(WakeAndSTTManager.isPassiveOpenMicCapture(isCommandActive: false, viaWakeWord: false, viaManualTrigger: false))
    }

    /// Turns the mode on with every requirement met, runs `body`, then restores the shared state.
    @MainActor
    private func withAlwaysListeningOn(_ body: (AppState, WakeAndSTTManager) async throws -> Void) async throws {
        try XCTSkipUnless(SpeakerVerifierController.isSupportedOnThisOS)
        let state = AppState.shared
        let manager = WakeAndSTTManager.shared
        let saved = (state.alwaysListeningEnabled, state.useSpeakerVerification, state.isSpeakerEnrolledForCurrentMic,
                     state.hasJevKey, state.isSessionAwake, state.enableChimes, state.phase)
        let defaults = UserDefaults.standard
        let keys = ["jarvis.alwaysListening", "jarvis.useSpeakerVerification", "jarvis.enableChimes"]
        let savedDefaults = keys.map { defaults.object(forKey: $0) }
        let savedHandler = manager.onCommandReady
        defer {
            manager.cancelPendingCaptureForExternalCommand()
            manager.onCommandReady = savedHandler
            state.phase = saved.6
            state.alwaysListeningEnabled = saved.0
            state.useSpeakerVerification = saved.1
            state.isSpeakerEnrolledForCurrentMic = saved.2
            state.hasJevKey = saved.3
            state.isSessionAwake = saved.4
            state.enableChimes = saved.5
            for (key, value) in zip(keys, savedDefaults) { defaults.set(value, forKey: key) }
        }
        state.enableChimes = false
        state.phase = .sleeping
        state.hasJevKey = true
        state.isSpeakerEnrolledForCurrentMic = true
        state.alwaysListeningEnabled = true
        XCTAssertTrue(state.alwaysListeningActive)
        XCTAssertTrue(state.isSessionAwake)
        try await body(state, manager)
    }

    /// Waits for `condition`, giving up after a few seconds.
    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
    }

    /// Chatter being captured when the mode goes off is dropped and the mic closes right away.
    @MainActor
    func testTurningOffDuringRoomSpeechClosesTheOpenMic() async throws {
        let turnOffs: [(name: String, run: (AppState) -> Void)] = [
            ("toggle", { $0.alwaysListeningEnabled = false }),
            ("Voice ID off", { $0.useSpeakerVerification = false }),
            ("mic without a profile", { $0.isSpeakerEnrolledForCurrentMic = false })
        ]
        for turnOff in turnOffs {
            try await withAlwaysListeningOn { state, manager in
                var commands: [String] = []
                manager.onCommandReady = { text, _ in commands.append(text) }
                manager.handleTranscript("my brother said he would bring the boat", isFinal: false)
                XCTAssertTrue(manager.isCommandActive, turnOff.name)

                turnOff.run(state)
                XCTAssertFalse(state.isSessionAwake, turnOff.name)
                XCTAssertFalse(manager.isCommandActive, turnOff.name)

                manager.handleTranscript("and then we drove out to the lake", isFinal: true)
                XCTAssertFalse(manager.isCommandActive, turnOff.name)
                XCTAssertEqual(commands, [], turnOff.name)
            }
        }
    }

    /// Work in progress is left to finish, but room speech can't start anything or postpone closing the mic.
    @MainActor
    func testTurningOffWhileWorkingClosesWhenTheTaskEnds() async throws {
        try await withAlwaysListeningOn { state, manager in
            state.phase = .acting
            state.alwaysListeningEnabled = false
            XCTAssertTrue(state.isSessionAwake)
            XCTAssertEqual(state.phase, .acting)

            state.phase = .sleeping
            manager.handleTranscript("casual conversation about dinner", isFinal: false)
            XCTAssertFalse(manager.isCommandActive)
            try await self.waitUntil { !state.isSessionAwake }
            XCTAssertFalse(state.isSessionAwake)
        }
    }

    /// Saying the wake word after switching off starts an ordinary session that the pending close must not end.
    @MainActor
    func testWakeWordCancelsThePendingClose() async throws {
        try await withAlwaysListeningOn { state, manager in
            state.phase = .acting
            state.alwaysListeningEnabled = false
            manager.handleTranscript("\(state.wakeWord) open my calendar", isFinal: false)
            XCTAssertTrue(manager.isCommandActive)

            manager.cancelPendingCaptureForExternalCommand()
            state.phase = .sleeping
            // Longer than the pending-close check interval
            try await Task.sleep(nanoseconds: 600_000_000)
            XCTAssertTrue(state.isSessionAwake)
        }
    }

    func testCanEnableRequiresDecisionKeyAndEnrolledVoice() {
        XCTAssertFalse(AppState.canEnableAlwaysListening(hasDecisionKey: false, isSpeakerEnrolled: true))
        XCTAssertFalse(AppState.canEnableAlwaysListening(hasDecisionKey: true, isSpeakerEnrolled: false))
        XCTAssertEqual(
            AppState.canEnableAlwaysListening(hasDecisionKey: true, isSpeakerEnrolled: true),
            SpeakerVerifierController.isSupportedOnThisOS
        )
    }
}
