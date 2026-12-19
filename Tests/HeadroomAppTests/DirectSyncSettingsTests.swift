import Foundation
import XCTest
@testable import Headroom
@testable import HeadroomCore

@MainActor
final class DirectSyncSettingsTests: XCTestCase {
    func testQRCodeGeneratorProducesCrispNonEmptyImage() {
        let pairingURL = DirectSyncPairingURL.buildPairingURL(host: "mac.tail99.ts.net", code: "ABCD-EFGH-JKLM")
        let deepLink = DirectSyncPairingURL.buildAppDeepLink(pairingURL: pairingURL)
        let image = DirectSyncQRCode.makeImage(for: deepLink, size: 196)
        XCTAssertNotNil(image)
        XCTAssertEqual(image?.size.width, 196)
        XCTAssertEqual(image?.size.height, 196)
    }

    func testCoordinatorMintsAndClearsPairingGrantAndRevokesDevices() {
        let defaults = UserDefaults.makeEphemeral()

        let prefs = Preferences(defaults: defaults)
        let lineage = CompanionLineage(defaults: defaults)
        let authStore = DirectSyncAuthStore()
        let coordinator = DirectSyncCoordinator(
            preferences: prefs,
            lineage: lineage,
            authStore: authStore,
            macAppVersion: "1.8.5 (52)",
            serverName: "Test Mac")

        XCTAssertFalse(coordinator.isEnabled)
        XCTAssertNil(coordinator.activeGrant)

        let grant = coordinator.mintPairingGrant()
        XCTAssertEqual(coordinator.activeGrant?.code, grant.code)
        XCTAssertEqual(grant.code.count, 12)

        // Exchange succeeds via authStore, then revoking clears pairedDevices
        let exchange = authStore.exchange(
            code: grant.formattedCode, peerKey: "127.0.0.1",
            deviceID: "iphone-test", deviceName: "Test iPhone", deviceModel: "iPhone")
        guard case .success = exchange else {
            XCTFail("Expected pairing exchange to succeed")
            return
        }
        coordinator.revokeDevice(deviceID: "iphone-test")
        XCTAssertTrue(coordinator.pairedDevices.isEmpty)

        coordinator.mintPairingGrant()
        XCTAssertNotNil(coordinator.activeGrant)
        coordinator.clearActiveGrant()
        XCTAssertNil(coordinator.activeGrant)
    }
}
