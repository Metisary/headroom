import Foundation
import AppKit
import Testing
import HeadroomCore
@testable import Headroom

@MainActor
@Suite(.sharedAppState, .serialized) struct MenuBarSloshTests {
    private let key = AccountKey(providerID: .claude, accountID: .primary)
    private let start = Date(timeIntervalSince1970: 100.25)

    private func meter(pending: Bool = false, live: Bool = false,
                       source: AccountKey? = nil, provider: ProviderID? = .claude) -> MenuBarMeter {
        MenuBarMeter(summary: .init(text: "73%", providerID: provider, detail: "Claude",
            isNeutral: pending), fill: pending ? nil : 0.73, awaitingFirstReading: pending,
            isLiveReading: live, sourceAccountKey: source ?? key)
    }

    @Test func sloshUsesTheSharedWallClockAndStopsAtTheNextWrap() {
        let motion = MenuBarSlosh(autoTick: false)
        let meters = [meter(pending: true)]
        motion.update(meters: meters, automatic: false, updating: [.provider(.claude)], reduceMotion: false, at: start)
        #expect(motion.presentation(for: meters[0], automatic: false, at: start).wavePhase
            == LoadingMotionClock.sloshPhase(at: start))
        motion.update(meters: meters, automatic: false, updating: [], reduceMotion: false,
                      at: start.addingTimeInterval(0.2))
        #expect(motion.presentation(for: meters[0], automatic: false,
                                   at: Date(timeIntervalSince1970: 100.99)).wavePhase != nil)
        #expect(motion.presentation(for: meters[0], automatic: false,
                                   at: Date(timeIntervalSince1970: 101)).wavePhase == nil)
        #expect(motion.deadline == Date(timeIntervalSince1970: 101))
    }

    @Test func firstLiveReadingPlaysFourFramesThenStops() {
        let motion = MenuBarSlosh(autoTick: false)
        motion.update(meters: [meter(pending: true)], automatic: false, updating: [], reduceMotion: false, at: start)
        let live = meter(live: true)
        motion.update(meters: [live], automatic: false, updating: [], reduceMotion: false, at: start)
        for frame in 0..<LoadingMotionConstants.menuBarPrintFrameCount {
            let date = start.addingTimeInterval(Double(frame) * 0.1 + 0.001)
            #expect(motion.presentation(for: live, automatic: false, at: date).ink == .printing(frame: frame))
        }
        #expect(motion.presentation(for: live, automatic: false, at: start.addingTimeInterval(0.401)).ink == .solid)
        #expect(!motion.isActive)
    }

    @Test func automaticIdentitySurvivesNeutralBecomingAProviderSummary() {
        let motion = MenuBarSlosh(autoTick: false)
        motion.update(meters: [meter(pending: true, provider: nil)], automatic: true,
                      updating: [.automatic], reduceMotion: false, at: start)
        let live = meter(live: true)
        motion.update(meters: [live], automatic: true, updating: [], reduceMotion: false, at: start)
        #expect(motion.presentation(for: live, automatic: true, at: start).ink == .printing(frame: 0))
    }

    /// A ghost waits on several accounts, and the first to land prints, whether the
    /// accounts belong to one provider or to the automatic summary's candidates.
    @Test(arguments: [true, false])
    func theFirstOfSeveralAwaitedAccountsPrintsAndFinishesItsWave(automatic: Bool) {
        let other = AccountKey(providerID: automatic ? .codex : .claude, accountID: AccountID("work"))
        func pill(_ sources: [AccountKey], live: Bool) -> MenuBarMeter {
            MenuBarMeter(summary: .init(text: "73%", providerID: .claude, detail: "Claude", isNeutral: !live),
                         fill: nil, awaitingFirstReading: !live, isLiveReading: live,
                         isAutomaticSummary: automatic, sources: sources)
        }
        let motion = MenuBarSlosh(autoTick: false)
        let ghost = pill([key, other], live: false)
        motion.update(meters: [ghost], automatic: automatic, updating: [ghost.id], reduceMotion: false, at: start)
        let landed = pill([key], live: true)
        motion.update(meters: [landed], automatic: automatic, updating: [], reduceMotion: false, at: start)
        #expect(motion.presentation(for: landed, automatic: automatic, at: start).ink == .printing(frame: 0))
        #expect(motion.presentation(for: landed, automatic: automatic, at: start).wavePhase != nil)
        // A later change of contributors is not an arrival.
        let both = pill([key, other], live: true)
        motion.update(meters: [both], automatic: automatic, updating: [], reduceMotion: false, at: start.addingTimeInterval(2))
        #expect(motion.presentation(for: both, automatic: automatic, at: start.addingTimeInterval(2)).ink == .solid)
    }

    @Test func automaticPendingPillFinishesItsFinalActiveProbeWave() {
        let motion = MenuBarSlosh(autoTick: false)
        let pending = meter(pending: true, provider: nil)
        motion.update(meters: [pending], automatic: true, updating: [.automatic],
                      reduceMotion: false, at: start)
        motion.update(meters: [pending], automatic: true, updating: [], reduceMotion: false,
                      probeEndTimes: [.automatic: start.addingTimeInterval(0.2)],
                      at: start.addingTimeInterval(0.2))
        #expect(motion.presentation(for: pending, automatic: true,
                                   at: Date(timeIntervalSince1970: 100.99)).wavePhase != nil)
        #expect(motion.presentation(for: pending, automatic: true,
                                   at: Date(timeIntervalSince1970: 101)).wavePhase == nil)
        #expect(motion.deadline == Date(timeIntervalSince1970: 101))
    }

    @Test func staleLandingAndSourceSwitchNeverPretendAFreshReadingArrived() {
        let motion = MenuBarSlosh(autoTick: false)
        motion.update(meters: [meter(pending: true)], automatic: false, updating: [], reduceMotion: false, at: start)
        let stale = meter()
        motion.update(meters: [stale], automatic: false, updating: [], reduceMotion: false, at: start)
        #expect(motion.presentation(for: stale, automatic: false, at: start).ink == .solid)
        motion.update(meters: [meter(pending: true)], automatic: false, updating: [], reduceMotion: false, at: start)
        let other = meter(live: true, source: AccountKey(providerID: .claude, accountID: AccountID("work")))
        motion.update(meters: [other], automatic: false, updating: [], reduceMotion: false, at: start)
        #expect(motion.presentation(for: other, automatic: false, at: start).ink == .solid)
    }

    @Test func reduceMotionUsesUniformBlendFramesAndNoWave() {
        let motion = MenuBarSlosh(autoTick: false)
        motion.update(meters: [meter(pending: true)], automatic: false, updating: [.provider(.claude)], reduceMotion: true, at: start)
        let live = meter(live: true)
        motion.update(meters: [live], automatic: false, updating: [.provider(.claude)], reduceMotion: true, at: start)
        #expect(motion.presentation(for: live, automatic: false, at: start).ink == .crossfade(frame: 0))
        #expect(motion.presentation(for: live, automatic: false, at: start).wavePhase == nil)
        #expect(motion.presentation(for: live, automatic: false, at: start.addingTimeInterval(0.401)).ink == .solid)
    }

    @Test func settingsPreviewIsStaticEvenWhenMetersLandLive() {
        let pending = meter(pending: true)
        #expect(MenuBarSlosh.staticPresentation(for: pending).ink == .ghost)
        #expect(MenuBarSlosh.staticPresentation(for: pending).wavePhase == nil)
        #expect(MenuBarSlosh.staticPresentation(for: meter(live: true)).ink == .solid)
    }

    @Test func pendingPreviewUsesTheNativeGhostPathAndLivePreviewKeepsItsValue() {
        let palette = MenuBarPalette(isDarkMenuBar: true)
        let pending = meter(pending: true)
        let defaultImage = MenuBarLabelRenderer.render(meters: [pending], showsPercentage: false, palette: palette).image
        let ghost = MenuBarLabelRenderer.render(meters: [pending], showsPercentage: false, palette: palette,
            presentations: [.provider(.claude): .init(ink: .ghost)]).image
        let solid = MenuBarLabelRenderer.render(meters: [pending], showsPercentage: false, palette: palette,
            presentations: [.provider(.claude): .init(ink: .solid)]).image
        #expect(defaultImage.tiffRepresentation == ghost.tiffRepresentation)
        #expect(defaultImage.tiffRepresentation != solid.tiffRepresentation)
        let live = meter(live: true)
        let liveDefault = MenuBarLabelRenderer.render(meters: [live], showsPercentage: false, palette: palette).image
        let liveSolid = MenuBarLabelRenderer.render(meters: [live], showsPercentage: false, palette: palette,
            presentations: [.provider(.claude): .init(ink: .solid)]).image
        #expect(liveDefault.tiffRepresentation == liveSolid.tiffRepresentation)
    }

    /// CA-MB1: only the liquid moves. Ghost, print, blend and every wave frame leave the
    /// provider mark's pixels exactly where they were.
    @Test func theMarkSitsStillWhileThePillSloshesOrShowsItsGhost() throws {
        let poses: [MenuBarSlosh.Presentation] = [.init(ink: .solid), .init(ink: .ghost),
            .init(ink: .printing(frame: 1)), .init(ink: .crossfade(frame: 2))]
            + (0..<LoadingMotionConstants.sloshFrameCount).map { .init(ink: .solid, wavePhase: $0) }
            + (0..<LoadingMotionConstants.sloshFrameCount).map { .init(ink: .ghost, wavePhase: $0) }
        for dark in [true, false] {
            let palette = MenuBarPalette(isDarkMenuBar: dark)
            for pending in [true, false] {
                let marks = try poses.map { pose -> [[UInt8]] in
                    let image = MenuBarLabelRenderer.render(meters: [meter(pending: pending, live: !pending)],
                        showsPercentage: true, palette: palette, presentations: [.provider(.claude): pose],
                        showsMarks: true).image
                    return MenuBarMarkRenderTests.columns(try MenuBarMarkRenderTests.bitmap(image, scale: 2),
                        from: 0, to: MenuBarLabelGeometry.markBoxSize, scale: 2)
                }
                #expect(marks.allSatisfy { $0 == marks[0] }, "dark \(dark) pending \(pending)")
                #expect(marks[0].contains { $0[3] > 0 })
            }
        }
    }

    @Test func finishWaveUsesTheActualProbeEndAndHiddenProvidersDoNotTick() {
        let motion = MenuBarSlosh(autoTick: false)
        let pending = meter(pending: true)
        motion.update(meters: [pending], automatic: false, updating: [.provider(.codex)], reduceMotion: false, at: start)
        #expect(!motion.isActive)
        motion.update(meters: [pending], automatic: false, updating: [.provider(.claude)], reduceMotion: false, at: start)
        motion.update(meters: [pending], automatic: false, updating: [], reduceMotion: false,
            probeEndTimes: [.provider(.claude): Date(timeIntervalSince1970: 100.9)], at: Date(timeIntervalSince1970: 101.05))
        #expect(motion.presentation(for: pending, automatic: false, at: Date(timeIntervalSince1970: 101.05)).wavePhase == nil)
        #expect(motion.deadline == Date(timeIntervalSince1970: 101))
    }

    @Test func automaticMainSwitchDoesNotPrintAnExistingLiveReading() {
        let motion = MenuBarSlosh(autoTick: false)
        motion.update(meters: [meter(pending: true, provider: nil)], automatic: true, updating: [],
            reduceMotion: false, at: start)
        let other = AccountKey(providerID: .claude, accountID: AccountID("work"))
        let live = meter(live: true, source: other)
        motion.update(meters: [live], automatic: true, updating: [], reduceMotion: false,
                      at: start)
        #expect(motion.presentation(for: live, automatic: true, at: start).ink == .solid)
    }

    @Test func printAndBlendFinishAtTheSameNativeSolidImage() {
        let palette = MenuBarPalette(isDarkMenuBar: true)
        let solid = VesselGlyph.menuBarImage(fill: 0.73, severity: .healthy, isNeutral: false, palette: palette)
        let printed = VesselGlyph.menuBarImage(fill: 0.73, severity: .healthy, isNeutral: false,
                                               palette: palette, ink: .printing(frame: 3))
        let blended = VesselGlyph.menuBarImage(fill: 0.73, severity: .healthy, isNeutral: false,
                                               palette: palette, ink: .crossfade(frame: 3))
        #expect(printed.tiffRepresentation == solid.tiffRepresentation)
        #expect(blended.tiffRepresentation == solid.tiffRepresentation)
        let ghost = VesselGlyph.menuBarImage(fill: 0.73, severity: .healthy, isNeutral: false, palette: palette, ink: .ghost)
        #expect(ghost.tiffRepresentation != solid.tiffRepresentation)
    }

    @Test func probingAnEmptyLivePillCannotDrawLiquidAboveZero() {
        for dark in [false, true] {
            let palette = MenuBarPalette(isDarkMenuBar: dark)
            let empty = VesselGlyph.menuBarImage(fill: 0, severity: .critical,
                                                 isNeutral: false, palette: palette)
            for phase in 0..<LoadingMotionConstants.sloshFrameCount {
                let wave = VesselGlyph.menuBarImage(fill: 0, severity: .critical,
                    isNeutral: false, palette: palette, wavePhase: phase)
                #expect(wave.tiffRepresentation == empty.tiffRepresentation)
            }
        }
    }

    @Test func nativeClockStopsWhenInkSettlesAndWhenTheLabelLeaves() async throws {
        let motion = MenuBarSlosh()
        let now = Date()
        motion.update(meters: [meter(pending: true)], automatic: false, updating: [], reduceMotion: false, at: now)
        #expect(!motion.isClockRunning)
        let live = meter(live: true)
        motion.update(meters: [live], automatic: false, updating: [], reduceMotion: false, at: now)
        #expect(motion.isClockRunning)
        try await Task.sleep(for: .milliseconds(550))
        #expect(!motion.isClockRunning)
        #expect(motion.presentation(for: live, automatic: false, at: motion.frameDate).ink == .solid)
        motion.update(meters: [live], automatic: false, updating: [.provider(.claude)], reduceMotion: false, at: Date())
        #expect(motion.isClockRunning)
        motion.suspend()
        #expect(!motion.isClockRunning)
    }

    @Test func pinnedRenderingDerivesThePoseWithoutStartingAClock() {
        let motion = MenuBarSlosh()
        let pending = meter(pending: true)
        motion.update(meters: [pending], automatic: false, updating: [.provider(.claude)], reduceMotion: false,
                      clockEnabled: false, at: start)
        #expect(!motion.isClockRunning)
        #expect(motion.presentation(for: pending, automatic: false, at: start).wavePhase
            == LoadingMotionClock.sloshPhase(at: start))
        let live = meter(live: true)
        motion.update(meters: [live], automatic: false, updating: [], reduceMotion: false,
                      clockEnabled: false, at: start)
        #expect(!motion.isClockRunning)
        #expect(motion.presentation(for: live, automatic: false, at: start).ink == .printing(frame: 0))
        motion.update(meters: [live], automatic: false, updating: [.provider(.claude)], reduceMotion: false, at: Date())
        #expect(motion.isClockRunning)
        motion.update(meters: [live], automatic: false, updating: [.provider(.claude)], reduceMotion: false,
                      clockEnabled: false, at: Date())
        #expect(!motion.isClockRunning)
    }

    @Test func ghostUsesOneLevelBucketAndPrintCacheStaysBounded() {
        VesselGlyph.resetCacheForTesting()
        let palette = MenuBarPalette(isDarkMenuBar: true)
        let ghost = VesselGlyph.menuBarImage(fill: 0.1, severity: .healthy, isNeutral: true,
                                             palette: palette, ink: .ghost)
        let same = VesselGlyph.menuBarImage(fill: 0.9, severity: .healthy, isNeutral: true,
                                            palette: palette, ink: .ghost)
        #expect(ghost === same)
        for dark in [false, true] {
            for fill in [0.15, 0.73, 0.99] {
                for frame in 0..<4 {
                    _ = VesselGlyph.menuBarImage(fill: fill, severity: .healthy, isNeutral: false,
                        palette: MenuBarPalette(isDarkMenuBar: dark), ink: .printing(frame: frame))
                }
                #expect(VesselGlyph.transitionCacheEntryCount <= 8)
            }
        }
        let first = VesselGlyph.menuBarImage(fill: 0.15, severity: .healthy, isNeutral: false,
            palette: palette, ink: .printing(frame: 0))
        _ = VesselGlyph.menuBarImage(fill: 0.99, severity: .healthy, isNeutral: false,
            palette: palette, ink: .printing(frame: 0))
        let restored = VesselGlyph.menuBarImage(fill: 0.15, severity: .healthy, isNeutral: false,
            palette: palette, ink: .printing(frame: 0))
        #expect(first.tiffRepresentation == restored.tiffRepresentation)
        #expect(VesselGlyph.transitionCacheEntryCount <= 8)
    }
}

/// Copy audit A3: `needsAttention` is any permanent failure (a missing or outdated CLI, a
/// folder approval), so the menu bar's tooltip and VoiceOver say attention, not sign-in, and
/// carry no em dash.
@MainActor
@Suite(.sharedAppState) struct MenuBarAttentionLabelTests {
    private func label(_ summary: MenuBarSummary) -> MenuBarLabelRenderResult {
        MenuBarLabelRenderer.render(meters: [MenuBarMeter(summary: summary, fill: summary.isNeutral ? nil : 0.4)],
                                    showsPercentage: true, palette: MenuBarPalette(isDarkMenuBar: false))
    }

    @Test func aNeutralLabelNeedingAttentionSaysAttention() {
        let result = label(MenuBarSummary(text: "—", providerID: nil, detail: nil, isNeutral: true,
                                          needsAttention: true))
        #expect(result.accessibilityLabel == "AI usage. A provider needs attention")
        #expect(result.tooltip == "AI usage. A provider needs attention")
    }

    @Test func aReadingNeedingAttentionSaysAttention() {
        let result = label(MenuBarSummary(text: "40%", providerID: .claude, detail: "Claude 5h", isNeutral: false,
                                          needsAttention: true))
        #expect(result.tooltip.hasSuffix(", needs attention"), "\(result.tooltip)")
        #expect(!result.tooltip.contains("sign-in"))
    }
}

@MainActor
@Suite(.sharedAppState)
struct MenuBarAccountRenderTests {
    private func store(accountCount: Int, defaults: UserDefaults) async -> UsageStore {
        let prefs = Preferences(defaults: defaults)
        prefs.menuBarFillSource = .codex
        let accounts = Array([
            ProviderAccount.builtIn(for: .codex),
            ProviderAccount(id: AccountID("work"), providerID: .codex, label: "Work"),
            ProviderAccount(id: AccountID("side"), providerID: .codex, label: "Side"),
        ].prefix(accountCount))
        let providers = zip(accounts, [100.0, 64, 28]).map { account, used in
            let window = UsageWindow(kind: .weekly, utilization: used, resetsAt: Date.distantFuture)
            let snapshot = UsageSnapshot(providerID: .codex, windows: [window], planLabel: nil,
                                         capturedAt: Date(), freshness: .live)
            return DemoUsageProvider(id: .codex, displayName: "Codex", snapshot: snapshot, accountID: account.id)
        }
        let store = UsageStore(providers: providers, preferences: prefs, accounts: accounts)
        await store.refreshAll()
        return store
    }

    @Test func accountModesUseTheSameValuesInTheImageTooltipAndVoiceOver() async throws {
        // Set TEST_RUNNER_HEADROOM_MENU_SHOTS to an existing folder to keep the 2× label PNGs.
        let output = ProcessInfo.processInfo.environment["HEADROOM_MENU_SHOTS"]
        for count in 1...3 {
            let suite = "headroom.menu-bar-render.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = await store(accountCount: count, defaults: defaults)
            for dark in [false, true] {
                let palette = MenuBarPalette(isDarkMenuBar: dark)
                var singleDigest: String?
                for mode in MenuBarAccountMode.allCases {
                    store.setMenuBarAccountMode(mode)
                    let meters = store.menuBarMeters
                    let result = MenuBarLabelRenderer.render(meters: meters, showsPercentage: true,
                                                              palette: palette, showsMarks: store.menuBarShowsMarks)
                    #expect(result.accessibilityLabel == result.tooltip)
                    let bitmap = try MenuBarMarkRenderTests.bitmap(result.image, scale: 2)
                    if count == 1 {
                        let digest = MenuBarMarkRenderTests.digest(bitmap)
                        if let singleDigest { #expect(digest == singleDigest) }
                        singleDigest = digest
                        #expect(result.tooltip == "Codex weekly, 0% left")
                    } else {
                        switch mode {
                        case .average:
                            let mean = count == 2 ? 18 : 36
                            #expect(result.tooltip == "Codex weekly, average of \(count) accounts, \(mean)% left")
                        case .best:
                            let best = count == 2 ? "Work, 36%" : "Side, 72%"
                            #expect(result.tooltip == "Codex weekly, best account, \(best) left")
                        case .each:
                            let titles = ["Codex weekly, Main, 0% left", "Codex weekly, Work, 36% left",
                                          "Codex weekly, Side, 72% left"]
                            #expect(result.tooltip == titles.prefix(count).joined(separator: "; "))
                            let plain = MenuBarLabelRenderer.render(meters: meters, showsPercentage: true, palette: palette)
                            #expect(result.image.size.width - plain.image.size.width == 16)
                        case .main:
                            #expect(result.tooltip == "Codex weekly, 0% left")
                        }
                    }
                    if let output {
                        let png = try #require(bitmap.representation(using: .png, properties: [:]))
                        let file = "\(count)-\(mode.rawValue)-\(dark ? "dark" : "light").png"
                        try png.write(to: URL(fileURLWithPath: output).appendingPathComponent(file))
                    }
                }
            }
        }
    }
}
