import Foundation
import Testing
@testable import HeadroomCore

@Suite("Direct Sync Contract, Host Classification, Pairing URL & Scoped Cache")
struct DirectSyncContractTests {

    // MARK: - Tailscale & IPv4/IPv6 Host Classification

    @Test("IPv4 CGNAT, RFC1918, loopback, and public classification")
    func ipv4Classification() {
        #expect(TailscaleHostClassification.classifyPeer("127.0.0.1") == .loopback)
        #expect(TailscaleHostClassification.classifyPeer("127.12.34.56") == .loopback)
        #expect(TailscaleHostClassification.classifyPeer("100.64.0.1") == .tailscaleIPv4)
        #expect(TailscaleHostClassification.classifyPeer("100.127.255.254") == .tailscaleIPv4)
        #expect(TailscaleHostClassification.classifyPeer("10.0.0.5") == .lanPrivateIPv4)
        #expect(TailscaleHostClassification.classifyPeer("172.16.0.1") == .lanPrivateIPv4)
        #expect(TailscaleHostClassification.classifyPeer("172.31.255.254") == .lanPrivateIPv4)
        #expect(TailscaleHostClassification.classifyPeer("192.168.1.42") == .lanPrivateIPv4)

        // Public / out-of-range
        #expect(TailscaleHostClassification.classifyPeer("8.8.8.8") == .publicOrUnknown)
        #expect(TailscaleHostClassification.classifyPeer("100.63.255.255") == .publicOrUnknown)
        #expect(TailscaleHostClassification.classifyPeer("100.128.0.0") == .publicOrUnknown)
        #expect(TailscaleHostClassification.classifyPeer("172.15.255.255") == .publicOrUnknown)
        #expect(TailscaleHostClassification.classifyPeer("172.32.0.1") == .publicOrUnknown)
        #expect(TailscaleHostClassification.classifyPeer("192.169.0.1") == .publicOrUnknown)
        #expect(TailscaleHostClassification.classifyPeer("010.0.0.1") == .publicOrUnknown)
    }

    @Test("IPv6 loopback, Tailscale, ULA, link-local, IPv4-mapped, and global unicast")
    func ipv6Classification() {
        #expect(TailscaleHostClassification.classifyPeer("::1") == .loopback)
        #expect(TailscaleHostClassification.classifyPeer("[::1]") == .loopback)
        #expect(TailscaleHostClassification.classifyPeer("fd7a:115c:a1e0::1") == .tailscaleIPv6)
        #expect(TailscaleHostClassification.classifyPeer("fd7a:115c:a1e0:ab12:4843:cd96:6258:b240%utun4") == .tailscaleIPv6)
        #expect(TailscaleHostClassification.classifyPeer("fc00::1") == .lanUniqueLocalIPv6)
        #expect(TailscaleHostClassification.classifyPeer("fd12:3456:789a::1") == .lanUniqueLocalIPv6)
        #expect(TailscaleHostClassification.classifyPeer("fe80::1%en0") == .linkLocalIPv6)
        #expect(TailscaleHostClassification.classifyPeer("::ffff:127.0.0.1") == .loopback)
        #expect(TailscaleHostClassification.classifyPeer("::ffff:100.72.14.9") == .tailscaleIPv4)
        #expect(TailscaleHostClassification.classifyPeer("::ffff:192.168.1.9") == .lanPrivateIPv4)
        #expect(TailscaleHostClassification.classifyPeer("::ffff:8.8.8.8") == .publicOrUnknown)
        #expect(TailscaleHostClassification.classifyPeer("2606:4700:4700::1111") == .publicOrUnknown)
        #expect(TailscaleHostClassification.classifyPeer("2001:db8::1") == .publicOrUnknown)
    }

    @Test("Peer policy rejects CGNAT on non-Tailscale interface and gates LAN on allowLAN")
    func peerPolicyGating() {
        // CGNAT on en0 must NOT be trusted as Tailscale (P1-2)
        #expect(!TailscaleHostClassification.isPeerAllowed(
            "100.72.14.9", interfaceName: "en0", tailscaleInterfaceNames: ["utun4"], allowLAN: false))
        #expect(TailscaleHostClassification.isPeerAllowed(
            "100.72.14.9", interfaceName: "utun4", tailscaleInterfaceNames: ["utun4"], allowLAN: false))
        #expect(TailscaleHostClassification.isPeerAllowed(
            "100.72.14.9", interfaceName: "tailscale0", tailscaleInterfaceNames: [], allowLAN: false))

        // LAN rejected when allowLAN is false, allowed when true (P1-1)
        #expect(!TailscaleHostClassification.isPeerAllowed("192.168.1.20", allowLAN: false))
        #expect(TailscaleHostClassification.isPeerAllowed("192.168.1.20", allowLAN: true))
        #expect(!TailscaleHostClassification.isPeerAllowed("fe80::1%en0", allowLAN: false))
        #expect(TailscaleHostClassification.isPeerAllowed("fe80::1%en0", allowLAN: true))

        // Loopback & Tailscale IPv6 allowed regardless of allowLAN; public always rejected
        #expect(TailscaleHostClassification.isPeerAllowed("127.0.0.1", allowLAN: false))
        #expect(TailscaleHostClassification.isPeerAllowed("::1", allowLAN: false))
        #expect(TailscaleHostClassification.isPeerAllowed("fd7a:115c:a1e0::1", allowLAN: false))
        #expect(!TailscaleHostClassification.isPeerAllowed("8.8.8.8", allowLAN: true))
        #expect(!TailscaleHostClassification.isPeerAllowed("2606:4700:4700::1111", allowLAN: true))
    }

    @Test("Tailscale interface detection checks IPv6 prefix on utun and name+IPv4 on tailscale*")
    func tailscaleInterfaceDetection() {
        #expect(TailscaleHostClassification.isTailscaleInterface(name: "utun4", addresses: ["100.72.14.9", "fd7a:115c:a1e0::ab12"]))
        #expect(!TailscaleHostClassification.isTailscaleInterface(name: "utun4", addresses: ["100.72.14.9"]))
        #expect(TailscaleHostClassification.isTailscaleInterface(name: "tailscale0", addresses: ["100.72.14.9"]))
        #expect(!TailscaleHostClassification.isTailscaleInterface(name: "tailscale0", addresses: ["fe80::1"]))
    }

    // MARK: - Pairing URL & Code Helpers

    @Test("Pairing URL builds fragment token and parses MagicDNS, IPv4, IPv6, and deep links")
    func pairingURLRoundTrip() throws {
        let code = "ABCD-EFGH-JKLM"
        let magicURL = DirectSyncPairingURL.buildPairingURL(host: "macbook.tail99.ts.net", code: code)
        #expect(magicURL == "https://macbook.tail99.ts.net#token=ABCD-EFGH-JKLM")
        let parsedMagic = DirectSyncPairingURL.parse(magicURL)
        #expect(parsedMagic.host == "https://macbook.tail99.ts.net")
        #expect(parsedMagic.code == code)

        let ipURL = DirectSyncPairingURL.buildPairingURL(host: "100.72.14.9:48712", code: code)
        #expect(ipURL == "http://100.72.14.9:48712#token=ABCD-EFGH-JKLM")
        let parsedIP = DirectSyncPairingURL.parse(ipURL)
        #expect(parsedIP.host == "http://100.72.14.9:48712")
        #expect(parsedIP.code == code)

        let deepLink = DirectSyncPairingURL.buildAppDeepLink(pairingURL: magicURL)
        #expect(deepLink.hasPrefix("headroom://pair?pairingUrl="))
        let extracted = try DirectSyncPairingURL.extractPairingURL(fromQRPayload: deepLink)
        #expect(extracted == magicURL)
        let parsedDeepLink = DirectSyncPairingURL.parse(deepLink)
        #expect(parsedDeepLink.host == "https://macbook.tail99.ts.net")
        #expect(parsedDeepLink.code == code)

        // Legacy query token still parses cleanly
        let parsedQuery = DirectSyncPairingURL.parse("http://192.168.1.5:48712/?token=WXYZ9876")
        #expect(parsedQuery.host == "http://192.168.1.5:48712")
        #expect(parsedQuery.code == "WXYZ9876")

        // Empty QR payload throws
        #expect(throws: DirectSyncPairingURL.QRPayloadError.empty) {
            _ = try DirectSyncPairingURL.extractPairingURL(fromQRPayload: "   ")
        }
    }

    @Test("Code formatting and normalization strips punctuation and uppercases")
    func codeNormalization() {
        #expect(DirectSyncPairingURL.normalizeCode("abcd-efgh jklm") == "ABCDEFGHJKLM")
        #expect(DirectSyncPairingURL.formatCodeForDisplay("abcdefghjklm") == "ABCD-EFGH-JKLM")
    }

    // MARK: - Scoped Cache & Dual-Transport Priority (P0-3, P0-4, P1-10)

    @Test("DirectSyncSnapshotStore ingests level-0 bundle through CompanionSnapshotCache even without iCloud")
    func directSyncStoreIngestsAndResolvesWithoutICloud() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let sourceID = UUID().uuidString.lowercased()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("direct-sync-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let defaults = UserDefaults.makeEphemeral()
        let profileStore = DirectSyncProfileStore(defaults: defaults)
        profileStore.save(DirectSyncPairedProfile(
            sourceID: sourceID,
            deviceID: "phone-1",
            serverName: "MacBook Pro",
            endpoints: [DirectSyncEndpoint(kind: .tailscaleHTTPS, baseURL: "https://mac.tail99.ts.net")]))

        let storage = CompanionDirectoryCacheStorage(directory: tempDir)
        let cache = CompanionSnapshotCache(
            storage: storage,
            coordinator: ImmediateTestCacheCoordinator(),
            scope: DirectSyncAccountScope(profileStore: profileStore))
        let directStore = DirectSyncSnapshotStore(
            cache: cache,
            profileStore: profileStore,
            receiptDirectory: tempDir,
            now: { now })

        let bundle = try makeSampleBundle(sourceID: sourceID, generation: 5, now: now)
        let ingested = try #require(directStore.ingest(bundle))
        let content = try #require(ingested.content)
        #expect(content.origin == .v4)
        #expect(content.sourceID == sourceID)
        #expect(content.generation == 5)
        #expect(content.providers.count == 1)
        #expect(content.providers[0].accounts.count == 2)

        // Combining with an unavailable iCloud source serves Direct Sync instead of .accountScopeUnavailable (P0-3)
        let icloudUnavailable = CompanionPhoneSnapshotSource(load: {
            CompanionResolvedSnapshot(state: .accountScopeUnavailable)
        })
        let combined = CompanionPhoneSnapshotSource.combining(direct: directStore, icloud: icloudUnavailable)
        let loaded = combined.load()
        #expect(loaded.content?.generation == 5)
        #expect(loaded.content?.providers.first?.accounts.count == 2)

        // Clearing wipes cache and profile so unpairing never leaves stale data (P1-10)
        directStore.clearAll()
        #expect(!directStore.isPaired)
        #expect(directStore.loadCached() == nil)
        #expect(combined.load().state == .accountScopeUnavailable)
    }

    @Test("Dual-transport selection picks higher generation on same sourceID and paired Mac on different sourceID")
    func dualTransportSelectionRules() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let macA = UUID().uuidString.lowercased()
        let macB = UUID().uuidString.lowercased()

        let directGen5 = try resolveBundle(makeSampleBundle(sourceID: macA, generation: 5, now: now), now: now)
        let icloudGen8SameMac = try resolveBundle(makeSampleBundle(sourceID: macA, generation: 8, now: now), now: now)
        let icloudGen12OtherMac = try resolveBundle(makeSampleBundle(sourceID: macB, generation: 12, now: now), now: now)

        // Same Mac: higher iCloud generation wins
        let pickedSame = CompanionPhoneSnapshotSource.selectSnapshot(
            pairedSourceID: macA, direct: directGen5, icloud: icloudGen8SameMac)
        #expect(pickedSame.content?.generation == 8)

        // Different Mac: explicitly paired Mac wins even with lower generation
        let pickedDifferent = CompanionPhoneSnapshotSource.selectSnapshot(
            pairedSourceID: macA, direct: directGen5, icloud: icloudGen12OtherMac)
        #expect(pickedDifferent.content?.sourceID == macA)
        #expect(pickedDifferent.content?.generation == 5)
    }

    @Test("orderedCandidateEndpoints always prefers Tailscale routes over a previously used LAN IP")
    func tailscaleRoutesStayAheadOfSavedLAN() {
        let profile = DirectSyncPairedProfile(
            sourceID: UUID().uuidString.lowercased(),
            deviceID: "iphone-1",
            serverName: "Mac",
            endpoints: [
                DirectSyncEndpoint(kind: .lanIP, baseURL: "http://192.168.1.20:48712"),
                DirectSyncEndpoint(kind: .tailscaleIP, baseURL: "http://100.72.14.9:48712"),
                DirectSyncEndpoint(kind: .tailscaleHTTPS, baseURL: "https://mac.tail99.ts.net"),
            ],
            preferredEndpointURL: "http://192.168.1.20:48712")
        #expect(profile.orderedCandidateEndpoints.map(\.kind) == [.tailscaleHTTPS, .tailscaleIP, .lanIP])
    }

    // MARK: - Fixtures

    private struct ImmediateTestCacheCoordinator: CompanionCacheCoordinating {
        func coordinate<T>(_ work: () -> T) -> T? { work() }
    }

    private func makeSampleBundle(sourceID: String, generation: Int64, now: Date) throws -> DirectSyncSnapshotBundle {
        let stamp = try #require(CompanionWireDate(date: now))
        let deadline = try #require(CompanionWireDate(date: now.addingTimeInterval(3600)))
        let w5h = try CompanionSlimWindow(
            kind: .fiveHour, percentRemaining: 42, resetKind: .scheduled, resetDeadline: deadline)
        let wWeekly = try CompanionSlimWindow(
            kind: .weekly, percentRemaining: 78, resetKind: .scheduled, resetDeadline: deadline)
        let mainAccount = try CompanionAccountSummary(
            id: "main", title: "Personal", planName: "Max", freshness: .live,
            capturedAt: stamp, windows: [w5h, wWeekly])
        let extraAccount = try CompanionAccountSummary(
            id: "work", title: "Work", planName: "Pro", freshness: .live,
            capturedAt: stamp, windows: [wWeekly])
        let providerPayload = try CompanionProviderPayload(
            sourceID: sourceID, providerID: "claude", payloadGeneration: generation,
            mode: .subscription, mainAccount: mainAccount, accounts: [extraAccount])
        let providerBytes = try CompanionSyncCodec.encode(providerPayload)
        let entry = try CompanionPublishImage.entry(for: providerBytes, generation: generation, interval: 300)
        let active = try CompanionActiveManifest(
            sourceID: sourceID, generation: generation, generatedAt: stamp,
            macAppVersion: "1.8.5 (52)", providerOrder: ["claude"],
            providers: ["claude": entry], spendOrder: [], chosenIntervalSeconds: 300,
            dropLadderLevel: 0)
        let manifestBytes = try CompanionSyncCodec.encode(CompanionManifest.active(active))
        return DirectSyncSnapshotBundle(
            sourceID: sourceID,
            serverName: "MacBook Pro",
            generation: generation,
            generatedAt: stamp,
            manifestData: manifestBytes,
            providerPayloads: ["claude": providerBytes],
            advertisedEndpoints: [
                DirectSyncEndpoint(kind: .tailscaleHTTPS, baseURL: "https://mac.tail99.ts.net")
            ])
    }

    private func resolveBundle(_ bundle: DirectSyncSnapshotBundle, now: Date) throws -> CompanionResolvedSnapshot {
        CompanionSnapshotResolver.resolve(
            CompanionResolverInput(
                manifest: bundle.manifestData,
                providerKeys: bundle.providerPayloads,
                v3: nil,
                cache: .empty,
                now: now)
        ).snapshot
    }
}
