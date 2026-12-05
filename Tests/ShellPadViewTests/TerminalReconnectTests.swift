import ShellPadCore
import XCTest
@testable import ShellPad

@MainActor
final class TerminalReconnectTests: XCTestCase {
    func testShouldAutoReconnectPolicy() {
        XCTAssertFalse(TerminalController.shouldAutoReconnect(isRemote: false, exitCode: 1))
        XCTAssertFalse(TerminalController.shouldAutoReconnect(isRemote: false, exitCode: nil))
        XCTAssertFalse(TerminalController.shouldAutoReconnect(isRemote: true, exitCode: 0))
        XCTAssertTrue(TerminalController.shouldAutoReconnect(isRemote: true, exitCode: 255))
        XCTAssertTrue(TerminalController.shouldAutoReconnect(isRemote: true, exitCode: nil))
    }

    func testReconnectDelayBackoff() {
        XCTAssertEqual(TerminalController.reconnectDelaySeconds(forAttempt: 1), 2)
        XCTAssertEqual(TerminalController.reconnectDelaySeconds(forAttempt: 2), 4)
        XCTAssertEqual(TerminalController.reconnectDelaySeconds(forAttempt: 3), 8)
        XCTAssertEqual(TerminalController.reconnectDelaySeconds(forAttempt: 4), 15)
        XCTAssertEqual(TerminalController.reconnectDelaySeconds(forAttempt: 5), 15)
    }

    func testCancelAndDismissDisconnectBannerTransitions() {
        let host = TunnelHostProfile(name: "prod", host: "10.0.0.1", username: "root")
        let controller = TerminalController(remoteHost: host)

        // 非 0 退出进入自动重连倒计时
        controller.handleProcessTerminated(exitCode: 255)
        if case .reconnecting(let attempt, let maxAttempts, _, let exitCode) = controller.remoteConnectionState {
            XCTAssertEqual(attempt, 1)
            XCTAssertEqual(maxAttempts, TerminalController.maxAutoReconnectAttempts)
            XCTAssertEqual(exitCode, 255)
        } else {
            XCTFail("期望进入 reconnecting 状态，实际为 \(controller.remoteConnectionState)")
        }

        // 取消自动重连保留手动重连态
        controller.cancelReconnect()
        XCTAssertEqual(controller.remoteConnectionState, .disconnected(exitCode: 255, autoReconnectExhausted: false))

        // 关闭提示条
        controller.dismissDisconnectBanner()
        XCTAssertEqual(controller.remoteConnectionState, .dismissed)
    }

    func testNormalExitDoesNotAutoReconnect() {
        let host = TunnelHostProfile(name: "prod", host: "10.0.0.1", username: "root")
        let controller = TerminalController(remoteHost: host)

        controller.handleProcessTerminated(exitCode: 0)
        XCTAssertEqual(controller.remoteConnectionState, .disconnected(exitCode: 0, autoReconnectExhausted: false))
    }

    func testAntiIdleSettingsDefaultsAndClamping() throws {
        let suiteName = "ShellPadTests.AntiIdle.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = ShellPadSettings(defaults: defaults)
        XCTAssertTrue(settings.sshAntiIdleEnabled)
        XCTAssertEqual(settings.sshAntiIdleIntervalSeconds, 45)

        settings.sshAntiIdleIntervalSeconds = 5
        XCTAssertEqual(settings.sshAntiIdleIntervalSeconds, ShellPadSettings.sshAntiIdleRange.lowerBound)

        settings.sshAntiIdleIntervalSeconds = 999
        XCTAssertEqual(settings.sshAntiIdleIntervalSeconds, ShellPadSettings.sshAntiIdleRange.upperBound)
    }
}
