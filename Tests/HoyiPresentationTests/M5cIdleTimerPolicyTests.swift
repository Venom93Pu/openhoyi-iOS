import Testing
@testable import HoyiPresentation

@Suite("M5c Task 1: IdleTimerPolicy with LAN Service Activity")
struct M5cIdleTimerPolicyTests {
    @Test("idleTimerStaysDisabledWhenLanServiceIsActiveAndRespectsMasterToggle")
    func idleTimerStaysDisabledWhenLanServiceIsActiveAndRespectsMasterToggle() {
        // Legacy 4-arg call stays intact and returns false when everything is idle.
        #expect(
            IdleTimerPolicy.shouldDisableIdleTimer(
                isAwake: false,
                isConnected: false,
                isBrewing: false,
                isPreheating: false
            ) == false
        )

        // isLanServiceRunning: true keeps screen awake even when BLE devices are disconnected.
        #expect(
            IdleTimerPolicy.shouldDisableIdleTimer(
                isAwake: false,
                isConnected: false,
                isBrewing: false,
                isPreheating: false,
                isLanServiceRunning: true
            ) == true
        )
        #expect(
            IdleTimerPolicy.shouldDisableIdleTimer(
                isAwake: false,
                isConnected: false,
                isBrewing: false,
                isPreheating: false,
                isLanServiceRunning: false
            ) == false
        )

        // lanServiceActive: alias overload matches identically.
        #expect(
            IdleTimerPolicy.shouldDisableIdleTimer(
                isAwake: false,
                isConnected: false,
                isBrewing: false,
                isPreheating: false,
                lanServiceActive: true
            ) == true
        )
        #expect(
            IdleTimerPolicy.shouldDisableIdleTimer(
                isAwake: false,
                isConnected: false,
                isBrewing: false,
                isPreheating: false,
                lanServiceActive: false
            ) == false
        )

        // Master keep-screen-awake switch gates LAN screen-awake coordination.
        #expect(
            IdleTimerPolicy.shouldDisableIdleTimer(
                keepScreenAwakeEnabled: true,
                isAwake: false,
                isConnected: false,
                isBrewing: false,
                isPreheating: false,
                isLanServiceRunning: true
            ) == true
        )
        #expect(
            IdleTimerPolicy.shouldDisableIdleTimer(
                keepScreenAwakeEnabled: false,
                isAwake: false,
                isConnected: false,
                isBrewing: false,
                isPreheating: false,
                isLanServiceRunning: true
            ) == false
        )
    }
}
