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

    func testCanEnableRequiresDecisionKeyAndEnrolledVoice() {
        XCTAssertFalse(AppState.canEnableAlwaysListening(hasDecisionKey: false, isSpeakerEnrolled: true))
        XCTAssertFalse(AppState.canEnableAlwaysListening(hasDecisionKey: true, isSpeakerEnrolled: false))
        XCTAssertEqual(
            AppState.canEnableAlwaysListening(hasDecisionKey: true, isSpeakerEnrolled: true),
            SpeakerVerifierController.isSupportedOnThisOS
        )
    }
}
