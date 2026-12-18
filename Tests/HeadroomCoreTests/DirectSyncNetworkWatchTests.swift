#if os(macOS)
import Foundation
import Testing
@testable import HeadroomCore

/// The coordinator re-reads the network policy when the Mac's network path changes, so a
/// Tailscale interface that comes up after launch is accepted without a settings flip.
@MainActor
@Suite("Direct Sync follows network changes")
struct DirectSyncNetworkWatchTests {

    @Test("A change while watching refreshes the policy once")
    func changeWhileRunningRefreshesOnce() async throws {
        let harness = Harness()
        harness.coordinator.startWatchingNetwork()
        #expect(harness.source.startCount == 1)

        harness.source.fire()
        try await waitUntil { harness.refreshCount == 1 }
        try await settle()
        #expect(harness.refreshCount == 1)
        await harness.coordinator.shutdown()
    }

    @Test("A burst during the debounce coalesces into one refresh")
    func burstDuringDebounceCoalesces() async throws {
        let harness = Harness(debounce: .milliseconds(100))
        harness.coordinator.startWatchingNetwork()

        for _ in 0..<5 { harness.source.fire() }
        try await waitUntil { harness.refreshCount == 1 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(harness.refreshCount == 1)
        await harness.coordinator.shutdown()
    }

    @Test("Changes during a refresh schedule exactly one more")
    func changesDuringRefreshScheduleExactlyOneMore() async throws {
        let harness = Harness(holdsRefresh: true)
        harness.coordinator.startWatchingNetwork()

        harness.source.fire()
        try await waitUntil { harness.refreshCount == 1 }
        for _ in 0..<5 { harness.source.fire() }
        try await settle()
        #expect(harness.refreshCount == 1)

        harness.releaseRefresh()
        try await waitUntil { harness.refreshCount == 2 }
        harness.releaseRefresh()
        try await settle()
        #expect(harness.refreshCount == 2)
        await harness.coordinator.shutdown()
    }

    @Test("Nothing watches or refreshes before the server runs")
    func nothingWatchesWhileStopped() async throws {
        let harness = Harness()
        await harness.coordinator.startIfEnabled()
        #expect(harness.coordinator.isEnabled == false)
        #expect(harness.source.startCount == 0)

        harness.source.fire()
        try await settle()
        #expect(harness.refreshCount == 0)
    }

    @Test("Shutdown stops watching and drops late changes")
    func shutdownStopsWatching() async throws {
        let harness = Harness()
        harness.coordinator.startWatchingNetwork()
        await harness.coordinator.shutdown()
        #expect(harness.source.stopCount == 1)

        harness.source.fire()
        try await settle()
        #expect(harness.refreshCount == 0)
    }

    @Test("Turning Direct Sync off stops watching")
    func turningOffStopsWatching() async throws {
        let harness = Harness()
        harness.coordinator.startWatchingNetwork()
        harness.coordinator.isEnabled = false
        try await waitUntil { harness.source.stopCount == 1 }

        harness.source.fire()
        try await settle()
        #expect(harness.refreshCount == 0)
    }

    // MARK: - Fixtures

    @MainActor
    final class FakeNetworkChangeSource: DirectSyncNetworkChangeSource {
        private(set) var startCount = 0
        private(set) var stopCount = 0
        /// Kept after `stop()` so a test can deliver a late callback, as a monitor's queue can.
        private var onChange: (@Sendable () -> Void)?

        func start(onChange: @escaping @Sendable () -> Void) {
            startCount += 1
            self.onChange = onChange
        }

        func stop() { stopCount += 1 }

        func fire() { onChange?() }
    }

    @MainActor
    final class Harness {
        let source = FakeNetworkChangeSource()
        let coordinator: DirectSyncCoordinator
        private(set) var refreshCount = 0
        private var heldRefreshes: [CheckedContinuation<Void, Never>] = []
        private let defaults: UserDefaults
        init(debounce: Duration = .zero, holdsRefresh: Bool = false) {
            defaults = UserDefaults.makeEphemeral()
            let harnessRef = WeakBox<Harness>()
            let refresh: @MainActor () async -> Void = {
                guard let harness = harnessRef.value else { return }
                harness.refreshCount += 1
                if holdsRefresh {
                    await withCheckedContinuation { harness.heldRefreshes.append($0) }
                }
            }
            coordinator = DirectSyncCoordinator(
                preferences: Preferences(defaults: defaults),
                lineage: CompanionLineage(defaults: defaults),
                authStore: DirectSyncAuthStore(),
                serverName: "Test Mac",
                networkChanges: self.source,
                networkChangeDebounce: debounce,
                networkPolicyRefresh: refresh)
            harnessRef.value = self
        }

        func releaseRefresh() {
            guard !heldRefreshes.isEmpty else { return }
            heldRefreshes.removeFirst().resume()
        }
    }

    @MainActor
    final class WeakBox<T: AnyObject> {
        weak var value: T?
    }

    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(50))
    }

    private func waitUntil(
        timeout: Duration = .seconds(60),
        _ condition: @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            guard clock.now < deadline else {
                Issue.record("Timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
#endif
