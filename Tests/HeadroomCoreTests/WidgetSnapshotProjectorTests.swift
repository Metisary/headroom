import Testing
import Foundation
@testable import HeadroomCore

struct WidgetSnapshotProjectorTests {
    private let now = Date(timeIntervalSince1970: 2_000_000)
    private let reset = Date(timeIntervalSince1970: 2_100_000)

    @Test func liveProvidersProjectWeeklySummaries() {
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [
                .claude: .live(.claude, windows: [
                    UsageWindow(kind: .weekly, utilization: 40, resetsAt: reset),
                    UsageWindow(kind: .fiveHour, utilization: 10, resetsAt: reset),
                ], plan: "max", at: now),
                .codex: .live(.codex, windows: [
                    UsageWindow(kind: .weekly, utilization: 25, resetsAt: reset),
                ], plan: "pro", at: now),
            ],
            providerOrder: [.claude, .codex],
            displayNames: [.claude: "Claude", .codex: "Codex"],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            generatedAt: now
        )

        #expect(envelope.status == .enabled)
        #expect(envelope.providers.count == 2)
        #expect(envelope.weeklyProviders[0].weeklyWindow?.percentRemaining == 60)
        #expect(envelope.weeklyProviders[1].weeklyWindow?.percentRemaining == 75)
    }

    @Test func widgetProvidersHonorSelectionOrderAndCap() {
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [:],
            providerOrder: [.claude, .codex, .grok, .cursor],
            displayNames: [:],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            widgetProviderSelection: [.grok, .cursor, .claude],
            generatedAt: now
        )

        #expect(envelope.widgetProviderSelection == ["grok", "cursor"])
        #expect(envelope.widgetProviders.map(\.id) == ["grok", "cursor"])
    }

    @Test func widgetProvidersFallBackWhenSelectionHasNoAvailableProvider() {
        let envelope = WidgetSnapshotEnvelope(
            generatedAt: now,
            status: .enabled,
            providers: WidgetSnapshotProjector.project(
                snapshots: [:],
                providerOrder: [.claude, .codex],
                displayNames: [:],
                renewalDate: { _ in nil },
                widgetsEnabled: true,
                generatedAt: now
            ).providers,
            widgetProviderSelection: ["future-provider"]
        )

        #expect(envelope.widgetProviders.map(\.id) == ["claude", "codex"])
    }

    @Test func widgetProvidersFallBackToFirstTwoProviders() {
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [:],
            providerOrder: [.claude, .codex, .grok],
            displayNames: [:],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            generatedAt: now
        )

        #expect(envelope.widgetProviderSelection == nil)
        #expect(envelope.widgetProviders.map(\.id) == ["claude", "codex"])

        let emptySelection = WidgetSnapshotProjector.project(
            snapshots: [:],
            providerOrder: [.claude, .codex, .grok],
            displayNames: [:],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            widgetProviderSelection: [],
            generatedAt: now
        )
        #expect(emptySelection.widgetProviders.map(\.id) == ["claude", "codex"])
    }

    @Test func missingWeeklyWindowOnlyAffectsThatProvider() {
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [
                .claude: .live(.claude, windows: [
                    UsageWindow(kind: .fiveHour, utilization: 10, resetsAt: reset),
                ], at: now),
                .codex: .live(.codex, windows: [
                    UsageWindow(kind: .weekly, utilization: 30, resetsAt: reset),
                ], at: now),
            ],
            providerOrder: [.claude, .codex],
            displayNames: [.claude: "Claude", .codex: "Codex"],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            generatedAt: now
        )

        #expect(envelope.weeklyProviders[0].weeklyWindow == nil)
        #expect(envelope.weeklyProviders[1].weeklyWindow?.percentRemaining == 70)
    }

    @Test func bankedResetsDoNotChangeTheWidgetEnvelope() {
        let base = UsageSnapshot(
            providerID: .codex,
            windows: [UsageWindow(kind: .weekly, utilization: 30, resetsAt: reset)],
            planLabel: "plus",
            capturedAt: now,
            freshness: .live
        )
        let withSpare = UsageSnapshot(
            providerID: .codex,
            windows: base.windows,
            planLabel: base.planLabel,
            bankedResets: 2,
            capturedAt: now,
            freshness: .live
        )
        let plain = WidgetSnapshotProjector.project(
            snapshots: [.codex: base],
            providerOrder: [.codex],
            displayNames: [.codex: "Codex"],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            generatedAt: now
        )
        let counted = WidgetSnapshotProjector.project(
            snapshots: [.codex: withSpare],
            providerOrder: [.codex],
            displayNames: [.codex: "Codex"],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            generatedAt: now
        )
        #expect(counted == plain)
    }

    @Test func staleProviderCarriesSafeMessageAndPriorWindows() {
        let snapshot = UsageSnapshot(
            providerID: .claude,
            windows: [UsageWindow(kind: .weekly, utilization: 95, resetsAt: reset)],
            planLabel: nil,
            capturedAt: now,
            freshness: .stale(.needsReauth("Run `claude`"))
        )
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [.claude: snapshot],
            providerOrder: [.claude],
            displayNames: [.claude: "Claude"],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            generatedAt: now
        )

        guard case .stale(let message, let needsAttention) = envelope.providers[0].freshness else {
            Issue.record("expected stale provider")
            return
        }
        // Audit C1: typed copy, the phone's, never the reason's own text.
        #expect(message == "Sign in again on your Mac")
        #expect(needsAttention)
        #expect(envelope.providers[0].weeklyWindow?.severity == .critical)
    }

    /// Audit C1: the Mac widget printed source text ("Last known usage — refreshing",
    /// "Service error (503)") beside a stale provider's name while the phone printed typed
    /// copy for the same state. Both now say the phone's sentence.
    @Test func macWidgetStatusTextMatchesThePhoneForOneState() {
        let reasons: [FailureReason] = [
            .transient("Last known usage — refreshing"), .transient("Service error (503)"),
            .decode("No usage windows in Codex response"),
            .providerSetup(.grokTransientCapture), .notLoggedIn("Run `codex login`"),
        ]
        for reason in reasons {
            let snapshot = UsageSnapshot(
                providerID: .codex,
                windows: [UsageWindow(kind: .weekly, utilization: 40, resetsAt: reset)],
                planLabel: nil, capturedAt: now, freshness: .stale(reason))
            func project(_ context: WidgetProjectionContext) -> WidgetProviderFreshness {
                WidgetSnapshotProjector.project(
                    snapshots: [.codex: snapshot], providerOrder: [.codex],
                    displayNames: [.codex: "Codex"], renewalDate: { _ in nil },
                    widgetsEnabled: true, generatedAt: now, context: context
                ).providers[0].freshness
            }
            let mac = project(.localWidget)
            #expect(mac == project(.phoneSync(attention: [:])))
            guard case .stale(let message, _) = mac else {
                Issue.record("expected stale provider")
                continue
            }
            #expect(message != reason.message)
        }
        let refreshing = UsageSnapshot(
            providerID: .codex, windows: [], planLabel: nil, capturedAt: now,
            freshness: .stale(.transient("Last known usage — refreshing")))
        #expect(WidgetSnapshotProjector.project(
            snapshots: [.codex: refreshing], providerOrder: [.codex], displayNames: [:],
            renewalDate: { _ in nil }, widgetsEnabled: true, generatedAt: now
        ).providers[0].freshness == .stale(
            message: "Couldn’t read usage. Your Mac will try again.", needsAttention: false))
    }

    @Test func unresolvedResetProjectionPreservesLiveAndStaleSemantics() {
        let observedAt = now.addingTimeInterval(-300)
        let liveWindow = UsageWindow(
            kind: .fiveHour,
            utilization: 0,
            resetSchedule: .unresolved(.absent)
        )
        let staleWindow = UsageWindow(
            kind: .fiveHour,
            utilization: 0,
            resetSchedule: .unresolved(.absent),
            freshness: .stale(observedAt: observedAt)
        )

        let live = WidgetSnapshotProjector.project(
            snapshots: [.claude: .live(.claude, windows: [liveWindow], at: now)],
            providerOrder: [.claude],
            displayNames: [.claude: "Claude"],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            generatedAt: now
        ).providers[0].windows[0]
        let stale = WidgetSnapshotProjector.project(
            snapshots: [.claude: .live(.claude, windows: [staleWindow], at: now)],
            providerOrder: [.claude],
            displayNames: [.claude: "Claude"],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            generatedAt: now
        ).providers[0].windows[0]

        #expect(live.utilization == 0)
        #expect(live.resetSchedule == .unresolved(.absent))
        #expect(live.observedAt == now)
        #expect(Countdown.resetText(schedule: live.resetSchedule, utilization: live.utilization, isLive: live.freshness.isLive, now: now) == "Available")
        #expect(stale.utilization == 0)
        #expect(stale.resetSchedule == .unresolved(.absent))
        #expect(stale.observedAt == observedAt)
        #expect(Countdown.resetText(schedule: stale.resetSchedule, utilization: stale.utilization, isLive: stale.freshness.isLive, now: now) == "Reset info unavailable")
    }

    @Test func disabledExportContainsNoProviderData() {
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [.claude: .live(.claude, windows: [UsageWindow(kind: .weekly, utilization: 5, resetsAt: reset)])],
            providerOrder: [.claude],
            displayNames: [.claude: "Claude"],
            renewalDate: { _ in nil },
            widgetsEnabled: false,
            apiSpendSnapshots: [
                .codex: APISpendSnapshot(
                    providerID: .codex,
                    displayName: "OpenAI API",
                    amount: 12.34,
                    currency: "usd",
                    periodLabel: "Current month",
                    capturedAt: now,
                    freshness: .live
                ),
            ],
            apiSpendProviderOrder: [.codex],
            generatedAt: now
        )

        #expect(envelope.status == .disabled)
        #expect(envelope.providers.isEmpty)
        #expect(envelope.apiSpendProviders.isEmpty)
    }

    @Test func enabledAPISpendProjectsInProviderOrder() {
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [:],
            providerOrder: [],
            displayNames: [:],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            apiSpendSnapshots: [
                .codex: APISpendSnapshot(
                    providerID: .codex,
                    displayName: "OpenAI API",
                    amount: 12.3,
                    currency: "usd",
                    periodLabel: "Current month",
                    capturedAt: now,
                    freshness: .live
                ),
                .claude: APISpendSnapshot(
                    providerID: .claude,
                    displayName: "Anthropic API",
                    amount: 4,
                    currency: "usd",
                    periodLabel: "Current month",
                    capturedAt: now.addingTimeInterval(-60),
                    freshness: .live
                ),
            ],
            apiSpendProviderOrder: [.claude, .codex],
            generatedAt: now
        )

        #expect(envelope.apiSpendProviders.map(\.id) == ["claude", "codex"])
        #expect(envelope.apiSpendProviders[0].displayName == "Anthropic API")
        #expect(envelope.apiSpendProviders[0].amount == 4)
        #expect(envelope.apiSpendProviders[0].currency == "usd")
        #expect(envelope.apiSpendProviders[0].periodLabel == "Current month")
        #expect(envelope.apiSpendProviders[0].capturedAt == now.addingTimeInterval(-60))
        #expect(envelope.apiSpendProviders[0].freshness == .live)
    }

    @Test func staleAPISpendProjectsSafeFreshnessAndPriorAmount() {
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [:],
            providerOrder: [],
            displayNames: [:],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            apiSpendSnapshots: [
                .codex: APISpendSnapshot(
                    providerID: .codex,
                    displayName: "OpenAI API",
                    amount: 12.3,
                    currency: "usd",
                    periodLabel: "Last 30 days",
                    capturedAt: now,
                    freshness: .stale(.notLoggedIn("Add API key on Mac"))
                ),
            ],
            apiSpendProviderOrder: [.codex],
            generatedAt: now
        )

        let spend = envelope.apiSpendProviders[0]
        #expect(spend.amount == 12.3)
        #expect(spend.periodLabel == "Last 30 days")
        guard case .stale(let message, let needsAttention) = spend.freshness else {
            Issue.record("expected stale API spend")
            return
        }
        #expect(message == "Add API key on Mac")
        #expect(needsAttention)
        // The typed reason rides alongside so the companion can badge the same way the
        // Mac card does instead of collapsing every permanent failure to "Needs setup".
        #expect(spend.attention == .missingKey)
    }

    @Test func rejectedAPISpendKeyProjectsItsOwnAttention() {
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [:],
            providerOrder: [],
            displayNames: [:],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            apiSpendSnapshots: [
                .claude: .stale(
                    providerID: .claude,
                    displayName: "Anthropic API",
                    periodLabel: "September",
                    reason: .needsReauth("Anthropic admin key rejected")
                ),
            ],
            apiSpendProviderOrder: [.claude],
            generatedAt: now
        )

        #expect(envelope.apiSpendProviders[0].attention == .keyRejected)
    }

    @Test func nonSubscriptionAllowanceWindowsAreFilteredOutOfWidgets() {
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [
                .codex: .live(.codex, windows: [
                    UsageWindow(kind: .weekly, utilization: 25, resetsAt: reset),
                    UsageWindow(kind: .other("GPT-5.3"), utilization: 90, resetsAt: reset),
                ], at: now),
            ],
            providerOrder: [.codex],
            displayNames: [.codex: "Codex"],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            generatedAt: now
        )

        #expect(envelope.providers[0].windows.map(\.kind) == [.weekly])
    }

    @Test func codexSparkWindowsCanBeIncludedInWidgetSnapshots() {
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [
                .codex: .live(.codex, windows: [
                    UsageWindow(kind: .weekly, utilization: 25, resetsAt: reset),
                    UsageWindow(kind: .other("codex-spark 5h"), utilization: 40, resetsAt: reset),
                    UsageWindow(kind: .other("GPT-5.3-Codex-Spark weekly"), utilization: 93, resetsAt: reset),
                    UsageWindow(kind: .other("GPT-5.3"), utilization: 90, resetsAt: reset),
                ], at: now),
            ],
            providerOrder: [.codex],
            displayNames: [.codex: "Codex"],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            showsCodexSparkCounters: true,
            generatedAt: now
        )

        #expect(envelope.providers[0].windows.map(\.kind) == [
            .weekly,
            .other("codex-spark 5h"),
            .other("GPT-5.3-Codex-Spark weekly"),
        ])
        #expect(envelope.providers[0].extraCounterWindows.count == 2)
        #expect(envelope.providers[0].weeklyDisplayWindows.map(\.label) == ["Weekly", "GPT-5.3-Codex-Spark weekly"])
        #expect(envelope.providers[0].limitingExtraWeeklyWindow?.compactLabel == "Spark")
        #expect(envelope.providers[0].limitingExtraWeeklyWindow?.roundedPercentRemaining == 7)
    }

    @Test func antigravityFiveHourWindowsCanBeLeftOutOfWidgetSnapshots() {
        let rows: [UsageWindow] = [
            UsageWindow(kind: .other("Gemini 5h"), utilization: 95, resetsAt: reset),
            UsageWindow(kind: .other("Gemini weekly"), utilization: 25, resetsAt: reset),
            UsageWindow(kind: .other("Other 5h"), utilization: 90, resetsAt: reset),
            UsageWindow(kind: .other("Other weekly"), utilization: 40, resetsAt: reset),
        ]
        func project(
            shows: Bool, showsOtherWeekly: Bool = true, context: WidgetProjectionContext = .localWidget
        ) -> WidgetSnapshotEnvelope {
            WidgetSnapshotProjector.project(
                snapshots: [
                    .antigravity: .live(.antigravity, windows: rows, at: now),
                    .codex: .live(.codex, windows: [
                        UsageWindow(kind: .weekly, utilization: 10, resetsAt: reset),
                    ], at: now),
                ],
                providerOrder: [.antigravity, .codex],
                displayNames: [.antigravity: "Antigravity", .codex: "Codex"],
                renewalDate: { _ in nil },
                widgetsEnabled: true,
                antigravityRowVisibility: AntigravityRowVisibility(
                    showsFiveHourWindows: shows, showsOtherWeeklyRow: showsOtherWeekly),
                generatedAt: now,
                context: context
            )
        }

        #expect(project(shows: true).providers[0].windows.count == 4)
        for context in [WidgetProjectionContext.localWidget, .phoneSync(attention: [:])] {
            let hidden = project(shows: false, context: context)
            #expect(hidden.providers[0].windows.map(\.kind) == [.other("Gemini weekly"), .other("Other weekly")])
            #expect(hidden.providers[1].windows.map(\.kind) == [.weekly])
            // The tightest row the widgets rank is a weekly one now.
            #expect(hidden.providers[0].windows.map(\.percentRemaining).min() == 60)

            // R6: "Show Claude & GPT weekly row" off drops Other weekly and keeps the rest.
            let noOtherWeekly = project(shows: true, showsOtherWeekly: false, context: context)
            #expect(noOtherWeekly.providers[0].windows.map(\.kind)
                == [.other("Gemini 5h"), .other("Gemini weekly"), .other("Other 5h")])
            #expect(noOtherWeekly.providers[1].windows.map(\.kind) == [.weekly])

            let bothOff = project(shows: false, showsOtherWeekly: false, context: context)
            #expect(bothOff.providers[0].windows.map(\.kind) == [.other("Gemini weekly")])
        }
    }

    @Test func sparkWindowSettingDoesNotExposeNonCodexWindows() {
        // The spark counter setting is Codex-only: a Claude spark-labeled window that is
        // not a weekly sub-limit must not leak in on its back.
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [
                .claude: .live(.claude, windows: [
                    UsageWindow(kind: .other("claude spark 5h"), utilization: 10, resetsAt: reset),
                ], at: now),
            ],
            providerOrder: [.claude],
            displayNames: [.claude: "Claude"],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            showsCodexSparkCounters: true,
            generatedAt: now
        )

        #expect(envelope.providers[0].windows.isEmpty)
    }

    @Test func claudeWeeklySubLimitsSurfaceInWidgets() {
        // Claude's model-specific weekly sub-limit ("Weekly (Fable)") rides with the
        // weekly window into the widget, independent of the Codex spark setting, so a
        // more restrictive value can appear as compact large-widget header context.
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [
                .claude: .live(.claude, windows: [
                    UsageWindow(kind: .weekly, utilization: 20, resetsAt: reset),
                    UsageWindow(kind: .fiveHour, utilization: 5, resetsAt: reset),
                    UsageWindow(kind: .other("Weekly (Fable)"), utilization: 62, resetsAt: reset),
                ], at: now),
            ],
            providerOrder: [.claude],
            displayNames: [.claude: "Claude"],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            generatedAt: now
        )

        #expect(envelope.providers[0].windows.map(\.kind) == [
            .weekly,
            .fiveHour,
            .other("Weekly (Fable)"),
        ])
        #expect(envelope.providers[0].extraWeeklyWindows.map(\.label) == ["Weekly (Fable)"])
        #expect(envelope.providers[0].limitingExtraWeeklyWindow?.compactLabel == "Fable")
        #expect(envelope.providers[0].limitingExtraWeeklyWindow?.roundedPercentRemaining == 38)
    }

    @Test func retainedClaudeSubLimitCarriesLastKnownStateIntoWidgets() {
        let observedAt = now.addingTimeInterval(-3_600)
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [
                .claude: .live(.claude, windows: [
                    UsageWindow(kind: .weekly, utilization: 20, resetsAt: reset),
                    UsageWindow(
                        kind: .other("Weekly (Fable)"),
                        utilization: 62,
                        resetsAt: reset,
                        freshness: .stale(observedAt: observedAt)
                    ),
                ], at: now),
            ],
            providerOrder: [.claude],
            displayNames: [.claude: "Claude"],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            generatedAt: now
        )

        #expect(envelope.providers[0].freshness == .live)
        #expect(
            envelope.providers[0].extraWeeklyWindows.first?.freshness
                == .stale(observedAt: observedAt)
        )
    }

    @Test func unavailableClaudeSubLimitDoesNotExposeItsOldPercentageToWidgets() {
        let unavailableSince = now.addingTimeInterval(-60)
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [
                .claude: .live(.claude, windows: [
                    UsageWindow(kind: .weekly, utilization: 20, resetsAt: reset),
                    UsageWindow(
                        kind: .other("Weekly (Fable)"),
                        utilization: 62,
                        resetsAt: reset,
                        freshness: .unavailable(since: unavailableSince)
                    ),
                ], at: now),
            ],
            providerOrder: [.claude],
            displayNames: [.claude: "Claude"],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            generatedAt: now
        )

        let fable = envelope.providers[0].extraWeeklyWindows.first
        #expect(fable?.freshness == .unavailable(since: unavailableSince))
        #expect(fable?.displayPercentRemaining == nil)
        #expect(envelope.providers[0].limitingExtraWeeklyWindow == nil)
    }

    @Test func matchingWeeklySubLimitDoesNotAddWidgetHeaderStatus() {
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [
                .claude: .live(.claude, windows: [
                    UsageWindow(kind: .weekly, utilization: 8, resetsAt: reset),
                    UsageWindow(kind: .fiveHour, utilization: 48, resetsAt: reset),
                    UsageWindow(kind: .other("Weekly (Fable)"), utilization: 8, resetsAt: reset),
                ], at: now),
            ],
            providerOrder: [.claude],
            displayNames: [.claude: "Claude"],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            generatedAt: now
        )

        #expect(envelope.providers[0].extraWeeklyWindows.count == 1)
        #expect(envelope.providers[0].limitingExtraWeeklyWindow == nil)
    }

    @Test func unknownProviderRoundTrips() throws {
        let other = ProviderID("other")
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [other: .live(other, windows: [UsageWindow(kind: .weekly, utilization: 20, resetsAt: reset)])],
            providerOrder: [other],
            displayNames: [other: "Other"],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            generatedAt: now
        )

        let data = try JSONEncoder().encode(envelope)
        let decoded = try JSONDecoder().decode(WidgetSnapshotEnvelope.self, from: data)
        #expect(decoded.providers[0].id == "other")
        #expect(decoded.providers[0].windows[0].kind == .weekly)
    }

    @Test func periodAndUnknownWindowsSurviveForGenericProviders() {
        let other = ProviderID("other")
        let monthly = WindowKind.billingPeriod(label: "Monthly", duration: 30 * 24 * 60 * 60)
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [other: .live(other, windows: [
                UsageWindow(kind: monthly, utilization: 20, resetsAt: reset),
                UsageWindow(kind: .other("Pool"), utilization: 40, resetsAt: reset),
            ])],
            providerOrder: [other],
            displayNames: [other: "Other"],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            generatedAt: now
        )

        #expect(envelope.providers[0].windows.map(\.kind) == [.other("Monthly"), .other("Pool")])
    }

    @Test func cursorNamedPoolsPreserveTheirProjectionContract() {
        let duration = 30 * 24 * 60 * 60.0
        let schedule = ResetSchedule.scheduled(reset)
        let envelope = WidgetSnapshotProjector.project(
            snapshots: [.cursor: UsageSnapshot(
                providerID: .cursor,
                windows: [
                    UsageWindow(
                        kind: .billingPeriod(label: "Cursor Models", duration: duration),
                        utilization: 31,
                        resetSchedule: schedule,
                        resetLabel: "Resets Oct 1"
                    ),
                    UsageWindow(
                        kind: .billingPeriod(label: "Other Models", duration: duration),
                        utilization: 63,
                        resetSchedule: schedule,
                        resetLabel: "Resets Oct 1"
                    ),
                ],
                planLabel: "Pro+",
                capturedAt: now,
                freshness: .live
            )],
            providerOrder: [.cursor],
            displayNames: [.cursor: "Cursor"],
            renewalDate: { _ in nil },
            widgetsEnabled: true,
            generatedAt: now
        )

        let windows = envelope.providers[0].windows
        #expect(windows.map(\.label) == ["Cursor Models", "Other Models"])
        #expect(windows.map(\.displayPercentRemaining) == [69, 37])
        #expect(windows.map(\.billingPeriodDuration) == [duration, duration])
        #expect(windows.map(\.resetSchedule) == [schedule, schedule])
        #expect(windows.map(\.resetLabel) == ["Resets Oct 1", "Resets Oct 1"])
    }
}

// MARK: - Phone sync projection (iPhone parity U5: KTD5, KTD9, KTD13)

/// Store states for the parity checks, built the way the Mac's demo modes compose them.
@MainActor
enum PhoneDemoStores {
    nonisolated static let now = Date(timeIntervalSince1970: 1_790_000_000.75)

    static func freshDefaults() -> UserDefaults {
        let defaults = UserDefaults.makeEphemeral()
        return defaults
    }

    /// The spend rows each scenario poses in the app (`AppComposition.demoSpendProviders`).
    static func spend(for scenario: DemoFixture.MultiAccountScenario?) -> [any APISpendProvider] {
        switch scenario {
        case .spendStates?:
            [
                DemoSpendProvider(id: .claude, displayName: "Anthropic API", snapshot: DemoFixture.anthropicSpendKeyRejected),
                DemoSpendProvider(id: .codex, displayName: "OpenAI API", snapshot: DemoFixture.openAISpend),
                DemoSpendProvider(id: .grok, displayName: "xAI API", snapshot: DemoFixture.xaiBalanceSpend),
                DemoSpendProvider(id: .cursor, displayName: "Cursor on-demand", snapshot: DemoFixture.cursorOnDemandSpend),
            ]
        case .spendRetained?:
            [
                DemoSpendProvider(id: .claude, displayName: "Anthropic API", snapshot: DemoFixture.anthropicSpendKeyRejectedRetained),
                DemoSpendProvider(id: .codex, displayName: "OpenAI API", snapshot: DemoFixture.openAISpendStaleRetained),
                DemoSpendProvider(id: .grok, displayName: "xAI API", snapshot: DemoFixture.xaiBalanceSpend),
                DemoSpendProvider(id: .cursor, displayName: "Cursor on-demand", snapshot: DemoFixture.cursorOnDemandSpend),
            ]
        default:
            [
                DemoSpendProvider(id: .claude, displayName: "Anthropic API", snapshot: DemoFixture.anthropicSpend),
                DemoSpendProvider(id: .codex, displayName: "OpenAI API", snapshot: DemoFixture.openAISpend),
            ]
        }
    }

    /// One `--demo <scenario>` store state after a full refresh. Fixture probes are read
    /// once up front so the envelope's simulated 4-second probes do not serialize.
    static func store(
        _ scenario: DemoFixture.MultiAccountScenario, widgetSpark: Bool, emailNames: Bool = false
    ) async -> UsageStore {
        let fixture = DemoFixture.multiFixture(for: scenario)
        let results = await withTaskGroup(of: (Int, UsageProviderFetchResult).self) { group in
            for (index, provider) in fixture.providers.enumerated() {
                group.addTask { (index, await provider.fetchResult()) }
            }
            var collected: [Int: UsageProviderFetchResult] = [:]
            for await (index, result) in group { collected[index] = result }
            return collected
        }
        let providers: [any UsageProvider] = fixture.providers.enumerated().map { index, provider in
            DemoUsageProvider(
                id: provider.id, displayName: provider.displayName,
                snapshot: results[index]!.snapshot, accountID: provider.accountID,
                capability: results[index]!.capability)
        }
        let defaults = freshDefaults()
        let preferences = Preferences(defaults: defaults)
        preferences.syncToIPhoneEnabled = true
        preferences.showCodexSparkCountersInWidgets = widgetSpark
        preferences.useEmailAsAccountName = emailNames
        let spend = spend(for: scenario)
        for provider in spend {
            if let surface = UsageSurface.api(for: provider.id) { preferences.setSurfaceEnabled(true, for: surface) }
        }
        for id in Set(fixture.accounts.map(\.providerID)) {
            if let surface = UsageSurface.subscription(for: id) { preferences.setSurfaceEnabled(true, for: surface) }
        }
        let continuity = UsageContinuityCache(defaults: defaults)
        for (key, snapshot) in fixture.continuitySnapshots { continuity.save(snapshot, for: key) }
        let registry = AccountRegistry(defaults: freshDefaults())
        registry.seed(fixture.accounts)
        let store = UsageStore(
            providers: providers, apiSpendProviders: spend, preferences: preferences,
            accounts: fixture.accounts, accountRegistry: registry,
            accountStorage: DemoAccountStorage(), continuityCache: continuity, now: { now })
        await store.refreshAll()
        return store
    }

    /// The bare `--demo` screenshot store (Claude + Codex with renewal dates set).
    static func singleStore(widgetSpark: Bool) async -> UsageStore {
        let preferences = Preferences(defaults: freshDefaults())
        preferences.syncToIPhoneEnabled = true
        preferences.showCodexSparkCountersInWidgets = widgetSpark
        preferences.setSurfaceEnabled(true, for: .anthropicAPI)
        preferences.setSurfaceEnabled(true, for: .openAIAPI)
        preferences.setRenewalDate(DemoFixture.renewalDate(for: .claude), for: .claude)
        preferences.setRenewalDate(DemoFixture.renewalDate(for: .codex), for: .codex)
        let store = UsageStore(
            providers: [
                DemoUsageProvider(id: .claude, displayName: "Claude", snapshot: DemoFixture.claudeSnapshot),
                DemoUsageProvider(id: .codex, displayName: "Codex", snapshot: DemoFixture.codexSnapshot),
            ],
            apiSpendProviders: spend(for: nil), preferences: preferences, now: { now })
        await store.refreshAll()
        return store
    }
}

@MainActor
@Suite
struct CompanionPhoneProjectionTests {
    typealias F = CompanionFixtures
    private let captured = Date(timeIntervalSince1970: 1_790_000_000.6)

    @Test func phoneSyncCanonicalizesTheSchema3ExportWhileTheLocalWidgetKeepsItsSource() throws {
        let reset = Date(timeIntervalSince1970: 1_790_003_600.4)
        let snapshot = UsageSnapshot(
            providerID: .codex,
            windows: [
                UsageWindow(
                    kind: .fiveHour, utilization: 84.95, resetSchedule: .scheduled(reset),
                    resetLabel: "Resets 2:15pm", resetTimeZoneIdentifier: "America/New_York"),
                UsageWindow(kind: .other("GPT-5.3-Codex-Spark 5h"), utilization: 10, resetsAt: reset),
            ],
            planLabel: "Pro", capturedAt: captured,
            freshness: .stale(.transient("Couldn’t reach Codex — HTTP 502 from /wham")))
        func project(_ context: WidgetProjectionContext) -> WidgetSnapshotEnvelope {
            WidgetSnapshotProjector.project(
                snapshots: [.codex: snapshot], providerOrder: [.codex], displayNames: [.codex: "Codex"],
                renewalDate: { _ in Date(timeIntervalSince1970: 1_800_000_000) }, widgetsEnabled: true,
                widgetProviderSelection: [.codex], showsCodexSparkCounters: false,
                generatedAt: captured, context: context)
        }
        let local = project(.localWidget)
        #expect(local.providers[0].windows[0].resetLabel == "Resets 2:15pm")
        // KTD6.2: the Mac widget export normalizes too: 15.1 and Low, never 15.049999….
        #expect(local.providers[0].windows[0].percentRemaining == 15.1)
        #expect(local.providers[0].windows[0].severity == .low)
        // Audit C1: the source's reset labels stay, but the status text is the phone's typed copy.
        #expect(local.providers[0].freshness == .stale(message: CompanionAttentionCopy.account(.retrying), needsAttention: false))
        #expect(local.providers[0].renewalDate != nil)

        let phone = project(.phoneSync(attention: [:]))
        #expect(phone.generatedAt == Date(timeIntervalSince1970: 1_790_000_000))
        let provider = try #require(phone.providers.first)
        #expect(provider.renewalDate == nil)
        #expect(provider.freshness == .stale(message: CompanionAttentionCopy.account(.retrying), needsAttention: false))
        let row = try #require(provider.windows.first)
        #expect(provider.windows.count == 1)
        #expect(row.resetLabel == nil && row.resetTimeZoneIdentifier == nil)
        #expect(row.resetSchedule == .scheduled(Date(timeIntervalSince1970: 1_790_003_600)))
        #expect(row.observedAt == Date(timeIntervalSince1970: 1_790_000_000))
        // 100 − 84.95 is the 15.05 tie, which rounds away from zero to 15.1: Low, not Critical.
        #expect(row.percentRemaining == 15.1 && row.severity == .low)
        #expect(row.utilization == 84.95)

        // A session overlay names the typed category; permanence still comes from the source.
        let overlaid = WidgetSnapshotProjector.project(
            snapshots: [.codex: snapshot], providerOrder: [.codex], displayNames: [:],
            renewalDate: { _ in nil }, widgetsEnabled: true, generatedAt: captured,
            context: .phoneSync(attention: [.codex: .finishingSignIn]))
        #expect(overlaid.providers[0].freshness
            == .stale(message: "Finishing sign-in on your Mac", needsAttention: false))
    }

    /// KTD9 / V13: case-insensitive duplicates take " · N" by stored order, skipping a
    /// literal the user already typed; empty labels fall back to a default name.
    @Test func titlesAreUniqueWithoutEmailsAndNeverCollideWithALiteral() {
        let accounts = [
            ProviderAccount(id: .primary, providerID: .claude, label: "Main", isBuiltIn: true),
            ProviderAccount(id: AccountID("a"), providerID: .claude, label: "Work"),
            ProviderAccount(id: AccountID("b"), providerID: .claude, label: " work "),
            ProviderAccount(id: AccountID("c"), providerID: .claude, label: "Work · 2"),
            ProviderAccount(id: AccountID("d"), providerID: .claude, label: "   "),
            ProviderAccount(id: AccountID("e"), providerID: .claude, label: "WORK"),
        ]
        let titles = CompanionPhoneProjection.titles(storedOrder: accounts, emails: [:], usesEmailAsName: false)
        #expect(titles[.primary] == "Main")
        #expect(titles[AccountID("a")] == "Work")
        #expect(titles[AccountID("b")] == "work · 3")
        #expect(titles[AccountID("c")] == "Work · 2")
        #expect(titles[AccountID("d")] == "Account")
        #expect(titles[AccountID("e")] == "WORK · 4")
    }

    /// KTD9 amended (Nov 2026): the phone title is the Mac's displayed name. With "Use email
    /// as account name" off, a captured email never becomes a title; on, an account with a
    /// captured email is titled with it (trimmed, as `DesktopAccountIdentity` does) and an
    /// account without one keeps its label. A label the user typed as an email is a label.
    @Test func titlesFollowTheMacsDisplayedNameWithAndWithoutEmailNames() {
        let accounts = [
            ProviderAccount(id: .primary, providerID: .codex, label: "Main", isBuiltIn: true),
            ProviderAccount(id: AccountID("a"), providerID: .codex, label: "Work"),
            ProviderAccount(id: AccountID("b"), providerID: .codex, label: "typed@example.com"),
            ProviderAccount(id: AccountID("c"), providerID: .codex, label: "  "),
            ProviderAccount(id: AccountID("d"), providerID: .codex, label: "Blank email"),
        ]
        let emails: [AccountID: String] = [
            .primary: "main@example.com", AccountID("a"): "  work@example.com ",
            AccountID("c"): "unlabeled@example.com", AccountID("d"): "   ",
        ]
        let off = CompanionPhoneProjection.titles(storedOrder: accounts, emails: emails, usesEmailAsName: false)
        #expect(off == [
            .primary: "Main", AccountID("a"): "Work", AccountID("b"): "typed@example.com",
            AccountID("c"): "Account", AccountID("d"): "Blank email",
        ])
        let on = CompanionPhoneProjection.titles(storedOrder: accounts, emails: emails, usesEmailAsName: true)
        #expect(on == [
            .primary: "main@example.com", AccountID("a"): "work@example.com",
            AccountID("b"): "typed@example.com", AccountID("c"): "unlabeled@example.com",
            AccountID("d"): "Blank email",
        ])
        // Every email title is exactly what the Mac's own rule shows.
        for account in accounts {
            let mac = DesktopAccountIdentity(
                title: account.label, email: emails[account.id], showsPersistentEmail: false,
                usesEmailAsName: true)
            if mac.isEmailTitle { #expect(on[account.id] == mac.title) }
        }
    }

    /// KTD9 amended: duplicate handling holds when titles are emails. Rows signed in to one
    /// login read "x", "x · 2"… in stored order, case-insensitively, and a generated suffix
    /// skips a label the user already typed.
    @Test func emailTitlesKeepTheDuplicateRules() {
        let accounts = [
            ProviderAccount(id: .primary, providerID: .claude, label: "Main", isBuiltIn: true),
            ProviderAccount(id: AccountID("a"), providerID: .claude, label: "Work"),
            ProviderAccount(id: AccountID("b"), providerID: .claude, label: "shared@example.com · 2"),
            ProviderAccount(id: AccountID("c"), providerID: .claude, label: "Studio"),
        ]
        let emails: [AccountID: String] = [
            .primary: "Shared@example.com", AccountID("a"): "shared@example.com",
            AccountID("c"): "shared@example.com",
        ]
        let titles = CompanionPhoneProjection.titles(storedOrder: accounts, emails: emails, usesEmailAsName: true)
        #expect(titles[.primary] == "Shared@example.com")
        #expect(titles[AccountID("a")] == "shared@example.com · 3")
        #expect(titles[AccountID("b")] == "shared@example.com · 2")
        #expect(titles[AccountID("c")] == "shared@example.com · 4")
    }

    /// KTD13: one store state through the Mac projector (the paired schema-3 phone export)
    /// and through v4 projection plus the resolver's `primaryProjection()`, for every
    /// demo variant, with the Mac's widget Spark switch both ways. Equal apart from
    /// `generatedAt` (which the shared publish makes equal too).
    @Test func v3AndTheV4PrimaryProjectionAgreeForEveryDemoVariant() async throws {
        var variants: [(String, @MainActor (Bool) async -> UsageStore)] = [("single", { await PhoneDemoStores.singleStore(widgetSpark: $0) })]
        for scenario in DemoFixture.MultiAccountScenario.allCases {
            variants.append((scenario.rawValue, { await PhoneDemoStores.store(scenario, widgetSpark: $0) }))
        }
        for (name, make) in variants {
            for widgetSpark in [false, true] {
                let store = await make(widgetSpark)
                var capture = store.companionCapture()
                capture.generation = 41
                #expect(capture.status == .enabled, "\(name)")
                let image = try CompanionPublishImage.fullImage(capture: capture, sourceID: F.macA, macAppVersion: "1.5 (40)")
                let resolution = CompanionSnapshotResolver.resolve(
                    CompanionResolverInput(
                        manifest: image.manifest, providerKeys: image.providers, v3: image.v3,
                        now: PhoneDemoStores.now.addingTimeInterval(5)))
                let content = try #require(resolution.snapshot.content, "\(name)")
                #expect(content.origin == .v4, "\(name)")
                for provider in content.providers {
                    #expect(provider.source == .v4(.manifestDigestMatched), "\(name) \(provider.id)")
                }
                let v3 = try #require(SyncedWidgetSnapshotCodec.decode(image.v3).envelope, "\(name)")
                let projection = try #require(resolution.snapshot.primaryProjection(), "\(name)")
                #expect(projection.generatedAt == v3.snapshot.generatedAt, "\(name)")
                #expect(projection.providers == v3.snapshot.providers, "\(name) spark=\(widgetSpark)")
                #expect(projection.apiSpendProviders == v3.snapshot.apiSpendProviders, "\(name)")
                #expect(projection.widgetProviderSelection == v3.snapshot.widgetProviderSelection, "\(name)")
                #expect(projection == v3.snapshot, "\(name) spark=\(widgetSpark)")
                // Every account the Mac tracks reaches the phone, in Make Main order (R2).
                for id in store.providerOrder {
                    #expect(
                        content.providers.first { $0.id == id.raw }?.accounts.compactMap(\.accountID)
                            == store.accounts(for: id).map(\.id.raw), "\(name) \(id)")
                }
            }
        }
    }

    /// V8 / KTD22: with "Use email as account name" off (the default), captured emails,
    /// credentials and config paths never encode anywhere in the publish.
    /// OpenCode plan U9: also over `six-providers`, so an OpenCode key is in the scan.
    @Test(arguments: [DemoFixture.MultiAccountScenario.duplicateLabels, .sixProviders])
    func encodedPhoneSyncCarriesNoEmailOrUpstreamIdentity(_ scenario: DemoFixture.MultiAccountScenario) async throws {
        let store = await PhoneDemoStores.store(scenario, widgetSpark: true)
        #expect(store.accounts(for: .claude).contains { store.snapshot(for: $0.key).accountEmail != nil })
        var capture = store.companionCapture()
        capture.generation = 3
        let image = try CompanionPublishImage.fullImage(capture: capture, sourceID: F.macA)
        if scenario == .sixProviders {
            #expect(capture.providers.map(\.providerID) == DemoFixture.registeredProviderOrder.map(\.raw))
            #expect(image.providers.keys.contains { $0.hasSuffix(ProviderID.opencode.raw) })
        }
        let encoded = ([image.manifest, image.v3] + Array(image.providers.values))
            .map { String(decoding: $0, as: UTF8.self) }.joined()
        for banned in [
            "@", "example.com", "/Users/", ".claude", ".codex", "CLAUDE_CONFIG_DIR", "CODEX_HOME",
            "GROK_HOME", "COPILOT_HOME", ".copilot", "Application Support", "accountUuid", "oauthAccount", "auth.json", "email",
            // KTD10/KTD19 (OpenCode plan): no XDG home, OpenCode path, workspace or Console URL.
            "XDG_", ".local/share/opencode", ".config/opencode", "Accounts/opencode", "wrk_", "usageURL",
            "/console/", "opencode.ai",
        ] {
            #expect(!encoded.contains(banned), "\(banned)")
        }
    }

    /// KTD9 amended (Nov 2026): with "Use email as account name" on, a captured email
    /// reaches the phone only as that account's title in its v4 provider key, exactly the
    /// name the Mac shows. It is never an account ID, never in the manifest or the schema-3
    /// key, and nothing upstream rides along with it.
    @Test func emailNamesReachThePhoneOnlyAsTitles() async throws {
        let store = await PhoneDemoStores.store(.duplicateLabels, widgetSpark: true, emailNames: true)
        let emails = Set(store.accounts(for: .claude).compactMap { store.snapshot(for: $0.key).accountEmail })
        #expect(emails.count == 4)
        var capture = store.companionCapture()
        capture.generation = 3
        let claude = try #require(capture.providers.first { $0.providerID == "claude" })
        let accounts = (claude.mainAccount.map { [$0] } ?? []) + claude.extraAccounts
        for account in store.accounts(for: .claude) {
            #expect(accounts.first { $0.id == account.id.raw }?.title == store.desktopAccountName(for: account))
        }
        #expect(Set(accounts.map(\.title)) == emails)
        #expect(accounts.allSatisfy { !$0.id.contains("@") })

        let image = try CompanionPublishImage.fullImage(capture: capture, sourceID: F.macA)
        for data in [image.manifest, image.v3] {
            #expect(!String(decoding: data, as: UTF8.self).contains("@"))
        }
        // Strip every title field; nothing email-like may remain in any provider key.
        let providerJSON = Array(image.providers.values).map { String(decoding: $0, as: UTF8.self) }.joined()
        var remainder = providerJSON
        for title in accounts.map(\.title) {
            let field = "\"t\":\"\(title)\""
            #expect(providerJSON.contains(field), "\(title)")
            remainder = remainder.replacingOccurrences(of: field, with: "")
        }
        for banned in [
            "@", "example.com", "/Users/", ".claude", "CLAUDE_CONFIG_DIR", "accountUuid", "oauthAccount",
            "auth.json", "email",
        ] {
            #expect(!remainder.contains(banned), "\(banned)")
        }
    }
}

// MARK: - OpenCode on the phone and widgets (OpenCode plan U8: KTD6, KTD7, KTD16, KTD19)

/// Hand-made OpenCode snapshots shaped the way the provider (U3) builds them: KTD6's window
/// kinds, a limited window as 100% used, and KTD7's no-Go reading (`.live`, one Monthly
/// `.unavailable(since: monthStart)` row, `planStatus == .noActivePlan`).
enum OpenCodePhoneFixture {
    static let captured = Date(timeIntervalSince1970: 1_790_000_000)
    static let monthStart = captured.addingTimeInterval(-11 * 86_400)
    static let monthly = WindowKind.billingPeriod(label: "Monthly", duration: 2_592_000)
    static let fiveHourReset = captured.addingTimeInterval(3 * 3_600)
    static let weeklyReset = captured.addingTimeInterval(3 * 86_400)
    static let monthlyReset = captured.addingTimeInterval(20 * 86_400)

    static func go(monthlyUsed: Double = 62) -> UsageSnapshot {
        UsageSnapshot(
            providerID: .opencode,
            windows: [
                UsageWindow(kind: .fiveHour, utilization: 29, resetsAt: fiveHourReset),
                UsageWindow(kind: .weekly, utilization: 47, resetsAt: weeklyReset),
                UsageWindow(kind: monthly, utilization: monthlyUsed, resetsAt: monthlyReset),
            ],
            planLabel: nil, capturedAt: captured, freshness: .live)
    }

    /// AE1's limited monthly window, as U3 maps it: 100% used whatever the reported percent.
    static func limited() -> UsageSnapshot { go(monthlyUsed: 100) }

    static func noGo() -> UsageSnapshot {
        UsageSnapshot(
            providerID: .opencode,
            windows: [
                UsageWindow(
                    kind: monthly, utilization: 0, resetSchedule: .unresolved(.absent),
                    freshness: .unavailable(since: monthStart))
            ],
            planLabel: nil, capturedAt: captured, freshness: .live, planStatus: .noActivePlan)
    }

    static func project(
        _ snapshot: UsageSnapshot, context: WidgetProjectionContext = .phoneSync(attention: [:])
    ) -> WidgetSnapshotEnvelope {
        WidgetSnapshotProjector.project(
            snapshots: [.opencode: snapshot], providerOrder: [.opencode],
            displayNames: [.opencode: "OpenCode"], renewalDate: { _ in nil }, widgetsEnabled: true,
            generatedAt: captured, context: context)
    }

    /// One publish as the Mac makes it: the v3 key, the v4 provider key and its manifest,
    /// resolved by the phone's resolver.
    static func publish(_ snapshot: UsageSnapshot) throws -> (v3: WidgetSnapshotEnvelope, v4: Data, resolved: CompanionResolution) {
        let F = CompanionFixtures.self
        let v3 = project(snapshot)
        let main = try #require(CompanionPhoneProjection.account(
            id: .primary, title: "Personal", snapshot: snapshot, attention: nil))
        let payload = F.payload("opencode", generation: 3, main: main)
        let bytes = F.bytes(payload)
        let manifest = F.manifest(
            generation: 5, order: ["opencode"], entries: ["opencode": F.entry(bytes, generation: 3)])
        let wrapped = SyncedWidgetSnapshotEnvelope(
            publishedAt: captured, sourceID: "Mac", sourcePlatform: .macOS, snapshot: v3,
            companionSourceID: F.macA, companionGeneration: 5)
        let resolved = CompanionSnapshotResolver.resolve(
            CompanionResolverInput(
                manifest: F.bytes(manifest), providerKeys: ["opencode": bytes], v3: F.v3Bytes(wrapped),
                now: captured.addingTimeInterval(60)))
        return (v3, bytes, resolved)
    }
}

@Suite
struct OpenCodePhoneProjectionTests {
    typealias O = OpenCodePhoneFixture

    /// KTD6: monthly reaches every widget as `.other("Monthly")` with its 30-day duration,
    /// and the weekly window is the widgets' primary.
    @Test func monthlyProjectsAsOtherWithItsDurationAndWeeklyIsPrimary() throws {
        for context in [WidgetProjectionContext.localWidget, .phoneSync(attention: [:])] {
            let provider = try #require(O.project(O.go(), context: context).providers.first)
            #expect(provider.windows.map(\.kind) == [.fiveHour, .weekly, .other("Monthly")])
            #expect(provider.windows.map(\.label) == ["5h", "Weekly", "Monthly"])
            #expect(provider.windows.map(\.billingPeriodDuration) == [nil, nil, 2_592_000])
            #expect(provider.windows.map(\.displayPercentRemaining) == [71, 53, 38])
            let recipe = WidgetStyleProviderRecipe(summary: provider)
            #expect(recipe.primary?.kind == .weekly)
            #expect(recipe.secondary.map(\.kind) == [.fiveHour, .other("Monthly")])
        }
    }

    /// KTD16/KTD21: a limited window reaches the phone as 100% used with its reset. No flag,
    /// no sentence and no new field: its encoded row has exactly the keys of an unlimited one.
    @Test func aLimitedWindowReachesThePhoneAsFullyUsedWithItsResetAndNoNewField() throws {
        let limited = try O.publish(O.limited())
        let v3Monthly = try #require(limited.v3.providers.first?.windows.last)
        #expect(v3Monthly.percentRemaining == 0 && v3Monthly.utilization == 100)
        #expect(v3Monthly.resetSchedule == .scheduled(O.monthlyReset))
        #expect(v3Monthly.severity == .critical && v3Monthly.freshness == .live)

        let account = try #require(limited.resolved.snapshot.content?.providers.first?.mainAccount)
        let phoneMonthly = try #require(account.windows.last?.summary)
        #expect(phoneMonthly.percentRemaining == 0 && phoneMonthly.resetSchedule == .scheduled(O.monthlyReset))
        #expect(account.freshness == .live)
        #expect(CompanionCardPresentation.body(for: account, title: "OpenCode") == .meters(dimmed: false))

        func rowKeys(_ data: Data) throws -> [Set<String>] {
            let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let main = try #require(json["a"] as? [String: Any])
            let windows = try #require(main["w"] as? [[String: Any]])
            return windows.map { Set($0.keys) }
        }
        let open = try O.publish(O.go())
        #expect(try rowKeys(limited.v4) == rowKeys(open.v4))
        let v3Text = String(decoding: try CompanionSyncCodec.encode(limited.v3), as: UTF8.self)
        #expect(!v3Text.lowercased().contains("limit"))
        #expect(!String(decoding: limited.v4, as: UTF8.self).lowercased().contains("limit"))

        // Home and Lock Screen draw it as an empty, critical window with its refill time.
        let lock = LockScreenWidgetRecipe(
            style: .tightestFirst, family: .rectangle, providerChoice: .opencode,
            state: .content(limited.v3), now: O.captured)
        let slot = try #require(lock.slots.first)
        #expect(slot.primary.window?.kind == .other("Monthly"))
        #expect(slot.primary.state == .critical && slot.primary.numberText == "0%")
        #expect(slot.primary.refillText == "Resets in 20d")
    }

    /// KTD16: a no-Go account carries plan name "No Go plan" in both formats, with no
    /// schema change; its one row keeps the unavailable treatment everywhere.
    @Test func aNoGoAccountReadsNoGoPlanOnThePhoneAndUnavailableOnWidgets() throws {
        let published = try O.publish(O.noGo())
        let v3 = try #require(published.v3.providers.first)
        #expect(v3.planLabel == "No Go plan")
        #expect(v3.freshness == .live)
        #expect(v3.windows.map(\.freshness) == [.unavailable(since: O.monthStart)])

        let content = try #require(published.resolved.snapshot.content)
        #expect(content.origin == .v4)
        let account = try #require(content.providers.first?.mainAccount)
        #expect(account.planName == "No Go plan")
        #expect(PlanLabelPresentation.displayName(account.planName, provider: .opencode) == "No Go plan")
        #expect(CompanionCardPresentation.body(for: account, title: "OpenCode") == .meters(dimmed: false))
        #expect(account.windows.map(\.summary.freshness) == [.unavailable(since: O.monthStart)])
        #expect(account.windows.allSatisfy { !$0.summary.hasDisplayValue })
        // KTD13: the phone's widget projection of v4 agrees with the v3 key exactly.
        #expect(published.resolved.snapshot.primaryProjection()?.providers == published.v3.providers)

        // The Mac's own widget export carries the same name, so its widgets match the phone's.
        #expect(O.project(O.noGo(), context: .localWidget).providers.first?.planLabel == "No Go plan")

        let home = WidgetStyleProviderRecipe(summary: v3)
        #expect(home.primary?.freshness.isUnavailable == true)
        #expect(!home.hasDisplayValue)
        for family in LockScreenWidgetFamily.allCases {
            let lock = LockScreenWidgetRecipe(
                style: .liquidLevel, family: family, providerChoice: .opencode,
                state: .content(published.v3), now: O.captured)
            #expect(lock.slots.first?.primary.state == .unavailable)
            #expect(lock.slots.first?.primary.numberText == "—")
        }
    }

    /// The plan status names a plan only for OpenCode; every other provider keeps its label.
    @Test func planStatusRenamesThePlanOnlyForOpenCode() {
        #expect(UsageSnapshot.PlanStatus.noActivePlan.syncedPlanName(for: .opencode) == "No Go plan")
        for provider in [ProviderID.claude, .codex, .grok, .cursor, .copilot] {
            #expect(UsageSnapshot.PlanStatus.noActivePlan.syncedPlanName(for: provider) == nil)
        }
        #expect(O.go().exportedPlanLabel == nil)
        #expect(O.noGo().exportedPlanLabel == "No Go plan")
        #expect(O.noGo().markedStale(.providerSetup(.opencodeTransientCapture)).exportedPlanLabel == "No Go plan")
        #expect(O.noGo().markedStale(.providerSetup(.opencodeFormatChanged)).exportedPlanLabel == "No Go plan")
    }

    /// A permanent failure says nothing about the plan any more (the home may be signed out or
    /// another login), so the phone and widgets stop printing "No Go plan".
    @Test func aPermanentFailureStopsExportingTheNoGoPlanName() {
        let permanent: [ProviderSetupOutcome] = [
            .opencodeSignedOut, .opencodeSignInExpired, .opencodeCLIMissing, .opencodeUpdateRequired,
            .opencodeConsoleSignInRequired,
        ]
        for outcome in permanent {
            #expect(O.noGo().markedStale(.providerSetup(outcome)).exportedPlanLabel == nil, "\(outcome)")
        }
    }

    /// KTD19: no workspace ID or name, Console URL, XDG variable or OpenCode path reaches
    /// the phone. The snapshot has no field for them, so the publish cannot carry them.
    @Test func thePhonePayloadNeverCarriesAWorkspaceConsoleURLOrXDGPath() throws {
        var encoded = ""
        for snapshot in [O.go(), O.limited(), O.noGo()] {
            let published = try O.publish(snapshot)
            encoded += String(decoding: published.v4, as: UTF8.self)
            encoded += String(decoding: try CompanionSyncCodec.encode(published.v3), as: UTF8.self)
        }
        for banned in [
            "wrk_", "Workspace", "workspace", "usageURL", "console", "Console", "opencode.ai", "127.0.0.1",
            "XDG_", ".local/share/opencode", ".config/opencode", "Accounts/opencode", "/Users/", "@",
            "budgets", "auth.json",
        ] {
            #expect(!encoded.contains(banned), "\(banned)")
        }
    }
}
