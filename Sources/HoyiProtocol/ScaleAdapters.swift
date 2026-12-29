private enum NotificationBoundary {
    case `continue`
    case resync
    case ambiguous
}

private func notificationBoundary<T: Equatable & Sendable>(
    pending: [UInt8],
    incoming: [UInt8],
    prefixSize: Int,
    first: UInt8,
    second: UInt8,
    totalSize: ([UInt8]) -> Int,
    decode: ([UInt8]) -> DecodeResult<T>,
    checksumError: String
) -> NotificationBoundary {
    func total(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= prefixSize, bytes[0] == first, bytes[1] == second else { return nil }
        let value = totalSize(bytes)
        return (value >= prefixSize + 1 && value <= liveScaleFrameLimit) ? value : nil
    }
    guard !pending.isEmpty else { return .continue }
    guard let freshTotal = total(incoming), incoming.count >= freshTotal else { return .continue }
    let fresh = decode(Array(incoming.prefix(freshTotal)))
    if case .invalid = fresh { return .continue }
    if case .unknown = fresh { return .ambiguous }

    let takeCount = max(0, liveScaleFrameLimit - pending.count)
    let joined = pending + Array(incoming.prefix(takeCount))
    guard let joinedTotal = total(joined) else { return .continue }
    guard joined.count >= joinedTotal else { return .ambiguous }
    if case .invalid(let reason, _) = decode(Array(joined.prefix(joinedTotal))) {
        return reason == checksumError ? .resync : .continue
    }
    return .ambiguous
}

private final class NotificationBoundaryCandidate {
    private let first: UInt8
    private let second: UInt8
    private let prefixSize: Int
    private let totalSize: ([UInt8]) -> Int
    private let isValid: ([UInt8]) -> Bool

    private(set) var ambiguous = false
    private var nested: [Int] = []
    private var held: [UInt8] = []

    init(
        first: UInt8,
        second: UInt8,
        prefixSize: Int,
        totalSize: @escaping ([UInt8]) -> Int,
        isValid: @escaping ([UInt8]) -> Bool
    ) {
        self.first = first
        self.second = second
        self.prefixSize = prefixSize
        self.totalSize = totalSize
        self.isValid = isValid
    }

    func prepare(hasPending: Bool, bytes: [UInt8]) -> [UInt8]? {
        ambiguous = false
        if !held.isEmpty && !bytes.isEmpty && bytes[0] == first {
            nested.append(held.count)
        }
        let candidate = held.isEmpty ? bytes : (held + bytes)
        held.removeAll(keepingCapacity: true)

        var waiting = false
        var remainingNested: [Int] = []
        remainingNested.reserveCapacity(nested.count)
        for offset in nested {
            guard offset < candidate.count else { continue }
            let end = min(candidate.count, offset + liveScaleFrameLimit)
            let tail = Array(candidate[offset..<end])
            if tail.count >= 2 && tail[1] != second { continue }
            if tail.count < prefixSize {
                waiting = true
                remainingNested.append(offset)
                continue
            }
            let total = totalSize(tail)
            if total < prefixSize + 1 || total > liveScaleFrameLimit { continue }
            if tail.count < total {
                waiting = true
                remainingNested.append(offset)
                continue
            }
            if isValid(Array(tail.prefix(total))) {
                ambiguous = true
            }
        }
        nested = remainingNested

        if ambiguous || (waiting && candidate.count >= liveScaleFrameLimit * 2) {
            ambiguous = true
            nested.removeAll()
            return candidate
        }
        if waiting {
            held = candidate
            return nil
        }
        if !hasPending || candidate.isEmpty || candidate[0] != first {
            return candidate
        }
        if candidate.count >= 2 && candidate[1] != second {
            return candidate
        }
        let required = candidate.count < prefixSize ? prefixSize : totalSize(candidate)
        if candidate.count >= prefixSize && (required < prefixSize + 1 || required > liveScaleFrameLimit) {
            return candidate
        }
        if candidate.count < required {
            held = candidate
            return nil
        }
        return candidate
    }

    func reset() {
        ambiguous = false
        nested.removeAll()
        held.removeAll()
    }
}

private final class LegacyLiveFrameStream<T: Equatable & Sendable> {
    private let first: UInt8
    private let second: UInt8
    private let prefixSize: Int
    private let totalSize: ([UInt8]) -> Int
    private let decode: ([UInt8]) -> DecodeResult<T>
    private let checksumError: String?
    private let boundaryResync: Bool
    private var onBoundaryResync: (() -> Void)?

    private var buffer = [UInt8](repeating: 0, count: liveScaleFrameLimit)
    private var size = 0
    private let candidate: NotificationBoundaryCandidate

    init(
        first: UInt8,
        second: UInt8,
        prefixSize: Int,
        totalSize: @escaping ([UInt8]) -> Int,
        decode: @escaping ([UInt8]) -> DecodeResult<T>,
        checksumError: String? = nil,
        boundaryResync: Bool = false,
        onBoundaryResync: (() -> Void)? = nil
    ) {
        self.first = first
        self.second = second
        self.prefixSize = prefixSize
        self.totalSize = totalSize
        self.decode = decode
        self.checksumError = checksumError
        self.boundaryResync = boundaryResync
        self.onBoundaryResync = onBoundaryResync
        self.candidate = NotificationBoundaryCandidate(
            first: first,
            second: second,
            prefixSize: prefixSize,
            totalSize: totalSize,
            isValid: { frame in
                if case .invalid = decode(frame) { return false }
                return true
            }
        )
    }

    func setOnBoundaryResync(_ handler: (() -> Void)?) {
        onBoundaryResync = handler
    }

    func reset() {
        size = 0
        candidate.reset()
    }

    func feed(_ bytes: [UInt8]) -> [DecodeResult<T>] {
        let incoming: [UInt8]
        if checksumError != nil {
            guard let prepared = candidate.prepare(hasPending: size > 0, bytes: bytes) else { return [] }
            incoming = prepared
        } else {
            incoming = bytes
        }

        if checksumError != nil && candidate.ambiguous {
            size = 0
            return [.invalid("Ambiguous scale notification boundary", ByteFrame(incoming))]
        }
        if let checksumError {
            switch notificationBoundary(
                pending: Array(buffer[0..<size]),
                incoming: incoming,
                prefixSize: prefixSize,
                first: first,
                second: second,
                totalSize: totalSize,
                decode: decode,
                checksumError: checksumError
            ) {
            case .resync:
                size = 0
            case .ambiguous:
                size = 0
                return [.invalid("Ambiguous scale notification boundary", ByteFrame(incoming))]
            case .continue:
                break
            }
        }

        if boundaryResync && size >= prefixSize && bytes.count >= prefixSize &&
            bytes[0] == first && bytes[1] == second {
            let pendingTotal = totalSize(Array(buffer[0..<prefixSize]))
            let newTotal = totalSize(Array(bytes.prefix(prefixSize)))
            if pendingTotal >= prefixSize + 1 && pendingTotal <= liveScaleFrameLimit &&
                size < pendingTotal && size + bytes.count >= pendingTotal &&
                newTotal >= prefixSize + 1 && newTotal <= liveScaleFrameLimit &&
                bytes.count >= newTotal {
                let joined = Array(buffer[0..<size]) + Array(bytes.prefix(pendingTotal - size))
                if case .invalid(let reason, _) = decode(joined),
                   reason == "DiFluid checksum mismatch" {
                    let freshResult = decode(Array(bytes.prefix(newTotal)))
                    if case .invalid = freshResult {
                        // Do not discard pending bytes for a corrupt fresh frame.
                    } else {
                        size = 0
                        onBoundaryResync?()
                    }
                }
            }
        }

        var results: [DecodeResult<T>] = []
        for byte in incoming {
            buffer[size] = byte
            size += 1
            while size > 0 {
                if buffer[0] != first { discard(1); continue }
                if size < 2 { break }
                if buffer[1] != second { discard(1); continue }
                if size < prefixSize { break }
                let total = totalSize(Array(buffer[0..<prefixSize]))
                if total < prefixSize + 1 || total > liveScaleFrameLimit {
                    results.append(.invalid(
                        "Legacy live scale length exceeds frame bounds",
                        ByteFrame(Array(buffer[0..<prefixSize]))
                    ))
                    discard(1)
                    continue
                }
                if size < total { break }
                let frame = Array(buffer[0..<total])
                let result = decode(frame)
                results.append(result)
                if case .invalid = result {
                    discard(1)
                } else {
                    discard(total)
                }
            }
        }
        return results
    }

    private func discard(_ count: Int) {
        let remaining = size - count
        if remaining > 0 {
            buffer.replaceSubrange(0..<remaining, with: buffer[count..<size])
        }
        size = remaining
    }
}

public final class FelicitaStreamDecoder {
    private let stream = LegacyLiveFrameStream<FelicitaNotification>(
        first: 0x01,
        second: 0x02,
        prefixSize: 2,
        totalSize: { _ in 18 },
        decode: FelicitaNotificationCodec.decode
    )

    public init() {}

    public func feed(_ bytes: [UInt8]) -> [DecodeResult<FelicitaNotification>] {
        stream.feed(bytes)
    }

    public func reset() {
        stream.reset()
    }
}

public final class AcaiaStreamDecoder {
    private let stream = LegacyLiveFrameStream<AcaiaMessage>(
        first: 0xEF,
        second: 0xDD,
        prefixSize: 4,
        totalSize: { $0[3] > 0 ? Int($0[3]) + 5 : 0 },
        decode: AcaiaCodec.decode,
        checksumError: "Acaia checksum mismatch"
    )

    public init() {}

    public func feed(_ bytes: [UInt8]) -> [DecodeResult<AcaiaMessage>] {
        stream.feed(bytes)
    }

    public func reset() {
        stream.reset()
    }
}

public final class DiFluidStreamDecoder {
    private let stream: LegacyLiveFrameStream<DiFluidMessage>

    public init(onBoundaryResync: (() -> Void)? = nil) {
        self.stream = LegacyLiveFrameStream<DiFluidMessage>(
            first: 0xDF,
            second: 0xDF,
            prefixSize: 5,
            totalSize: { Int($0[4]) + 6 },
            decode: DiFluidCodec.decode,
            boundaryResync: true,
            onBoundaryResync: onBoundaryResync
        )
    }

    public func feed(_ bytes: [UInt8]) -> [DecodeResult<DiFluidMessage>] {
        stream.feed(bytes)
    }

    public func reset() {
        stream.reset()
    }
}

public final class TimemoreStreamDecoder {
    private var buffer = [UInt8](repeating: 0, count: TimemoreCodec.maxFrameSize)
    private var size = 0
    private let candidate = NotificationBoundaryCandidate(
        first: 0xA5,
        second: 0x5A,
        prefixSize: 6,
        totalSize: { ByteFrame.u16BE($0, at: 4) + 8 },
        isValid: { frame in
            if case .invalid = TimemoreCodec.decode(frame) { return false }
            return true
        }
    )

    public init() {}

    public func reset() {
        size = 0
        candidate.reset()
    }

    public func feed(_ bytes: [UInt8]) -> [DecodeResult<TimemoreMessage>] {
        guard let incoming = candidate.prepare(hasPending: size > 0, bytes: bytes) else { return [] }
        if candidate.ambiguous {
            size = 0
            return [.invalid("Ambiguous scale notification boundary", ByteFrame(incoming))]
        }
        switch notificationBoundary(
            pending: Array(buffer[0..<size]),
            incoming: incoming,
            prefixSize: 6,
            first: 0xA5,
            second: 0x5A,
            totalSize: { ByteFrame.u16BE($0, at: 4) + 8 },
            decode: TimemoreCodec.decode,
            checksumError: "TIMEMORE CRC mismatch"
        ) {
        case .resync:
            size = 0
        case .ambiguous:
            size = 0
            return [.invalid("Ambiguous scale notification boundary", ByteFrame(incoming))]
        case .continue:
            break
        }

        var results: [DecodeResult<TimemoreMessage>] = []
        for byte in incoming {
            buffer[size] = byte
            size += 1
            while size > 0 {
                if buffer[0] != 0xA5 { discard(1); continue }
                if size < 2 { break }
                if buffer[1] != 0x5A { discard(1); continue }
                if size < 6 { break }
                let total = ByteFrame.u16BE(buffer, at: 4) + 8
                if total > buffer.count {
                    results.append(.invalid(
                        "TIMEMORE frame exceeds 256 bytes",
                        ByteFrame(Array(buffer[0..<6]))
                    ))
                    discard(1)
                    continue
                }
                if size < total { break }
                let result = TimemoreCodec.decode(Array(buffer[0..<total]))
                results.append(result)
                if case .invalid = result {
                    discard(1)
                } else {
                    discard(total)
                }
            }
        }
        return results
    }

    private func discard(_ count: Int) {
        let remaining = size - count
        if remaining > 0 {
            buffer.replaceSubrange(0..<remaining, with: buffer[count..<size])
        }
        size = remaining
    }
}

private enum ScaleGattUUIDs {
    static let bookooService = "00000ffe-0000-1000-8000-00805f9b34fb"
    static let bookooWrite = "0000ff12-0000-1000-8000-00805f9b34fb"
    static let bookooNotify = "0000ff11-0000-1000-8000-00805f9b34fb"

    static let felicitaService = "0000ffe0-0000-1000-8000-00805f9b34fb"
    static let felicitaChar = "0000ffe1-0000-1000-8000-00805f9b34fb"

    static let timemoreService = "0000fff0-0000-1000-8000-00805f9b34fb"
    static let timemoreWrite = "0000fff2-0000-1000-8000-00805f9b34fb"
    static let timemoreNotify = "0000fff1-0000-1000-8000-00805f9b34fb"

    static let timemoreLegacyService = "0000181d-0000-1000-8000-00805f9b34fb"
    static let timemoreLegacyNotify = "00002a9d-0000-1000-8000-00805f9b34fb"

    static let acaiaAService = "00001820-0000-1000-8000-00805f9b34fb"
    static let acaiaAChar = "00002a80-0000-1000-8000-00805f9b34fb"

    static let acaiaAPService = "49535343-fe7d-4ae5-8fa9-9fafd205e455"
    static let acaiaAPWrite = "49535343-8841-43f4-a8d4-ecbe34729bb3"
    static let acaiaAPNotify = "49535343-1e4d-4bd9-ba61-23c647249616"

    static let difluidEEService = "000000ee-0000-1000-8000-00805f9b34fb"
    static let difluidDDService = "000000dd-0000-1000-8000-00805f9b34fb"
    static let difluidNotify = "0000aa01-0000-1000-8000-00805f9b34fb"
    static let difluidWrite = "0000aa02-0000-1000-8000-00805f9b34fb"
}

/// Canonicalizes 16-bit (`"1820"`), 32-bit (`"00001820"`), and hyphenated 128-bit Bluetooth UUIDs
/// into lowercase 128-bit form. Rejects malformed, non-hex, or whitespace-padded strings.
public enum ScaleBluetoothUUID {
    private static let sigBaseSuffix = "-0000-1000-8000-00805f9b34fb"

    public static func canonical(_ raw: String) -> String? {
        let utf8 = Array(raw.utf8)
        func isHex(_ byte: UInt8) -> Bool {
            (0x30...0x39).contains(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte)
        }
        func lowercasedASCII(_ bytes: [UInt8]) -> String {
            String(decoding: bytes.map { (0x41...0x5A).contains($0) ? $0 + 32 : $0 }, as: UTF8.self)
        }

        switch utf8.count {
        case 4:
            guard utf8.allSatisfy(isHex) else { return nil }
            return "0000\(lowercasedASCII(utf8))\(sigBaseSuffix)"
        case 8:
            guard utf8.allSatisfy(isHex) else { return nil }
            return "\(lowercasedASCII(utf8))\(sigBaseSuffix)"
        case 36:
            for (index, byte) in utf8.enumerated() {
                if index == 8 || index == 13 || index == 18 || index == 23 {
                    guard byte == 0x2D else { return nil }
                } else {
                    guard isHex(byte) else { return nil }
                }
            }
            return lowercasedASCII(utf8)
        default:
            return nil
        }
    }
}

private func isAllowedScaleWrite(
    binding: ScaleGattBinding?,
    serviceUUID: String,
    characteristicUUID: String,
    bytes: [UInt8],
    withResponse: Bool,
    allowedFrames: [ByteFrame]
) -> Bool {
    guard let binding, let writeUUID = binding.writeUUID else { return false }
    if binding.writeMode == .withoutResponse && withResponse { return false }
    guard let canonService = ScaleBluetoothUUID.canonical(serviceUUID),
          let canonChar = ScaleBluetoothUUID.canonical(characteristicUUID),
          let bindingService = ScaleBluetoothUUID.canonical(binding.serviceUUID),
          let bindingWrite = ScaleBluetoothUUID.canonical(writeUUID),
          canonService == bindingService,
          canonChar == bindingWrite else {
        return false
    }
    return allowedFrames.contains { $0.bytes == bytes }
}

private final class StatelessScaleStreamDecoder: ScaleStreamDecoder {
    private let handler: ([UInt8], Int64) -> ScaleDecodeBatch

    init(_ handler: @escaping ([UInt8], Int64) -> ScaleDecodeBatch) {
        self.handler = handler
    }

    func feed(_ bytes: [UInt8], receivedAtMs: Int64) -> ScaleDecodeBatch {
        handler(bytes, receivedAtMs)
    }

    func reset() {}
}

private final class FelicitaAdapterStreamDecoder: ScaleStreamDecoder {
    private let stream = FelicitaStreamDecoder()
    private let batteryStabilizer = FelicitaBatteryStabilizer()
    private let evidence: ScaleEvidence

    init(evidence: ScaleEvidence) {
        self.evidence = evidence
    }

    func feed(_ bytes: [UInt8], receivedAtMs: Int64) -> ScaleDecodeBatch {
        var results: [DecodeResult<ScaleObservation>] = []
        var events: [ScaleProtocolEvent] = []
        var latest: DecodeResult<ScaleObservation> = .unknown(ByteFrame(bytes))
        for decoded in stream.feed(bytes) {
            switch decoded {
            case .valid(let notification):
                if notification.unit == .gram {
                    let battery = batteryStabilizer.update(rawByte: notification.rawBatteryByte)
                    let obs = ScaleObservation(
                        hundredthsGram: notification.signedHundredths,
                        hundredthsGramPerSecond: nil,
                        batteryPercent: battery,
                        unitVerified: true,
                        raw: notification.raw,
                        evidence: evidence,
                        receivedAtMs: receivedAtMs
                    )
                    latest = .valid(obs)
                    results.append(latest)
                } else {
                    batteryStabilizer.reset()
                    latest = .unknown(notification.raw)
                    results.append(latest)
                    events.append(.readingInvalidated)
                }
            case .invalid(let reason, let raw):
                batteryStabilizer.reset()
                latest = .invalid(reason, raw)
                results.append(latest)
                events.append(.readingInvalidated)
            case .unknown(let raw):
                batteryStabilizer.reset()
                latest = .unknown(raw)
                results.append(latest)
                events.append(.readingInvalidated)
            }
        }
        return ScaleDecodeBatch(results: results, events: events, latest: latest)
    }

    func reset() {
        stream.reset()
        batteryStabilizer.reset()
    }
}

private final class TimemoreAdapterStreamDecoder: ScaleStreamDecoder {
    private let stream = TimemoreStreamDecoder()
    private let requiresUnitReadback: Bool
    private var gramsConfirmed: Bool
    private var battery: Int?

    init(requiresUnitReadback: Bool) {
        self.requiresUnitReadback = requiresUnitReadback
        self.gramsConfirmed = !requiresUnitReadback
    }

    func feed(_ bytes: [UInt8], receivedAtMs: Int64) -> ScaleDecodeBatch {
        var results: [DecodeResult<ScaleObservation>] = []
        var events: [ScaleProtocolEvent] = []
        var latest: DecodeResult<ScaleObservation> = .unknown(ByteFrame(bytes))
        var tareAck: Bool?

        for decoded in stream.feed(bytes) {
            switch decoded {
            case .valid(let message):
                switch message {
                case .unit(let unit):
                    gramsConfirmed = unit.unit == 0
                    if !gramsConfirmed {
                        latest = .unknown(unit.raw)
                        results.append(latest)
                        events.append(.readingInvalidated)
                    }
                case .battery(let bat):
                    battery = (0...100).contains(bat.percent) ? bat.percent : nil
                case .weight(let weight):
                    if !gramsConfirmed {
                        latest = .unknown(weight.raw)
                        results.append(latest)
                    } else if weight.overloaded {
                        events.append(.readingInvalidated)
                        latest = .invalid("Timemore scale overload", weight.raw)
                        results.append(latest)
                    } else {
                        latest = .valid(ScaleObservation(
                            hundredthsGram: weight.hundredthsGram,
                            hundredthsGramPerSecond: weight.flowHundredths,
                            batteryPercent: battery,
                            unitVerified: true,
                            raw: weight.raw,
                            evidence: .documentedTransport,
                            receivedAtMs: receivedAtMs
                        ))
                        results.append(latest)
                    }
                case .ack(let ack):
                    if ack.command == 0x0D {
                        latest = .unknown(ack.raw)
                        results.append(latest)
                        if tareAck != false {
                            tareAck = ack.success
                        }
                    }
                    if !ack.success {
                        if ack.command == 0x06 {
                            gramsConfirmed = false
                            events.append(.readingInvalidated)
                        }
                        latest = .invalid("Timemore command \(ack.command) rejected", ack.raw)
                        results.append(latest)
                    }
                }
            case .invalid(let reason, let raw):
                let ambiguous = reason == "Ambiguous scale notification boundary"
                if ambiguous || (raw.count >= 4 && raw.bytes[3] == 0x06) {
                    gramsConfirmed = false
                }
                if ambiguous || (raw.count >= 4 && raw.bytes[3] == 0x05) {
                    battery = nil
                }
                events.append(.readingInvalidated)
                latest = .invalid(reason, raw)
                results.append(latest)
            case .unknown(let raw):
                if case .valid = latest {
                    // Keep valid observation when followed by an unknown frame.
                } else {
                    latest = .unknown(raw)
                }
                results.append(.unknown(raw))
            }
        }
        if let tareAck {
            events.append(.tareAcknowledgement(tareAck))
        }
        return ScaleDecodeBatch(results: results, events: events, latest: latest)
    }

    func reset() {
        stream.reset()
        gramsConfirmed = !requiresUnitReadback
        battery = nil
    }
}

private final class AcaiaAdapterStreamDecoder: ScaleStreamDecoder {
    private let stream = AcaiaStreamDecoder()
    private var gramsConfirmed = false
    private var battery: Int?

    func feed(_ bytes: [UInt8], receivedAtMs: Int64) -> ScaleDecodeBatch {
        var results: [DecodeResult<ScaleObservation>] = []
        var events: [ScaleProtocolEvent] = []
        var latest: DecodeResult<ScaleObservation> = .unknown(ByteFrame(bytes))

        for decoded in stream.feed(bytes) {
            switch decoded {
            case .valid(let message):
                switch message {
                case .unit(let unit):
                    gramsConfirmed = unit.unit == 0 || unit.unit == 2
                    battery = unit.batteryPercent
                    if gramsConfirmed {
                        events.append(.unitConfirmed)
                    } else {
                        latest = .unknown(unit.raw)
                        results.append(latest)
                        events.append((unit.unit == 1 || unit.unit == 5) ? .nonGramUnit("oz") : .readingInvalidated)
                    }
                case .battery(let bat):
                    battery = bat.batteryPercent
                case .weight(let weight):
                    if weight.batteryPresent {
                        battery = weight.batteryPercent
                    }
                    if gramsConfirmed {
                        latest = .valid(ScaleObservation(
                            hundredthsGram: weight.hundredths,
                            hundredthsGramPerSecond: nil,
                            batteryPercent: battery,
                            unitVerified: true,
                            raw: weight.raw,
                            evidence: .documentedTransport,
                            receivedAtMs: receivedAtMs
                        ))
                        results.append(latest)
                    } else {
                        latest = .unknown(weight.raw)
                        results.append(latest)
                    }
                }
            case .invalid(let reason, let raw):
                gramsConfirmed = false
                battery = nil
                latest = .invalid(reason, raw)
                results.append(latest)
                events.append(.readingInvalidated)
            case .unknown:
                break
            }
        }
        return ScaleDecodeBatch(results: results, events: events, latest: latest)
    }

    func reset() {
        stream.reset()
        gramsConfirmed = false
        battery = nil
    }
}

private final class DiFluidAdapterStreamDecoder: ScaleStreamDecoder {
    private var stream: DiFluidStreamDecoder!
    private var pendingEvents: [ScaleProtocolEvent] = []
    private var gramsConfirmed = false
    private var battery: Int?

    init() {
        self.stream = DiFluidStreamDecoder { [weak self] in
            self?.pendingEvents.append(.frameBoundaryResynchronized)
        }
    }

    func feed(_ bytes: [UInt8], receivedAtMs: Int64) -> ScaleDecodeBatch {
        pendingEvents.removeAll(keepingCapacity: true)
        var results: [DecodeResult<ScaleObservation>] = []
        var latest: DecodeResult<ScaleObservation> = .unknown(ByteFrame(bytes))
        let decodedFrames = stream.feed(bytes)
        var events = pendingEvents
        pendingEvents.removeAll(keepingCapacity: true)

        func invalidate(_ raw: ByteFrame) {
            latest = .unknown(raw)
            results.append(latest)
            events.append(.readingInvalidated)
        }

        func emitWeight(_ hundredths: Int, raw: ByteFrame) {
            latest = .valid(ScaleObservation(
                hundredthsGram: hundredths,
                hundredthsGramPerSecond: nil,
                batteryPercent: battery,
                unitVerified: true,
                raw: raw,
                evidence: .documentedTransport,
                receivedAtMs: receivedAtMs
            ))
            results.append(latest)
        }

        for decoded in decodedFrames {
            switch decoded {
            case .valid(let message):
                switch message {
                case .weight(let weight):
                    emitWeight(weight.hundredths, raw: weight.raw)
                case .unitlessWeight(let weight):
                    if gramsConfirmed {
                        emitWeight(weight.hundredths, raw: weight.raw)
                    } else {
                        invalidate(weight.raw)
                    }
                case .unit(let unit):
                    gramsConfirmed = unit.unit == 0
                    if !gramsConfirmed {
                        invalidate(unit.raw)
                    }
                case .deviceStatus(let status):
                    battery = (0...100).contains(status.batteryPercent) ? status.batteryPercent : nil
                }
            case .invalid(let reason, let raw):
                gramsConfirmed = false
                let b = raw.bytes
                let boundaryError = reason == "Legacy live scale length exceeds frame bounds"
                    || reason == "Ambiguous scale notification boundary"
                if boundaryError || (b.count >= 4 && b[0] == 0xDF && b[1] == 0xDF && b[2] == 3 && b[3] == 5) {
                    battery = nil
                }
                latest = .invalid(reason, raw)
                results.append(latest)
                events.append(.readingInvalidated)
            case .unknown:
                break
            }
        }
        return ScaleDecodeBatch(results: results, events: events, latest: latest)
    }

    func reset() {
        stream.reset()
        pendingEvents.removeAll()
        gramsConfirmed = false
        battery = nil
    }
}

public struct BookooScaleAdapter: ScaleProtocolAdapter {
    public let id = "bookoo"
    public let evidence: ScaleEvidence = .verifiedTransport
    public let capabilities = ScaleObservationDecoder.bookooCapabilities
    public let binding: ScaleGattBinding? = ScaleGattBinding(
        serviceUUID: ScaleGattUUIDs.bookooService,
        writeUUID: ScaleGattUUIDs.bookooWrite,
        notifyUUID: ScaleGattUUIDs.bookooNotify
    )
    public var initializationCommands: [TimedCommand] { BookooScaleCodec.initializationCommands() }
    public var tareCommand: EncodedCommand? { BookooScaleCodec.tare() }

    public init() {}

    public func makeStreamDecoder() -> any ScaleStreamDecoder {
        StatelessScaleStreamDecoder { bytes, at in
            let decoded = BookooScaleCodec.decode(bytes)
            switch decoded {
            case .valid(let sample):
                let obs = ScaleObservation(
                    hundredthsGram: sample.weightHundredthsGram,
                    hundredthsGramPerSecond: sample.deviceFlowHundredths,
                    batteryPercent: sample.batteryPercent,
                    unitVerified: true,
                    raw: sample.raw,
                    evidence: .verifiedTransport,
                    receivedAtMs: at
                )
                return ScaleDecodeBatch(results: [.valid(obs)], events: [], latest: .valid(obs))
            case .invalid(let reason, let raw):
                return ScaleDecodeBatch(results: [.invalid(reason, raw)], events: [], latest: .invalid(reason, raw))
            case .unknown(let raw):
                return ScaleDecodeBatch(results: [.unknown(raw)], events: [], latest: .unknown(raw))
            }
        }
    }

    public func permitsWrite(serviceUUID: String, characteristicUUID: String, bytes: [UInt8], withResponse: Bool) -> Bool {
        let allowed = initializationCommands.map(\.frame) + (tareCommand.map { [$0.frame] } ?? [])
        return isAllowedScaleWrite(binding: binding, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, bytes: bytes, withResponse: withResponse, allowedFrames: allowed)
    }
}

public struct BookooUltraLegacyScaleAdapter: ScaleProtocolAdapter {
    public let id = "bookoo-ultra-legacy"
    public let evidence: ScaleEvidence = .documentedTransport
    public let capabilities = ScaleCapabilities(
        weight: true,
        tare: true,
        deviceFlow: true,
        battery: true,
        validatedWeightControl: false,
        protocolSupportedWeightControl: true,
        automaticTare: true,
        softwareTare: false,
        requiresUnitReadback: false,
        requiresTareAck: false,
        readOnlyTransport: false
    )
    public let binding: ScaleGattBinding? = ScaleGattBinding(
        serviceUUID: ScaleGattUUIDs.bookooService,
        writeUUID: ScaleGattUUIDs.bookooWrite,
        notifyUUID: ScaleGattUUIDs.bookooNotify
    )
    public var initializationCommands: [TimedCommand] { BookooScaleCodec.initializationCommands() }
    public var tareCommand: EncodedCommand? { BookooScaleCodec.tare() }

    public init() {}

    public func makeStreamDecoder() -> any ScaleStreamDecoder {
        StatelessScaleStreamDecoder { bytes, at in
            switch BookooScaleCodec.decode(bytes) {
            case .valid(let sample):
                let obs = ScaleObservation(
                    hundredthsGram: sample.weightHundredthsGram,
                    hundredthsGramPerSecond: sample.deviceFlowHundredths,
                    batteryPercent: sample.batteryPercent,
                    unitVerified: true,
                    raw: sample.raw,
                    evidence: .documentedTransport,
                    receivedAtMs: at
                )
                return ScaleDecodeBatch(results: [.valid(obs)], events: [], latest: .valid(obs))
            case .invalid(let reason, let raw):
                return ScaleDecodeBatch(results: [.invalid(reason, raw)], events: [.readingInvalidated], latest: .invalid(reason, raw))
            case .unknown(let raw):
                return ScaleDecodeBatch(results: [.unknown(raw)], events: [], latest: .unknown(raw))
            }
        }
    }

    public func permitsWrite(serviceUUID: String, characteristicUUID: String, bytes: [UInt8], withResponse: Bool) -> Bool {
        let allowed = initializationCommands.map(\.frame) + (tareCommand.map { [$0.frame] } ?? [])
        return isAllowedScaleWrite(binding: binding, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, bytes: bytes, withResponse: withResponse, allowedFrames: allowed)
    }
}

public struct FelicitaLegacyScaleAdapter: ScaleProtocolAdapter {
    public let id = "felicita-ascii-legacy"
    public let evidence: ScaleEvidence = .documentedTransport
    public let capabilities = ScaleCapabilities(
        weight: true,
        tare: true,
        deviceFlow: false,
        battery: true,
        validatedWeightControl: false,
        protocolSupportedWeightControl: true,
        automaticTare: true,
        softwareTare: false,
        requiresUnitReadback: false,
        requiresTareAck: false,
        readOnlyTransport: false
    )
    public let binding: ScaleGattBinding? = ScaleGattBinding(
        serviceUUID: ScaleGattUUIDs.felicitaService,
        writeUUID: ScaleGattUUIDs.felicitaChar,
        notifyUUID: ScaleGattUUIDs.felicitaChar
    )
    public let initializationCommands: [TimedCommand] = []
    public var tareCommand: EncodedCommand? { FelicitaLiveCodec.tare() }

    public init() {}

    public func makeStreamDecoder() -> any ScaleStreamDecoder {
        FelicitaAdapterStreamDecoder(evidence: .documentedTransport)
    }

    public func permitsWrite(serviceUUID: String, characteristicUUID: String, bytes: [UInt8], withResponse: Bool) -> Bool {
        let allowed = tareCommand.map { [$0.frame] } ?? []
        return isAllowedScaleWrite(binding: binding, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, bytes: bytes, withResponse: withResponse, allowedFrames: allowed)
    }
}

public struct FelicitaReadOnlyScaleAdapter: ScaleProtocolAdapter {
    public let id = "felicita-ascii-read-only"
    public let evidence: ScaleEvidence = .liveReadOnly
    public let capabilities = ScaleCapabilities(
        weight: true,
        tare: false,
        deviceFlow: false,
        battery: true,
        validatedWeightControl: false,
        protocolSupportedWeightControl: false,
        automaticTare: false,
        softwareTare: true,
        requiresUnitReadback: false,
        requiresTareAck: false,
        readOnlyTransport: true
    )
    public let binding: ScaleGattBinding? = ScaleGattBinding(
        serviceUUID: ScaleGattUUIDs.felicitaService,
        writeUUID: nil,
        notifyUUID: ScaleGattUUIDs.felicitaChar
    )
    public let initializationCommands: [TimedCommand] = []
    public let tareCommand: EncodedCommand? = nil

    public init() {}

    public func makeStreamDecoder() -> any ScaleStreamDecoder {
        FelicitaAdapterStreamDecoder(evidence: .liveReadOnly)
    }

    public func permitsWrite(serviceUUID: String, characteristicUUID: String, bytes: [UInt8], withResponse: Bool) -> Bool {
        false
    }
}

public struct TimemoreScaleAdapter: ScaleProtocolAdapter {
    public let id: String
    public let evidence: ScaleEvidence = .documentedTransport
    public let capabilities: ScaleCapabilities
    public let binding: ScaleGattBinding? = ScaleGattBinding(
        serviceUUID: ScaleGattUUIDs.timemoreService,
        writeUUID: ScaleGattUUIDs.timemoreWrite,
        notifyUUID: ScaleGattUUIDs.timemoreNotify,
        writeMode: .withoutResponse,
        preferredMtu: nil,
        subscribeTimeoutMs: 35_000
    )
    private let requiresUnitReadback: Bool
    private let isEspro: Bool

    public init(id: String, requiresUnitReadback: Bool, isEspro: Bool = false) {
        self.id = id
        self.requiresUnitReadback = requiresUnitReadback
        self.isEspro = isEspro
        self.capabilities = ScaleCapabilities(
            weight: true,
            tare: true,
            deviceFlow: true,
            battery: true,
            validatedWeightControl: false,
            protocolSupportedWeightControl: true,
            automaticTare: true,
            softwareTare: false,
            requiresUnitReadback: requiresUnitReadback,
            requiresTareAck: true,
            readOnlyTransport: false
        )
    }

    public var initializationCommands: [TimedCommand] {
        if isEspro {
            return [TimedCommand(delayMs: 500, frame: TimemoreCodec.readBattery().frame)]
        }
        return [
            TimedCommand(delayMs: 0, frame: TimemoreCodec.setGrams().frame),
            TimedCommand(delayMs: 200, frame: TimemoreCodec.readUnit().frame),
            TimedCommand(delayMs: 400, frame: TimemoreCodec.readBattery().frame),
        ]
    }

    public var tareCommand: EncodedCommand? {
        isEspro ? TimemoreCodec.tareEspro() : TimemoreCodec.tare()
    }

    public func makeStreamDecoder() -> any ScaleStreamDecoder {
        TimemoreAdapterStreamDecoder(requiresUnitReadback: requiresUnitReadback)
    }

    public func permitsWrite(serviceUUID: String, characteristicUUID: String, bytes: [UInt8], withResponse: Bool) -> Bool {
        let allowed = initializationCommands.map(\.frame) + (tareCommand.map { [$0.frame] } ?? [])
        return isAllowedScaleWrite(binding: binding, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, bytes: bytes, withResponse: withResponse, allowedFrames: allowed)
    }
}

public struct TimemoreLegacyReadOnlyScaleAdapter: ScaleProtocolAdapter {
    public let id = "timemore-legacy-read-only"
    public let evidence: ScaleEvidence = .liveReadOnly
    public let capabilities = ScaleCapabilities(
        weight: true,
        tare: false,
        deviceFlow: false,
        battery: false,
        validatedWeightControl: false,
        protocolSupportedWeightControl: false,
        automaticTare: false,
        softwareTare: true,
        requiresUnitReadback: false,
        requiresTareAck: false,
        readOnlyTransport: true
    )
    public let binding: ScaleGattBinding? = ScaleGattBinding(
        serviceUUID: ScaleGattUUIDs.timemoreLegacyService,
        writeUUID: nil,
        notifyUUID: ScaleGattUUIDs.timemoreLegacyNotify
    )
    public let initializationCommands: [TimedCommand] = []
    public let tareCommand: EncodedCommand? = nil

    public init() {}

    public func makeStreamDecoder() -> any ScaleStreamDecoder {
        StatelessScaleStreamDecoder { bytes, at in
            switch TimemoreLegacyCodec.decode(bytes) {
            case .valid(let sample):
                let obs = ScaleObservation(
                    hundredthsGram: sample.hundredthsGram,
                    hundredthsGramPerSecond: nil,
                    batteryPercent: nil,
                    unitVerified: false,
                    raw: sample.raw,
                    secondaryHundredthsGram: sample.secondaryHundredthsGram,
                    evidence: .liveReadOnly,
                    receivedAtMs: at
                )
                return ScaleDecodeBatch(results: [.valid(obs)], events: [], latest: .valid(obs))
            case .invalid(let reason, let raw):
                return ScaleDecodeBatch(results: [.invalid(reason, raw)], events: [], latest: .invalid(reason, raw))
            case .unknown(let raw):
                return ScaleDecodeBatch(results: [.unknown(raw)], events: [], latest: .unknown(raw))
            }
        }
    }

    public func permitsWrite(serviceUUID: String, characteristicUUID: String, bytes: [UInt8], withResponse: Bool) -> Bool {
        false
    }
}

public struct AcaiaScaleAdapter: ScaleProtocolAdapter {
    public let variant: AcaiaVariant
    public let id: String
    public let evidence: ScaleEvidence = .documentedTransport
    public let capabilities = ScaleCapabilities(
        weight: true,
        tare: true,
        deviceFlow: false,
        battery: true,
        validatedWeightControl: false,
        protocolSupportedWeightControl: true,
        automaticTare: true,
        softwareTare: false,
        requiresUnitReadback: true,
        requiresTareAck: false,
        readOnlyTransport: false
    )
    public let binding: ScaleGattBinding?

    public init(variant: AcaiaVariant, id: String) {
        self.variant = variant
        self.id = id
        if variant == .a {
            self.binding = ScaleGattBinding(
                serviceUUID: ScaleGattUUIDs.acaiaAService,
                writeUUID: ScaleGattUUIDs.acaiaAChar,
                notifyUUID: ScaleGattUUIDs.acaiaAChar,
                writeMode: .withResponse,
                preferredMtu: nil,
                subscribeTimeoutMs: 5_000
            )
        } else {
            self.binding = ScaleGattBinding(
                serviceUUID: ScaleGattUUIDs.acaiaAPService,
                writeUUID: ScaleGattUUIDs.acaiaAPWrite,
                notifyUUID: ScaleGattUUIDs.acaiaAPNotify,
                writeMode: .preferWithoutResponse,
                preferredMtu: 247,
                subscribeTimeoutMs: 5_000
            )
        }
    }

    public var initializationCommands: [TimedCommand] {
        if variant == .a {
            return [
                TimedCommand(delayMs: 500, frame: AcaiaCodec.identify(.a).frame),
                TimedCommand(delayMs: 1_000, frame: AcaiaCodec.subscribe(.a).frame),
                TimedCommand(delayMs: 1_200, frame: AcaiaCodec.heartbeat().frame),
            ]
        }
        return [
            TimedCommand(delayMs: 300, frame: AcaiaCodec.identify(.ap).frame),
            TimedCommand(delayMs: 600, frame: AcaiaCodec.subscribe(.a).frame),
            TimedCommand(delayMs: 1_500, frame: AcaiaCodec.identify(.a).frame),
            TimedCommand(delayMs: 1_800, frame: AcaiaCodec.subscribe(.a).frame),
        ]
    }

    public var heartbeat: ScaleHeartbeat? {
        ScaleHeartbeat(command: AcaiaCodec.heartbeat(), intervalMs: 4_500)
    }

    public var statusQueryCommand: EncodedCommand? {
        variant == .ap ? AcaiaCodec.getSettings() : nil
    }

    public var streamRevivalCommands: [EncodedCommand] {
        variant == .ap ? [AcaiaCodec.identify(.ap), AcaiaCodec.subscribe(.a)] : []
    }

    public var tareCommand: EncodedCommand? {
        variant == .a ? AcaiaCodec.tare() : AcaiaCodec.tarePyxis()
    }

    public func makeStreamDecoder() -> any ScaleStreamDecoder {
        AcaiaAdapterStreamDecoder()
    }

    public func permitsWrite(serviceUUID: String, characteristicUUID: String, bytes: [UInt8], withResponse: Bool) -> Bool {
        var allowed = initializationCommands.map(\.frame) + streamRevivalCommands.map(\.frame)
        if let tare = tareCommand { allowed.append(tare.frame) }
        if let hb = heartbeat { allowed.append(hb.command.frame) }
        if let sq = statusQueryCommand { allowed.append(sq.frame) }
        return isAllowedScaleWrite(binding: binding, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, bytes: bytes, withResponse: withResponse, allowedFrames: allowed)
    }
}

public struct DiFluidScaleAdapter: ScaleProtocolAdapter {
    public let id: String
    public let evidence: ScaleEvidence = .documentedTransport
    public let capabilities = ScaleCapabilities(
        weight: true,
        tare: true,
        deviceFlow: false,
        battery: true,
        validatedWeightControl: false,
        protocolSupportedWeightControl: true,
        automaticTare: true,
        softwareTare: false,
        requiresUnitReadback: true,
        requiresTareAck: false,
        readOnlyTransport: false
    )
    public let binding: ScaleGattBinding?

    public init(serviceUUID: String, id: String) {
        self.id = id
        self.binding = ScaleGattBinding(
            serviceUUID: serviceUUID,
            writeUUID: ScaleGattUUIDs.difluidWrite,
            notifyUUID: ScaleGattUUIDs.difluidNotify
        )
    }

    public var initializationCommands: [TimedCommand] {
        [
            TimedCommand(delayMs: 500, frame: DiFluidCodec.subscribe().frame),
            TimedCommand(delayMs: 1_000, frame: DiFluidCodec.setGrams().frame),
            TimedCommand(delayMs: 1_200, frame: DiFluidCodec.readUnit().frame),
            TimedCommand(delayMs: 1_400, frame: DiFluidCodec.readDeviceStatus().frame),
        ]
    }

    public var tareCommand: EncodedCommand? { DiFluidCodec.tare() }

    public func makeStreamDecoder() -> any ScaleStreamDecoder {
        DiFluidAdapterStreamDecoder()
    }

    public func permitsWrite(serviceUUID: String, characteristicUUID: String, bytes: [UInt8], withResponse: Bool) -> Bool {
        let allowed = initializationCommands.map(\.frame) + (tareCommand.map { [$0.frame] } ?? [])
        return isAllowedScaleWrite(binding: binding, serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, bytes: bytes, withResponse: withResponse, allowedFrames: allowed)
    }
}

public struct OfflineScaleProtocolAdapter: ScaleProtocolAdapter {
    public let family: LegacyScaleFamily
    public let id: String
    public let evidence: ScaleEvidence = .offlineCandidate
    public let capabilities = ScaleCapabilities()
    public let binding: ScaleGattBinding? = nil
    public let initializationCommands: [TimedCommand] = []
    public let tareCommand: EncodedCommand? = nil

    public init(family: LegacyScaleFamily) {
        self.family = family
        self.id = family.rawValue
    }

    public func makeStreamDecoder() -> any ScaleStreamDecoder {
        StatelessScaleStreamDecoder { [family] bytes, at in
            let result = ScaleObservationDecoder.offline(family: family, bytes: bytes, receivedAtMs: at)
            return ScaleDecodeBatch(results: [result], events: [], latest: result)
        }
    }

    public func permitsWrite(serviceUUID: String, characteristicUUID: String, bytes: [UInt8], withResponse: Bool) -> Bool {
        false
    }
}

public let BookooScaleProtocolAdapter = BookooScaleAdapter()
public let BookooUltraLegacyScaleProtocolAdapter = BookooUltraLegacyScaleAdapter()
public let FelicitaScaleProtocolAdapter = FelicitaLegacyScaleAdapter()
public let TimemoreDotScaleProtocolAdapter = TimemoreScaleAdapter(id: "timemore-dot", requiresUnitReadback: true)
public let TimemoreBasicLinkScaleProtocolAdapter = TimemoreScaleAdapter(id: "timemore-basic-link", requiresUnitReadback: true)
public let TimemoreEspScaleProtocolAdapter = TimemoreScaleAdapter(id: "timemore-esp", requiresUnitReadback: false, isEspro: true)
public let AcaiaLegacyScaleProtocolAdapter = AcaiaScaleAdapter(variant: .a, id: "acaia-a-legacy")
public let AcaiaPearlScaleProtocolAdapter = AcaiaScaleAdapter(variant: .ap, id: "acaia-ap-legacy")
public let DiFluidScaleProtocolAdapter = DiFluidScaleAdapter(serviceUUID: ScaleGattUUIDs.difluidEEService, id: "difluid-ee-legacy")
public let DiFluidTiScaleProtocolAdapter = DiFluidScaleAdapter(serviceUUID: ScaleGattUUIDs.difluidDDService, id: "difluid-dd-legacy")
public let FelicitaReadOnlyScaleProtocolAdapter = FelicitaReadOnlyScaleAdapter()
public let TimemoreLegacyReadOnlyScaleProtocolAdapter = TimemoreLegacyReadOnlyScaleAdapter()

public enum ScaleAdapterRegistry {
    public static let connectable: [any ScaleProtocolAdapter] = [
        BookooScaleProtocolAdapter,
        BookooUltraLegacyScaleProtocolAdapter,
        FelicitaScaleProtocolAdapter,
        TimemoreDotScaleProtocolAdapter,
        TimemoreBasicLinkScaleProtocolAdapter,
        TimemoreEspScaleProtocolAdapter,
        AcaiaLegacyScaleProtocolAdapter,
        AcaiaPearlScaleProtocolAdapter,
        DiFluidScaleProtocolAdapter,
        DiFluidTiScaleProtocolAdapter,
    ]

    public static let readOnlyCandidates: [any ScaleProtocolAdapter] = [
        FelicitaReadOnlyScaleProtocolAdapter,
        TimemoreLegacyReadOnlyScaleProtocolAdapter,
    ]

    public static let allLive: [any ScaleProtocolAdapter] = connectable + readOnlyCandidates

    public static let offlineCandidates: [any ScaleProtocolAdapter] =
        LegacyScaleFamily.allCases.map(OfflineScaleProtocolAdapter.init(family:))

    public static func adapter(id: String) -> (any ScaleProtocolAdapter)? {
        allLive.first { $0.id == id }
    }
}

/// Connection-local Acaia GATT profile selection based on discovered UUIDs. Never probes by writing.
public enum AcaiaGattBinding {
    public static func resolve(_ discovered: [ScaleCharacteristicInfo]) -> AcaiaScaleAdapter? {
        let apService = ScaleGattUUIDs.acaiaAPService
        let legacyService = ScaleGattUUIDs.acaiaAService
        let knownServices: Set<String> = [apService, legacyService]

        var known: [(service: String, characteristic: String, info: ScaleCharacteristicInfo)] = []
        var counts: [String: Int] = [:]
        for info in discovered {
            guard let service = ScaleBluetoothUUID.canonical(info.serviceUUID),
                  knownServices.contains(service) else {
                continue
            }
            guard let characteristic = ScaleBluetoothUUID.canonical(info.characteristicUUID) else {
                return nil
            }
            let key = "\(service)|\(characteristic)"
            counts[key, default: 0] += 1
            known.append((service, characteristic, info))
        }
        if counts.values.contains(where: { $0 != 1 }) { return nil }

        var candidates: [AcaiaScaleAdapter] = []

        let apWrites = known.filter {
            $0.service == apService
                && $0.characteristic == ScaleGattUUIDs.acaiaAPWrite
                && ($0.info.write || $0.info.writeWithoutResponse)
        }
        let apNotifies = known.filter {
            $0.service == apService
                && $0.characteristic == ScaleGattUUIDs.acaiaAPNotify
                && ($0.info.notify || $0.info.indicate)
        }
        if apWrites.count == 1 && apNotifies.count == 1 {
            candidates.append(AcaiaPearlScaleProtocolAdapter)
        }

        let legacyChars = known.filter {
            $0.service == legacyService
                && $0.characteristic == ScaleGattUUIDs.acaiaAChar
                && ($0.info.write || $0.info.writeWithoutResponse)
                && ($0.info.notify || $0.info.indicate)
        }
        if legacyChars.count == 1 {
            candidates.append(AcaiaLegacyScaleProtocolAdapter)
        }

        return candidates.count == 1 ? candidates[0] : nil
    }
}

private struct BoundDiFluidScaleAdapter: ScaleProtocolAdapter {
    let base: DiFluidScaleAdapter
    let binding: ScaleGattBinding?

    var id: String { base.id }
    var evidence: ScaleEvidence { base.evidence }
    var capabilities: ScaleCapabilities { base.capabilities }
    var initializationCommands: [TimedCommand] { base.initializationCommands }
    var tareCommand: EncodedCommand? { base.tareCommand }

    func makeStreamDecoder() -> any ScaleStreamDecoder {
        base.makeStreamDecoder()
    }

    func permitsWrite(serviceUUID: String, characteristicUUID: String, bytes: [UInt8], withResponse: Bool) -> Bool {
        guard let binding,
              let resolvedWrite = binding.writeUUID,
              let baseBinding = base.binding,
              let baseWrite = baseBinding.writeUUID,
              let canonService = ScaleBluetoothUUID.canonical(serviceUUID),
              let canonChar = ScaleBluetoothUUID.canonical(characteristicUUID),
              let bindingService = ScaleBluetoothUUID.canonical(binding.serviceUUID),
              let bindingWrite = ScaleBluetoothUUID.canonical(resolvedWrite),
              canonService == bindingService,
              canonChar == bindingWrite else {
            return false
        }
        return base.permitsWrite(
            serviceUUID: baseBinding.serviceUUID,
            characteristicUUID: baseWrite,
            bytes: bytes,
            withResponse: withResponse
        )
    }
}

/// Connection-local DiFluid endpoint selection. Never probes by writing.
public enum DiFluidGattBinding {
    public static func resolve(
        adapter: DiFluidScaleAdapter,
        discovered: [ScaleCharacteristicInfo]
    ) -> (any ScaleProtocolAdapter)? {
        let services: [String] = [ScaleGattUUIDs.difluidEEService, ScaleGattUUIDs.difluidDDService]
        let serviceSet = Set(services)

        var known: [(service: String, characteristic: String, info: ScaleCharacteristicInfo)] = []
        var counts: [String: Int] = [:]
        for info in discovered {
            guard let service = ScaleBluetoothUUID.canonical(info.serviceUUID),
                  serviceSet.contains(service) else {
                continue
            }
            guard let characteristic = ScaleBluetoothUUID.canonical(info.characteristicUUID) else {
                return nil
            }
            let key = "\(service)|\(characteristic)"
            counts[key, default: 0] += 1
            known.append((service, characteristic, info))
        }
        if counts.values.contains(where: { $0 != 1 }) { return nil }

        var candidates: [any ScaleProtocolAdapter] = []
        for service in services {
            let chars = known.filter { $0.service == service }
            let notifies = chars.filter {
                $0.characteristic == ScaleGattUUIDs.difluidNotify && ($0.info.notify || $0.info.indicate)
            }
            guard notifies.count == 1 else { continue }
            let notify = notifies[0]

            let aa02Writes = chars.filter {
                $0.characteristic == ScaleGattUUIDs.difluidWrite && ($0.info.write || $0.info.writeWithoutResponse)
            }
            let aa01Writes = chars.filter {
                $0.characteristic == ScaleGattUUIDs.difluidNotify && ($0.info.write || $0.info.writeWithoutResponse)
            }
            let writeChar: String
            if aa02Writes.count == 1 {
                writeChar = aa02Writes[0].characteristic
            } else if aa02Writes.isEmpty && aa01Writes.count == 1 {
                writeChar = aa01Writes[0].characteristic
            } else {
                continue
            }

            let resolvedBinding = ScaleGattBinding(
                serviceUUID: service,
                writeUUID: writeChar,
                notifyUUID: notify.characteristic,
                writeMode: adapter.binding?.writeMode ?? .withResponse,
                preferredMtu: adapter.binding?.preferredMtu,
                subscribeTimeoutMs: adapter.binding?.subscribeTimeoutMs ?? 5_000
            )
            candidates.append(BoundDiFluidScaleAdapter(base: adapter, binding: resolvedBinding))
        }

        return candidates.count == 1 ? candidates[0] : nil
    }
}
