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
        // Busy: never cut off work in progress; the 60s idle timer closes the session afterwards
        XCTAssertFalse(WakeAndSTTManager.isIdleForSessionSleep(phase: .acting, isCommandActive: false, hasRunningTask: false))
        XCTAssertFalse(WakeAndSTTManager.isIdleForSessionSleep(phase: .listening, isCommandActive: false, hasRunningTask: false))
        XCTAssertFalse(WakeAndSTTManager.isIdleForSessionSleep(phase: .sleeping, isCommandActive: true, hasRunningTask: false))
        XCTAssertFalse(WakeAndSTTManager.isIdleForSessionSleep(phase: .sleeping, isCommandActive: false, hasRunningTask: true))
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
