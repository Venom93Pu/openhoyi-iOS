import Foundation
import HoyiData
import Testing
@testable import HoyiNetwork

@Suite("ShotCameraProtocol & Pairing")
struct ShotCameraProtocolTests {
    @Test("LanServiceKind.shotCamera ports, Bonjour type, prefix, and SyncSigner header alignment")
    func testProtocolConstantsAndHeaders() {
        #expect(LanServiceKind.shotCamera.serviceType == "_openhoyi-cam._tcp")
        #expect(LanServiceKind.shotCamera.serviceNamePrefix == "OpenHOYI-Cam-")
        #expect(LanServiceKind.shotCamera.defaultPort(for: .live) == 19735)
        #expect(LanServiceKind.shotCamera.defaultPort(for: .mock) == 19736)

        let liveId = LanWireIdentity.forMode(.live, deviceClass: .iPhone)
        let mockId = LanWireIdentity.forMode(.mock, deviceClass: .iPhone)
        #expect(liveId.defaultPort(for: .shotCamera) == 19735)
        #expect(mockId.defaultPort(for: .shotCamera) == 19736)

        #expect(ShotCameraProtocol.headerClientId == SyncProtocol.headerClientId)
        #expect(ShotCameraProtocol.headerTimestampMs == SyncProtocol.headerTimestampMs)
        #expect(ShotCameraProtocol.headerNonce == SyncProtocol.headerNonce)
        #expect(ShotCameraProtocol.headerSignature == SyncProtocol.headerSignature)
        #expect(ShotCameraProtocol.headerCameraProtocol == "X-Camera-Protocol")
        #expect(ShotCameraProtocol.errCompanionInactive == "COMPANION_INACTIVE")
        #expect(ShotCameraProtocol.maxDownloadChunkBytes == 1_500_000)
        #expect(ShotCameraProtocol.defaultMaxDurationSeconds == 180)
        #expect(ShotCameraProtocol.calibratedMaxRttMs == 250)
    }

    @Test("Private LAN IP allowlist blocks public IPs/hostnames and allows RFC1918/link-local/127.0.0.1")
    func testPrivateLanAddressPolicy() {
        // Allowed RFC1918, link-local, and loopback 127.0.0.1
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("192.168.1.50") == true)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("10.0.0.12") == true)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("172.16.0.1") == true)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("172.20.10.4") == true)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("172.31.255.254") == true)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("169.254.12.34") == true)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("127.0.0.1") == true)

        // Rejected public IPs, out-of-range subnets, non-127.0.0.1 loopback, octal tricks, and hostnames
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("8.8.8.8") == false)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("1.1.1.1") == false)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("172.15.0.1") == false)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("172.32.0.1") == false)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("127.0.0.2") == false)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("0.0.0.0") == false)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("010.0.0.1") == false)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("example.com") == false)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("localhost") == false)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("::1") == false)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("192.168.1.1/evil") == false)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("") == false)
    }

    @Test("QR codec round-trips openhoyi://cam-pair URI, handles CJK names, and rejects invalid schemes")
    func testPairingQRCodecRoundTrip() {
        let payload = ShotCameraPairingQRPayload(
            version: 1,
            serverId: "cam-srv-1",
            host: "192.168.1.25",
            port: 19735,
            pin: "482910",
            deviceName: "My iPhone"
        )
        let uri = ShotCameraPairingQRCodec.encode(payload)
        #expect(uri.hasPrefix("openhoyi://cam-pair?"))
        #expect(ShotCameraPairingQRCodec.decode(uri) == payload)
        #expect(payload.isAllowedLanTarget == true)
        #expect(LanEcosystemCoordinator.isLanPairingDeepLink(rawURL: uri) == true)
        #expect(LanEcosystemCoordinator.isLanPairingDeepLink(URL(string: uri)!) == true)

        // CJK display name & build metadata round-trip
        let cjkPayload = ShotCameraPairingQRPayload(
            version: 1,
            serverId: "ohcam-srv-1234abcd",
            host: "10.0.1.9",
            port: 19735,
            pin: "009988",
            deviceName: "吧台 iPhone 镜头",
            serverAppId: LanWireIdentity.liveServerAppId,
            serverBuildType: LanWireIdentity.liveServerBuildType
        )
        let cjkURI = ShotCameraPairingQRCodec.encode(cjkPayload)
        #expect(ShotCameraPairingQRCodec.decode(cjkURI) == cjkPayload)

        // Invalid schemes & malformed payloads rejected
        #expect(ShotCameraPairingQRCodec.decode("https://evil.example/cam-pair?v=1&host=192.168.1.2&port=19735&sid=s1") == nil)
        #expect(ShotCameraPairingQRCodec.decode("openhoyi://sync-pair?v=1&host=192.168.1.2&port=19731&sid=s1") == nil)
        #expect(ShotCameraPairingQRCodec.decode("openhoyi://cam-pair?v=1&host=192.168.1.2&port=0&sid=s1") == nil)
        #expect(ShotCameraPairingQRCodec.decode("openhoyi://cam-pair?v=1&host=&port=19735&sid=s1") == nil)
        #expect(ShotCameraPairingQRCodec.decode("openhoyi://cam-pair?v=1&host=192.168.1.2&port=19735&sid=") == nil)
    }

    @Test("Bonjour TXT parser enforces bt release/mock cross-sandbox filtering and self-exclusion")
    func testBonjourTxtCrossSandboxFiltering() {
        let mockTxt: [String: String] = [
            "v": "1",
            "sid": "srv-mock",
            "app": LanWireIdentity.mockServerAppId,
            "bt": "mock",
            "dn": "Mock Cam",
            "kind": "iphone_companion",
            "mode": "clip",
        ]
        #expect(ShotCameraPeerBrowser.parseHost(
            serviceName: "OpenHOYI-Cam-Mock",
            txt: mockTxt,
            expectedBuildType: "release",
            excludeServerId: nil
        ) == nil)

        let parsedMock = ShotCameraPeerBrowser.parseHost(
            serviceName: "OpenHOYI-Cam-Mock",
            txt: mockTxt,
            expectedBuildType: "mock",
            excludeServerId: nil
        )
        #expect(parsedMock?.serverId == "srv-mock")
        #expect(parsedMock?.kind == .iphoneCompanion)
        #expect(parsedMock?.mode == .clip)
        #expect(parsedMock?.deviceName == "Mock Cam")

        // Self-exclusion
        #expect(ShotCameraPeerBrowser.parseHost(
            serviceName: "OpenHOYI-Cam-Mock",
            txt: mockTxt,
            expectedBuildType: "mock",
            excludeServerId: "srv-mock"
        ) == nil)

        // Open ESP32 camera without `bt` is allowed in `release`, strictly blocked in `mock`
        let openCamTxt: [String: String] = [
            "v": "1",
            "sid": "esp32-cam-01",
            "dn": "ESP32 Bottomless",
            "kind": "open_camera",
            "mode": "snapshot_bridge",
        ]
        #expect(ShotCameraPeerBrowser.parseHost(
            serviceName: "ESP32-Cam",
            txt: openCamTxt,
            expectedBuildType: "mock",
            excludeServerId: nil
        ) == nil)
        let parsedOpen = ShotCameraPeerBrowser.parseHost(
            serviceName: "ESP32-Cam",
            txt: openCamTxt,
            expectedBuildType: "release",
            excludeServerId: nil
        )
        #expect(parsedOpen?.serverId == "esp32-cam-01")
        #expect(parsedOpen?.kind == .openCamera)
        #expect(parsedOpen?.mode == .snapshotBridge)

        // BonjourServiceAdvertiser TXT includes kind & mode for shotCamera
        let camConfig = BonjourServiceConfig(
            serviceKind: .shotCamera,
            protocolVersion: ShotCameraProtocol.protocolVersion,
            serverId: "ohcam-srv-aabbcc112233",
            wireIdentity: LanWireIdentity.forMode(.live, deviceClass: .iPhone, customAlias: "吧台镜头"),
            extraTXT: [
                ShotCameraProtocol.txtKind: ShotCameraDeviceKind.iphoneCompanion.rawValue,
                ShotCameraProtocol.txtMode: ShotCameraCaptureMode.clip.rawValue,
            ]
        )
        #expect(camConfig.serviceType == "_openhoyi-cam._tcp")
        #expect(camConfig.serviceName == "OpenHOYI-Cam-112233")
        let builtTXT = BonjourServiceAdvertiser.buildTXTDictionary(config: camConfig)
        #expect(builtTXT["v"] == "1")
        #expect(builtTXT["sid"] == "ohcam-srv-aabbcc112233")
        #expect(builtTXT["app"] == LanWireIdentity.liveServerAppId)
        #expect(builtTXT["bt"] == "release")
        #expect(builtTXT["kind"] == "iphone_companion")
        #expect(builtTXT["mode"] == "clip")
    }

    @Test("ShotCameraSecretsStore uses an independent vault namespace isolated from BeanSyncSecretsStore")
    func testSecretsStoreIsolationFromBeanSync() async throws {
        let sharedVault = InMemoryCredentialVault()
        let beanSecrets = try BeanSyncSecretsStore(vault: sharedVault)
        let camSecrets = try ShotCameraSecretsStore(vault: sharedVault)

        // Pairing a Shot Camera client NEVER grants BeanShelf access (least privilege)
        let camClient = ShotCameraPairedClient(
            clientId: "ipad-controller-1",
            clientAppId: LanWireIdentity.liveServerAppId,
            clientDeviceName: "Bar iPad",
            authToken: "cam-secret-token-xyz",
            pairedAtMs: 1_000
        )
        try await camSecrets.savePairedClient(camClient)
        #expect(await camSecrets.clientAuthToken(for: "ipad-controller-1") == "cam-secret-token-xyz")
        #expect(await beanSecrets.authToken(for: "ipad-controller-1") == nil)

        // Pairing a BeanShelf device NEVER grants Shot Camera access
        let beanDevice = BeanSyncPairedDevice(
            clientId: "beanshelf-peer-1",
            clientDeviceName: "BeanShelf Phone",
            authToken: "bean-secret-token-abc",
            pairedAtMs: 1_000
        )
        try await beanSecrets.savePairedDevice(beanDevice)
        #expect(await camSecrets.clientAuthToken(for: "beanshelf-peer-1") == nil)

        // Paired hosts & open camera bearer tokens persist across reload
        let pairedHost = ShotCameraPairedHost(
            serverId: "ohcam-srv-99",
            deviceName: "Bar iPhone",
            host: "192.168.1.44",
            port: 19735,
            clientId: await camSecrets.localClientId(),
            authToken: "host-hmac-secret",
            pairedAtMs: 2_000
        )
        try await camSecrets.savePairedHost(pairedHost)
        try await camSecrets.saveBearerToken("dev-cam-bearer-123", forEndpointId: "open-esp32")

        let reloaded = try ShotCameraSecretsStore(vault: sharedVault)
        let originalServerId = await camSecrets.serverId()
        #expect(await reloaded.serverId() == originalServerId)
        #expect(await reloaded.clientAuthToken(for: "ipad-controller-1") == "cam-secret-token-xyz")
        #expect(await reloaded.pairedHost(serverId: "ohcam-srv-99")?.authToken == "host-hmac-secret")
        #expect(await reloaded.bearerToken(forEndpointId: "open-esp32") == "dev-cam-bearer-123")

        // Delete open camera token
        try await reloaded.deleteBearerToken(forEndpointId: "open-esp32")
        #expect(await reloaded.bearerToken(forEndpointId: "open-esp32") == nil)
    }
}
