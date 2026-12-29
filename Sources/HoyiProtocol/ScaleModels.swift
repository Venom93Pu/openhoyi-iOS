/// Timed initialization write scheduled after GATT subscription completes.
public struct TimedCommand: Equatable, Sendable {
    public let delayMs: Int64
    public let frame: ByteFrame

    public init(delayMs: Int64, frame: ByteFrame) {
        self.delayMs = delayMs
        self.frame = frame
    }
}

/// Fixed keepalive frame serialized with all other GATT writes without retry.
public struct ScaleHeartbeat: Equatable, Sendable {
    public let command: EncodedCommand
    public let intervalMs: Int64

    public init(command: EncodedCommand, intervalMs: Int64) {
        self.command = command
        self.intervalMs = intervalMs
    }
}

public enum ScaleWriteMode: Equatable, Sendable {
    case withResponse
    case withoutResponse
    case preferWithoutResponse
}

public enum ScaleTareMode: Equatable, Sendable {
    case hardware
    case software
}

public enum ScaleEvidence: Equatable, Sendable {
    case verifiedTransport
    case documentedTransport
    case liveReadOnly
    case offlineCandidate
}

/// Capabilities distinguish verified and documented protocol support from offline guesses.
public struct ScaleCapabilities: Equatable, Sendable {
    public let weight: Bool
    public let tare: Bool
    public let deviceFlow: Bool
    public let battery: Bool
    public let validatedWeightControl: Bool
    public let protocolSupportedWeightControl: Bool
    public let automaticTare: Bool
    public let softwareTare: Bool
    public let requiresUnitReadback: Bool
    public let requiresTareAck: Bool
    public let readOnlyTransport: Bool

    public init(
        weight: Bool = true,
        tare: Bool = false,
        deviceFlow: Bool = false,
        battery: Bool = false,
        validatedWeightControl: Bool = false,
        protocolSupportedWeightControl: Bool = false,
        automaticTare: Bool = false,
        softwareTare: Bool = false,
        requiresUnitReadback: Bool = false,
        requiresTareAck: Bool = false,
        readOnlyTransport: Bool = false
    ) {
        self.weight = weight
        self.tare = tare
        self.deviceFlow = deviceFlow
        self.battery = battery
        self.validatedWeightControl = validatedWeightControl
        self.protocolSupportedWeightControl = protocolSupportedWeightControl
        self.automaticTare = automaticTare
        self.softwareTare = softwareTare
        self.requiresUnitReadback = requiresUnitReadback
        self.requiresTareAck = requiresTareAck
        self.readOnlyTransport = readOnlyTransport
    }

    public var supportsAnyTare: Bool { tare || softwareTare }
    public var supportsAutomaticTare: Bool { automaticTare || softwareTare }

    public var tareMode: ScaleTareMode? {
        if tare { return .hardware }
        if softwareTare { return .software }
        return nil
    }

    public var eligibleForTargetWeight: Bool {
        guard weight else { return false }
        if readOnlyTransport {
            return !tare && softwareTare
        }
        return validatedWeightControl || (tare && protocolSupportedWeightControl)
    }
}

public struct ScaleObservation: Equatable, Sendable {
    public let hundredthsGram: Int
    public let hundredthsGramPerSecond: Int?
    public let batteryPercent: Int?
    public let unitVerified: Bool
    public let raw: ByteFrame
    public let secondaryHundredthsGram: Int?
    public let evidence: ScaleEvidence
    public let receivedAtMs: Int64

    public init(
        hundredthsGram: Int,
        hundredthsGramPerSecond: Int? = nil,
        batteryPercent: Int? = nil,
        unitVerified: Bool = true,
        raw: ByteFrame,
        secondaryHundredthsGram: Int? = nil,
        evidence: ScaleEvidence = .offlineCandidate,
        receivedAtMs: Int64 = 0
    ) {
        self.hundredthsGram = hundredthsGram
        self.hundredthsGramPerSecond = hundredthsGramPerSecond
        self.batteryPercent = batteryPercent
        self.unitVerified = unitVerified
        self.raw = raw
        self.secondaryHundredthsGram = secondaryHundredthsGram
        self.evidence = evidence
        self.receivedAtMs = receivedAtMs
    }

    public static func isEligibleForControl(
        evidence: ScaleEvidence,
        capabilities: ScaleCapabilities
    ) -> Bool {
        evidence == .verifiedTransport && capabilities.weight && capabilities.validatedWeightControl
    }

    public static func isEligibleForTargetWeight(
        evidence: ScaleEvidence,
        capabilities: ScaleCapabilities
    ) -> Bool {
        if isEligibleForControl(evidence: evidence, capabilities: capabilities) {
            return true
        }
        if evidence == .documentedTransport && capabilities.weight &&
            capabilities.tare && capabilities.protocolSupportedWeightControl {
            return true
        }
        if evidence == .liveReadOnly && capabilities.weight &&
            !capabilities.tare && capabilities.softwareTare {
            return true
        }
        return false
    }
}

/// Business eligibility policy, distinct from decoding a well-formed scale notification.
public enum ScaleReadingPolicy {
    public static let minHundredthsGram = -50_000
    public static let maxHundredthsGram = 600_000
    public static let freshnessMs: Int64 = 1_500
    public static let nearZeroHundredthsGram = 50

    public static func isValidWeight(_ hundredthsGram: Int) -> Bool {
        hundredthsGram >= minHundredthsGram && hundredthsGram <= maxHundredthsGram
    }

    public static func isNearZero(_ hundredthsGram: Int) -> Bool {
        // Avoid `abs(hundredthsGram)` so `Int.min` never traps on signed overflow.
        hundredthsGram >= -nearZeroHundredthsGram && hundredthsGram <= nearZeroHundredthsGram
    }

    public static func isFresh(
        readingAtMs: Int64,
        nowMs: Int64,
        previousAtMs: Int64? = nil
    ) -> Bool {
        guard readingAtMs >= 0, nowMs >= readingAtMs else {
            return false
        }
        if let previousAtMs, readingAtMs < previousAtMs {
            return false
        }
        return (nowMs - readingAtMs) <= freshnessMs
    }
}

public struct ScaleGattBinding: Equatable, Sendable {
    public let serviceUUID: String
    public let writeUUID: String?
    public let notifyUUID: String
    public let writeMode: ScaleWriteMode
    public let preferredMtu: Int?
    public let subscribeTimeoutMs: Int64

    public init(
        serviceUUID: String,
        writeUUID: String?,
        notifyUUID: String,
        writeMode: ScaleWriteMode = .withResponse,
        preferredMtu: Int? = nil,
        subscribeTimeoutMs: Int64 = 5_000
    ) {
        self.serviceUUID = serviceUUID
        self.writeUUID = writeUUID
        self.notifyUUID = notifyUUID
        self.writeMode = writeMode
        self.preferredMtu = preferredMtu
        self.subscribeTimeoutMs = subscribeTimeoutMs
    }
}

public struct ScaleCharacteristicInfo: Equatable, Sendable {
    public let serviceUUID: String
    public let characteristicUUID: String
    public let write: Bool
    public let writeWithoutResponse: Bool
    public let notify: Bool
    public let indicate: Bool

    public init(
        serviceUUID: String,
        characteristicUUID: String,
        write: Bool,
        writeWithoutResponse: Bool,
        notify: Bool,
        indicate: Bool
    ) {
        self.serviceUUID = serviceUUID
        self.characteristicUUID = characteristicUUID
        self.write = write
        self.writeWithoutResponse = writeWithoutResponse
        self.notify = notify
        self.indicate = indicate
    }
}

public enum ScaleProtocolEvent: Equatable, Sendable {
    case readingInvalidated
    case frameBoundaryResynchronized
    case unitConfirmed
    case nonGramUnit(String)
    case tareAcknowledgement(Bool)
}

public struct ScaleDecodeBatch: Equatable, Sendable {
    public let results: [DecodeResult<ScaleObservation>]
    public let events: [ScaleProtocolEvent]
    public let latest: DecodeResult<ScaleObservation>

    public init(
        results: [DecodeResult<ScaleObservation>],
        events: [ScaleProtocolEvent],
        latest: DecodeResult<ScaleObservation>
    ) {
        self.results = results
        self.events = events
        self.latest = latest
    }
}

/// Per-connection stateful decoder owned by a single session generation.
public protocol ScaleStreamDecoder: AnyObject {
    func feed(_ bytes: [UInt8], receivedAtMs: Int64) -> ScaleDecodeBatch
    func reset()
}

public protocol ScaleProtocolAdapter: Sendable {
    var id: String { get }
    var evidence: ScaleEvidence { get }
    var capabilities: ScaleCapabilities { get }
    var binding: ScaleGattBinding? { get }
    var initializationCommands: [TimedCommand] { get }
    var tareCommand: EncodedCommand? { get }
    var heartbeat: ScaleHeartbeat? { get }
    var statusQueryCommand: EncodedCommand? { get }
    var streamRevivalCommands: [EncodedCommand] { get }

    func makeStreamDecoder() -> any ScaleStreamDecoder
    func decode(_ bytes: [UInt8], receivedAtMs: Int64) -> DecodeResult<ScaleObservation>
    func permitsWrite(serviceUUID: String, characteristicUUID: String, bytes: [UInt8], withResponse: Bool) -> Bool
}

extension ScaleProtocolAdapter {
    public var heartbeat: ScaleHeartbeat? { nil }
    public var statusQueryCommand: EncodedCommand? { nil }
    public var streamRevivalCommands: [EncodedCommand] { [] }

    public func decode(_ bytes: [UInt8], receivedAtMs: Int64) -> DecodeResult<ScaleObservation> {
        makeStreamDecoder().feed(bytes, receivedAtMs: receivedAtMs).latest
    }
}

/// Offline-only legacy scale formats. No transport or control path references this codec.
public enum LegacyScaleFamily: String, CaseIterable, Equatable, Sendable {
    case acaia
    case felicita
    case difluid
}

public struct LegacyScaleWeightCandidate: Equatable, Sendable {
    public let weightGrams: Double
    public let raw: ByteFrame

    public init(weightGrams: Double, raw: ByteFrame) {
        self.weightGrams = weightGrams
        self.raw = raw
    }
}

public enum LegacyScaleCandidateCodec {
    public static func decode(family: LegacyScaleFamily, bytes: [UInt8]) -> DecodeResult<LegacyScaleWeightCandidate> {
        let raw = ByteFrame(bytes)
        func invalid(_ reason: String) -> DecodeResult<LegacyScaleWeightCandidate> { .invalid(reason, raw) }
        func candidate(_ weight: Double) -> DecodeResult<LegacyScaleWeightCandidate> {
            .valid(LegacyScaleWeightCandidate(weightGrams: weight, raw: raw))
        }
        func u(_ index: Int) -> Int { Int(bytes[index]) }

        switch family {
        case .acaia:
            if bytes.count < 2 { return invalid("Truncated Acaia header") }
            if u(0) != 0xEF || u(1) != 0xDD { return .unknown(raw) }
            if bytes.count < 3 { return invalid("Truncated Acaia message") }
            if u(2) != 12 { return .unknown(raw) }
            if bytes.count < 5 { return invalid("Truncated Acaia event") }
            if u(4) != 5 { return .unknown(raw) }
            if bytes.count < 11 { return invalid("Truncated Acaia weight event") }
            let divisor: Double
            switch u(9) {
            case 1: divisor = 10.0
            case 2: divisor = 100.0
            case 3: divisor = 1_000.0
            case 4: divisor = 10_000.0
            default: return .unknown(raw)
            }
            let magnitude = Double(u(5) | (u(6) << 8)) / divisor
            return candidate((u(10) & 2) != 0 ? -magnitude : magnitude)

        case .felicita:
            if bytes.count > 4 { return .unknown(raw) }
            if bytes.count < 2 { return invalid("Truncated Felicita weight") }
            return candidate(Double((u(0) << 8) | u(1)) / 100.0)

        case .difluid:
            if bytes.count < 2 { return invalid("Truncated DiFluid header") }
            if u(0) != 0xDF || u(1) != 0xDF { return .unknown(raw) }
            if bytes.count < 3 { return invalid("Truncated DiFluid message") }
            if u(2) != 3 { return .unknown(raw) }
            if bytes.count < 9 { return invalid("Truncated DiFluid type-3 weight") }
            if (u(5) & 0x80) != 0 { return .unknown(raw) }
            let value = (Int64(u(5)) << 24) | (Int64(u(6)) << 16) | (Int64(u(7)) << 8) | Int64(u(8))
            let grams = Double(value) / 10.0
            return grams > 6_000.0 ? .unknown(raw) : candidate(grams)
        }
    }
}

public struct BookooSample: Equatable, Sendable {
    public let weightHundredthsGram: Int
    public let deviceFlowHundredths: Int
    public let weightSignRaw: Int
    public let flowSignRaw: Int
    public let raw: ByteFrame
    public let batteryPercent: Int?

    public init(
        weightHundredthsGram: Int,
        deviceFlowHundredths: Int,
        weightSignRaw: Int,
        flowSignRaw: Int,
        raw: ByteFrame,
        batteryPercent: Int? = nil
    ) {
        self.weightHundredthsGram = weightHundredthsGram
        self.deviceFlowHundredths = deviceFlowHundredths
        self.weightSignRaw = weightSignRaw
        self.flowSignRaw = flowSignRaw
        self.raw = raw
        self.batteryPercent = batteryPercent
    }
}

public enum BookooScaleCodec {
    public static func decode(_ bytes: [UInt8]) -> DecodeResult<BookooSample> {
        let raw = ByteFrame(bytes)
        if bytes.isEmpty || (bytes.count == 1 && bytes[0] == 3) {
            return .invalid("Truncated BOOKOO frame", raw)
        }
        if bytes.count < 2 || bytes[0] != 3 || bytes[1] != 11 {
            return .unknown(raw)
        }
        if bytes.count != 20 {
            return .invalid("BOOKOO notification must be 20 bytes", raw)
        }
        if ByteFrame.xorChecksum(bytes) != 0 {
            return .invalid("BOOKOO XOR mismatch", raw)
        }
        let weightSign = Int(bytes[6])
        let flowSign = Int(bytes[10])
        guard (weightSign == 43 || weightSign == 45) && (flowSign == 43 || flowSign == 45) else {
            return .invalid("Unverified BOOKOO sign encoding", raw)
        }
        let weight = ((Int(bytes[7]) << 16) | (Int(bytes[8]) << 8) | Int(bytes[9])) * (weightSign == 45 ? -1 : 1)
        let flow = ((Int(bytes[11]) << 8) | Int(bytes[12])) * (flowSign == 45 ? -1 : 1)
        let rawBattery = Int(bytes[13])
        let battery = (0...100).contains(rawBattery) ? rawBattery : nil
        return .valid(BookooSample(
            weightHundredthsGram: weight,
            deviceFlowHundredths: flow,
            weightSignRaw: weightSign,
            flowSignRaw: flowSign,
            raw: raw,
            batteryPercent: battery
        ))
    }

    public static func initializationCommands() -> [TimedCommand] {
        [
            TimedCommand(delayMs: 500, frame: mustProtocolHex("030A02000308")),
            TimedCommand(delayMs: 1_000, frame: mustProtocolHex("030A0300141E")),
            TimedCommand(delayMs: 2_000, frame: mustProtocolHex("030A08010000")),
        ]
    }

    public static func tare() -> EncodedCommand {
        EncodedCommand(frame: mustProtocolHex("030A01000008"))
    }
}

public struct FelicitaNotification: Equatable, Sendable {
    public enum Unit: Equatable, Sendable {
        case gram
        case ounce
    }

    public let signedHundredths: Int
    public let unit: Unit
    public let raw: ByteFrame
    public let rawBatteryByte: Int
    public let batteryPercent: Int?

    public init(
        signedHundredths: Int,
        unit: Unit,
        raw: ByteFrame,
        rawBatteryByte: Int = 0,
        batteryPercent: Int? = nil
    ) {
        self.signedHundredths = signedHundredths
        self.unit = unit
        self.raw = raw
        self.rawBatteryByte = rawBatteryByte
        self.batteryPercent = batteryPercent
    }
}

/// Connection-local anti-flicker stabilizer for Felicita raw battery byte (129..158).
public final class FelicitaBatteryStabilizer {
    private var anchorRaw: Int?
    private var displayedPercent: Int?

    public init() {}

    public func update(rawByte: Int) -> Int? {
        guard let quantized = FelicitaNotificationCodec.estimateBatteryPercent(rawByte) else {
            reset()
            return nil
        }
        guard let current = displayedPercent, let anchor = anchorRaw else {
            anchorRaw = rawByte
            displayedPercent = quantized
            return quantized
        }
        if quantized != current && abs(rawByte - anchor) >= 2 {
            anchorRaw = rawByte
            displayedPercent = quantized
        }
        return displayedPercent
    }

    public func reset() {
        anchorRaw = nil
        displayedPercent = nil
    }
}

public enum FelicitaNotificationCodec {
    public static let minBatteryByte = 129
    public static let maxBatteryByte = 158

    public static func estimateBatteryPercent(_ rawByte: Int) -> Int? {
        guard rawByte >= minBatteryByte && rawByte <= maxBatteryByte else { return nil }
        let span = maxBatteryByte - minBatteryByte
        let linearPercent = ((rawByte - minBatteryByte) * 100 + span / 2) / span
        return ((linearPercent + 5) / 10) * 10
    }

    public static func decode(_ bytes: [UInt8]) -> DecodeResult<FelicitaNotification> {
        let raw = ByteFrame(bytes)
        if bytes.count < 2 || bytes[0] != 1 || bytes[1] != 2 {
            return .unknown(raw)
        }
        if bytes.count != 18 {
            return .invalid("Felicita notification must contain 18 bytes", raw)
        }
        if bytes[16] != 13 || bytes[17] != 10 {
            return .invalid("Invalid Felicita notification terminator", raw)
        }
        let sign: Int
        switch bytes[2] {
        case UInt8(ascii: "+"): sign = 1
        case UInt8(ascii: "-"): sign = -1
        default: return .invalid("Invalid Felicita weight sign", raw)
        }
        var magnitude = 0
        for index in 3...8 {
            let digit = Int(bytes[index]) - Int(UInt8(ascii: "0"))
            guard (0...9).contains(digit) else {
                return .invalid("Invalid Felicita ASCII weight digit", raw)
            }
            magnitude = magnitude * 10 + digit
        }
        let unit: FelicitaNotification.Unit
        if bytes[9] == UInt8(ascii: " ") && bytes[10] == UInt8(ascii: "g") {
            unit = .gram
        } else if bytes[9] == UInt8(ascii: "o") && bytes[10] == UInt8(ascii: "z") {
            unit = .ounce
        } else {
            return .unknown(raw)
        }
        let rawBattery = Int(bytes[15])
        return .valid(FelicitaNotification(
            signedHundredths: sign * magnitude,
            unit: unit,
            raw: raw,
            rawBatteryByte: rawBattery,
            batteryPercent: estimateBatteryPercent(rawBattery)
        ))
    }
}

public enum FelicitaLiveCodec {
    public static func tare() -> EncodedCommand {
        EncodedCommand(frame: ByteFrame([0x54]))
    }
}

public enum TimemoreMessage: Equatable, Sendable {
    case weight(TimemoreWeight)
    case unit(TimemoreUnit)
    case battery(TimemoreBattery)
    case ack(TimemoreAck)

    public var raw: ByteFrame {
        switch self {
        case .weight(let v): return v.raw
        case .unit(let v): return v.raw
        case .battery(let v): return v.raw
        case .ack(let v): return v.raw
        }
    }
}

public struct TimemoreWeight: Equatable, Sendable {
    public let hundredthsGram: Int
    public let flowHundredths: Int
    public let timerSeconds: Int
    public let overloaded: Bool
    public let raw: ByteFrame

    public init(hundredthsGram: Int, flowHundredths: Int, timerSeconds: Int, overloaded: Bool, raw: ByteFrame) {
        self.hundredthsGram = hundredthsGram
        self.flowHundredths = flowHundredths
        self.timerSeconds = timerSeconds
        self.overloaded = overloaded
        self.raw = raw
    }
}

public struct TimemoreUnit: Equatable, Sendable {
    public let unit: Int
    public let raw: ByteFrame

    public init(unit: Int, raw: ByteFrame) {
        self.unit = unit
        self.raw = raw
    }
}

public struct TimemoreBattery: Equatable, Sendable {
    public let percent: Int
    public let raw: ByteFrame

    public init(percent: Int, raw: ByteFrame) {
        self.percent = percent
        self.raw = raw
    }
}

public struct TimemoreAck: Equatable, Sendable {
    public let command: Int
    public let success: Bool
    public let raw: ByteFrame

    public init(command: Int, success: Bool, raw: ByteFrame) {
        self.command = command
        self.success = success
        self.raw = raw
    }
}

/// TIMEMORE Black Mirror SCALE BLE protocol v1.0.3 (CRC-16/IBM, init 0xFFFF, reflected 0xA001, BE wire CRC).
public enum TimemoreCodec {
    static let maxFrameSize = 256

    public static func readBattery() -> EncodedCommand { encode(opcode: 0x02, command: 0x05, payload: []) }
    public static func setGrams() -> EncodedCommand { encode(opcode: 0x03, command: 0x06, payload: [0]) }
    public static func readUnit() -> EncodedCommand { encode(opcode: 0x02, command: 0x06, payload: []) }
    public static func tare() -> EncodedCommand { encode(opcode: 0x03, command: 0x0D, payload: []) }
    public static func tareEspro() -> EncodedCommand { encode(opcode: 0x03, command: 0x0D, payload: [0, 0]) }

    public static func decode(_ bytes: [UInt8]) -> DecodeResult<TimemoreMessage> {
        let raw = ByteFrame(bytes)
        if bytes.count < 8 || bytes.count > maxFrameSize {
            return .invalid("Invalid TIMEMORE frame size", raw)
        }
        if bytes[0] != 0xA5 || bytes[1] != 0x5A {
            return .invalid("Invalid TIMEMORE header", raw)
        }
        let length = ByteFrame.u16BE(bytes, at: 4)
        if length + 8 != bytes.count {
            return .invalid("TIMEMORE payload length mismatch", raw)
        }
        let opcode = Int(bytes[2])
        let command = Int(bytes[3])
        let crc = ByteFrame.u16BE(bytes, at: bytes.count - 2)
        if !(opcode == 0x01 && crc == 0) && crc != crc16IBM(bytes, count: bytes.count - 2) {
            return .invalid("TIMEMORE CRC mismatch", raw)
        }
        switch (opcode, command) {
        case (0x01, 0x01):
            if length != 9 { return .invalid("TIMEMORE weight payload must be nine bytes", raw) }
            guard let weight = tenthsToHundredths32(readBEInt32(bytes, at: 6)) else {
                return .invalid("TIMEMORE weight overflows hundredths", raw)
            }
            let flow = Int(Int16(bitPattern: UInt16(ByteFrame.u16BE(bytes, at: 10)))) * 10
            let timer = ByteFrame.u16BE(bytes, at: 12)
            let overload = Int(bytes[14])
            if timer > 3_599 || (overload != 0 && overload != 1) {
                return .invalid("Invalid TIMEMORE timer/overload", raw)
            }
            return .valid(.weight(TimemoreWeight(
                hundredthsGram: weight,
                flowHundredths: flow,
                timerSeconds: timer,
                overloaded: overload == 1,
                raw: raw
            )))
        case (0x01...0x02, 0x05):
            if length != 2 || bytes[7] > 100 {
                return .invalid("Invalid TIMEMORE battery payload", raw)
            }
            return .valid(.battery(TimemoreBattery(percent: Int(bytes[7]), raw: raw)))
        case (0x01...0x02, 0x06):
            if length != 1 || (bytes[6] != 0 && bytes[6] != 1) {
                return .invalid("Invalid TIMEMORE unit payload", raw)
            }
            return .valid(.unit(TimemoreUnit(unit: Int(bytes[6]), raw: raw)))
        case (0x03, 0x06), (0x03, 0x0D):
            if length != 1 || (bytes[6] != 0 && bytes[6] != 1) {
                return .invalid("Invalid TIMEMORE acknowledgement", raw)
            }
            return .valid(.ack(TimemoreAck(command: command, success: bytes[6] == 1, raw: raw)))
        default:
            return .unknown(raw)
        }
    }

    private static func encode(opcode: UInt8, command: UInt8, payload: [UInt8]) -> EncodedCommand {
        var bytes: [UInt8] = [
            0xA5, 0x5A, opcode, command,
            UInt8((payload.count >> 8) & 0xFF),
            UInt8(payload.count & 0xFF),
        ] + payload + [0, 0]
        let crc = crc16IBM(bytes, count: bytes.count - 2)
        bytes[bytes.count - 2] = UInt8((crc >> 8) & 0xFF)
        bytes[bytes.count - 1] = UInt8(crc & 0xFF)
        return EncodedCommand(frame: ByteFrame(bytes))
    }

    private static func crc16IBM(_ bytes: [UInt8], count: Int) -> Int {
        var crc = 0xFFFF
        for i in 0..<count {
            crc ^= Int(bytes[i])
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0xA001
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }
}

public struct TimemoreLegacySample: Equatable, Sendable {
    public let hundredthsGram: Int
    public let secondaryHundredthsGram: Int
    public let raw: ByteFrame

    public init(hundredthsGram: Int, secondaryHundredthsGram: Int, raw: ByteFrame) {
        self.hundredthsGram = hundredthsGram
        self.secondaryHundredthsGram = secondaryHundredthsGram
        self.raw = raw
    }
}

public enum TimemoreLegacyCodec {
    public static func decode(_ bytes: [UInt8]) -> DecodeResult<TimemoreLegacySample> {
        let raw = ByteFrame(bytes)
        if bytes.count != 9 || bytes[0] != 0x10 {
            return .invalid("Invalid legacy TIMEMORE frame", raw)
        }
        guard let primary = tenthsToHundredths32(readLEInt32(bytes, at: 5)),
              let secondary = tenthsToHundredths32(readLEInt32(bytes, at: 1)) else {
            return .invalid("Legacy TIMEMORE weight overflows hundredths", raw)
        }
        return .valid(TimemoreLegacySample(
            hundredthsGram: primary,
            secondaryHundredthsGram: secondary,
            raw: raw
        ))
    }
}

public enum AcaiaVariant: Equatable, Sendable {
    case a
    case ap
}

public enum AcaiaMessage: Equatable, Sendable {
    case weight(AcaiaWeight)
    case unit(AcaiaUnit)
    case battery(AcaiaBattery)

    public var raw: ByteFrame {
        switch self {
        case .weight(let v): return v.raw
        case .unit(let v): return v.raw
        case .battery(let v): return v.raw
        }
    }
}

public struct AcaiaWeight: Equatable, Sendable {
    public let rawMagnitude: Int
    public let decimalPlaces: Int
    public let negative: Bool
    public let raw: ByteFrame
    public let batteryPresent: Bool
    public let batteryPercent: Int?

    public init(
        rawMagnitude: Int,
        decimalPlaces: Int,
        negative: Bool,
        raw: ByteFrame,
        batteryPresent: Bool = false,
        batteryPercent: Int? = nil
    ) {
        self.rawMagnitude = rawMagnitude
        self.decimalPlaces = decimalPlaces
        self.negative = negative
        self.raw = raw
        self.batteryPresent = batteryPresent
        self.batteryPercent = batteryPercent
    }

    public var hundredths: Int {
        let magnitude: Int
        switch decimalPlaces {
        case 1: magnitude = rawMagnitude * 10
        case 2: magnitude = rawMagnitude
        case 3: magnitude = (rawMagnitude + 5) / 10
        case 4: magnitude = (rawMagnitude + 50) / 100
        default: fatalError("Unsupported Acaia decimal places: \(decimalPlaces)")
        }
        return negative ? -magnitude : magnitude
    }
}

public struct AcaiaUnit: Equatable, Sendable {
    public let unit: Int
    public let raw: ByteFrame
    public let batteryPercent: Int?

    public init(unit: Int, raw: ByteFrame, batteryPercent: Int? = nil) {
        self.unit = unit
        self.raw = raw
        self.batteryPercent = batteryPercent
    }
}

public struct AcaiaBattery: Equatable, Sendable {
    public let batteryPercent: Int?
    public let raw: ByteFrame

    public init(batteryPercent: Int?, raw: ByteFrame) {
        self.batteryPercent = batteryPercent
        self.raw = raw
    }
}

public enum AcaiaCodec {
    public static func identify(_ variant: AcaiaVariant) -> EncodedCommand {
        let payload: [UInt8] = variant == .a
            ? [UInt8](repeating: 0x2D, count: 15)
            : Array("012345678901234".utf8)
        return command(opcode: 0x0B, payload: payload)
    }

    public static func subscribe(_ variant: AcaiaVariant) -> EncodedCommand {
        command(opcode: 0x0C, payload: [9, 0, 1, 1, 2, 2, variant == .a ? 5 : 1, 3, 4])
    }

    public static func heartbeat() -> EncodedCommand {
        command(opcode: 0, payload: [2, 0])
    }

    public static func getSettings() -> EncodedCommand {
        command(opcode: 6, payload: [UInt8](repeating: 0, count: 16))
    }

    public static func tare() -> EncodedCommand {
        EncodedCommand(frame: ByteFrame([0xEF, 0xDD, 4] + [UInt8](repeating: 0, count: 15) + [4, 0]))
    }

    public static func tarePyxis() -> EncodedCommand {
        command(opcode: 0x04, payload: [0])
    }

    public static func decode(_ bytes: [UInt8]) -> DecodeResult<AcaiaMessage> {
        let raw = ByteFrame(bytes)
        if bytes.count < 6 || bytes.count > liveScaleFrameLimit || bytes[0] != 0xEF || bytes[1] != 0xDD {
            return .invalid("Invalid Acaia header/size", raw)
        }
        let length = Int(bytes[3])
        if length < 1 || length + 5 != bytes.count {
            return .invalid("Invalid Acaia payload length", raw)
        }
        let checksum = acaiaChecksum(bytes[3..<(bytes.count - 2)])
        if bytes[bytes.count - 2] != checksum.even || bytes[bytes.count - 1] != checksum.odd {
            return .invalid("Acaia checksum mismatch", raw)
        }
        switch bytes[2] {
        case 0x08:
            if length < 3 { return .invalid("Truncated Acaia status", raw) }
            let rawBattery = Int(bytes[4])
            let masked = rawBattery & 0x7F
            let batteryPercent = rawBattery == 0xFF ? nil : ((0...100).contains(masked) ? masked : nil)
            let unitOffset = length == 31 ? 6 : 5
            return .valid(.unit(AcaiaUnit(unit: Int(bytes[unitOffset]), raw: raw, batteryPercent: batteryPercent)))

        case 0x0C:
            if length < 2 { return .invalid("Truncated Acaia event", raw) }
            var cursor = 4
            let end = bytes.count - 2
            var weight: AcaiaWeight?
            var batteryPresent = false
            var batteryPercent: Int?
            while cursor < end {
                let tag = Int(bytes[cursor])
                cursor += 1
                let width: Int
                switch tag {
                case 5: width = 6
                case 6, 8: width = 1
                case 7: width = 3
                case 11: width = 2
                default: return .unknown(raw)
                }
                if end - cursor < width {
                    return .invalid("Truncated Acaia event record", raw)
                }
                if tag == 5 {
                    let rawMagnitude = UInt64(bytes[cursor])
                        | (UInt64(bytes[cursor + 1]) << 8)
                        | (UInt64(bytes[cursor + 2]) << 16)
                        | (UInt64(bytes[cursor + 3]) << 24)
                    if rawMagnitude > 10_000_000 {
                        return .invalid("Unsupported Acaia weight magnitude layout", raw)
                    }
                    let decimal = Int(bytes[cursor + 4])
                    if !(1...4).contains(decimal) {
                        return .invalid("Invalid Acaia decimal places", raw)
                    }
                    weight = AcaiaWeight(
                        rawMagnitude: Int(rawMagnitude),
                        decimalPlaces: decimal,
                        negative: (bytes[cursor + 5] & 2) != 0,
                        raw: raw
                    )
                } else if tag == 6 {
                    let rawBattery = Int(bytes[cursor])
                    batteryPresent = true
                    batteryPercent = rawBattery == 0xFF ? nil : ((0...100).contains(rawBattery) ? rawBattery : nil)
                }
                cursor += width
            }
            if let weight {
                return .valid(.weight(AcaiaWeight(
                    rawMagnitude: weight.rawMagnitude,
                    decimalPlaces: weight.decimalPlaces,
                    negative: weight.negative,
                    raw: raw,
                    batteryPresent: batteryPresent,
                    batteryPercent: batteryPercent
                )))
            }
            if batteryPresent {
                return .valid(.battery(AcaiaBattery(batteryPercent: batteryPercent, raw: raw)))
            }
            return .unknown(raw)

        default:
            return .unknown(raw)
        }
    }

    private static func command(opcode: UInt8, payload: [UInt8]) -> EncodedCommand {
        let sums = acaiaChecksum(payload[...])
        return EncodedCommand(frame: ByteFrame([0xEF, 0xDD, opcode] + payload + [sums.even, sums.odd]))
    }

    private static func acaiaChecksum(_ payload: ArraySlice<UInt8>) -> (even: UInt8, odd: UInt8) {
        var even = 0
        var odd = 0
        for (offset, value) in payload.enumerated() {
            if offset % 2 == 0 {
                even += Int(value)
            } else {
                odd += Int(value)
            }
        }
        return (UInt8(even & 0xFF), UInt8(odd & 0xFF))
    }
}

public enum DiFluidMessage: Equatable, Sendable {
    case weight(DiFluidWeight)
    case unitlessWeight(DiFluidUnitlessWeight)
    case unit(DiFluidUnit)
    case deviceStatus(DiFluidDeviceStatus)

    public var raw: ByteFrame {
        switch self {
        case .weight(let v): return v.raw
        case .unitlessWeight(let v): return v.raw
        case .unit(let v): return v.raw
        case .deviceStatus(let v): return v.raw
        }
    }
}

public struct DiFluidWeight: Equatable, Sendable {
    public let rawTenths: Int
    public let hundredths: Int
    public let raw: ByteFrame

    public init(rawTenths: Int, hundredths: Int, raw: ByteFrame) {
        self.rawTenths = rawTenths
        self.hundredths = hundredths
        self.raw = raw
    }
}

public struct DiFluidUnitlessWeight: Equatable, Sendable {
    public let rawTenths: Int
    public let hundredths: Int
    public let raw: ByteFrame

    public init(rawTenths: Int, hundredths: Int, raw: ByteFrame) {
        self.rawTenths = rawTenths
        self.hundredths = hundredths
        self.raw = raw
    }
}

public struct DiFluidUnit: Equatable, Sendable {
    public let unit: Int
    public let raw: ByteFrame

    public init(unit: Int, raw: ByteFrame) {
        self.unit = unit
        self.raw = raw
    }
}

public struct DiFluidDeviceStatus: Equatable, Sendable {
    public let status: Int
    public let batteryPercent: Int
    public let charging: Bool
    public let raw: ByteFrame

    public init(status: Int, batteryPercent: Int, charging: Bool, raw: ByteFrame) {
        self.status = status
        self.batteryPercent = batteryPercent
        self.charging = charging
        self.raw = raw
    }
}

public enum DiFluidCodec {
    public static func subscribe() -> EncodedCommand { command(function: 1, cmd: 0, payload: [1]) }
    public static func setGrams() -> EncodedCommand { command(function: 1, cmd: 4, payload: [0]) }
    public static func readUnit() -> EncodedCommand { command(function: 1, cmd: 4, payload: []) }
    public static func readDeviceStatus() -> EncodedCommand { command(function: 3, cmd: 5, payload: []) }
    public static func tare() -> EncodedCommand { command(function: 3, cmd: 2, payload: [1]) }

    public static func decode(_ bytes: [UInt8]) -> DecodeResult<DiFluidMessage> {
        let raw = ByteFrame(bytes)
        if bytes.count < 6 || bytes.count > liveScaleFrameLimit || bytes[0] != 0xDF || bytes[1] != 0xDF {
            return .invalid("Invalid DiFluid header/size", raw)
        }
        let length = Int(bytes[4])
        if length + 6 != bytes.count {
            return .invalid("DiFluid payload length mismatch", raw)
        }
        let checksum = UInt8(bytes[0..<(bytes.count - 1)].reduce(0) { $0 + Int($1) } & 0xFF)
        if checksum != bytes[bytes.count - 1] {
            return .invalid("DiFluid checksum mismatch", raw)
        }
        if bytes[2] == 1 && bytes[3] == 4 {
            if length != 1 { return .invalid("Invalid DiFluid unit response length", raw) }
            return .valid(.unit(DiFluidUnit(unit: Int(bytes[5]), raw: raw)))
        }
        if bytes[2] == 3 && bytes[3] == 5 {
            if length != 8 { return .invalid("Invalid DiFluid device status response length", raw) }
            return .valid(.deviceStatus(DiFluidDeviceStatus(
                status: Int(bytes[5]),
                batteryPercent: Int(bytes[6]),
                charging: bytes[7] == 1,
                raw: raw
            )))
        }
        if bytes[2] != 3 || bytes[3] != 0 {
            return .unknown(raw)
        }
        if length != 12 && length != 13 {
            return .invalid("DiFluid sensor data must have twelve or thirteen bytes", raw)
        }
        if length == 13 && bytes[17] != 0 {
            return .valid(.unit(DiFluidUnit(unit: Int(bytes[17]), raw: raw)))
        }
        let tenths = readBEInt32(bytes, at: 5)
        guard let scaled = tenthsToHundredths32(tenths) else {
            return .invalid("DiFluid sensor value overflows hundredths", raw)
        }
        if length == 12 {
            return .valid(.unitlessWeight(DiFluidUnitlessWeight(rawTenths: Int(tenths), hundredths: scaled, raw: raw)))
        }
        return .valid(.weight(DiFluidWeight(rawTenths: Int(tenths), hundredths: scaled, raw: raw)))
    }

    private static func command(function: UInt8, cmd: UInt8, payload: [UInt8]) -> EncodedCommand {
        let body: [UInt8] = [0xDF, 0xDF, function, cmd, UInt8(payload.count)] + payload
        let checksum = UInt8(body.reduce(0) { $0 + Int($1) } & 0xFF)
        return EncodedCommand(frame: ByteFrame(body + [checksum]))
    }
}

public enum ScaleObservationDecoder {
    public static let bookooCapabilities = ScaleCapabilities(
        weight: true,
        tare: true,
        deviceFlow: true,
        battery: true,
        validatedWeightControl: true,
        protocolSupportedWeightControl: false,
        automaticTare: true,
        softwareTare: false,
        requiresUnitReadback: false,
        requiresTareAck: false,
        readOnlyTransport: false
    )

    public static func bookoo(_ bytes: [UInt8], receivedAtMs: Int64) -> DecodeResult<ScaleObservation> {
        switch BookooScaleCodec.decode(bytes) {
        case .valid(let sample):
            return .valid(ScaleObservation(
                hundredthsGram: sample.weightHundredthsGram,
                hundredthsGramPerSecond: sample.deviceFlowHundredths,
                batteryPercent: sample.batteryPercent,
                unitVerified: true,
                raw: sample.raw,
                evidence: .verifiedTransport,
                receivedAtMs: receivedAtMs
            ))
        case .invalid(let reason, let raw):
            return .invalid(reason, raw)
        case .unknown(let raw):
            return .unknown(raw)
        }
    }

    /// Offline evidence only; deliberately never produces control-eligible observations.
    public static func offline(
        family: LegacyScaleFamily,
        bytes: [UInt8],
        receivedAtMs: Int64
    ) -> DecodeResult<ScaleObservation> {
        let felicitaNotificationShape = bytes.count > 4 || (bytes.count >= 3 && bytes[0] == 1 && bytes[1] == 2)
        if family == .felicita && felicitaNotificationShape {
            switch FelicitaNotificationCodec.decode(bytes) {
            case .valid(let notification):
                guard notification.unit == .gram else {
                    return .unknown(notification.raw)
                }
                return .valid(ScaleObservation(
                    hundredthsGram: notification.signedHundredths,
                    hundredthsGramPerSecond: nil,
                    batteryPercent: nil,
                    unitVerified: true,
                    raw: notification.raw,
                    evidence: .offlineCandidate,
                    receivedAtMs: receivedAtMs
                ))
            case .invalid(let reason, let raw):
                return .invalid(reason, raw)
            case .unknown(let raw):
                return .unknown(raw)
            }
        }
        switch LegacyScaleCandidateCodec.decode(family: family, bytes: bytes) {
        case .valid(let candidate):
            let hundredths = candidate.weightGrams * 100.0
            guard hundredths.isFinite,
                  hundredths >= Double(Int32.min),
                  hundredths <= Double(Int32.max) else {
                return .invalid("Candidate weight out of range", candidate.raw)
            }
            return .valid(ScaleObservation(
                hundredthsGram: Int(hundredths.rounded(.toNearestOrEven)),
                hundredthsGramPerSecond: nil,
                batteryPercent: nil,
                unitVerified: false,
                raw: candidate.raw,
                evidence: .offlineCandidate,
                receivedAtMs: receivedAtMs
            ))
        case .invalid(let reason, let raw):
            return .invalid(reason, raw)
        case .unknown(let raw):
            return .unknown(raw)
        }
    }
}

let liveScaleFrameLimit = 256

private func mustProtocolHex(_ hex: String) -> ByteFrame {
    guard let frame = ByteFrame(hex: hex) else {
        preconditionFailure("Invalid static hex frame: \(hex)")
    }
    return frame
}

private func readBEInt32(_ bytes: [UInt8], at offset: Int) -> Int32 {
    let u = (UInt32(bytes[offset]) << 24)
        | (UInt32(bytes[offset + 1]) << 16)
        | (UInt32(bytes[offset + 2]) << 8)
        | UInt32(bytes[offset + 3])
    return Int32(bitPattern: u)
}

private func readLEInt32(_ bytes: [UInt8], at offset: Int) -> Int32 {
    let u = UInt32(bytes[offset])
        | (UInt32(bytes[offset + 1]) << 8)
        | (UInt32(bytes[offset + 2]) << 16)
        | (UInt32(bytes[offset + 3]) << 24)
    return Int32(bitPattern: u)
}

private func tenthsToHundredths32(_ value: Int32) -> Int? {
    let scaled = Int64(value) * 10
    guard scaled >= Int64(Int32.min) && scaled <= Int64(Int32.max) else { return nil }
    return Int(scaled)
}
