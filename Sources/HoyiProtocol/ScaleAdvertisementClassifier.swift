/// Advertisement names and metadata are discovery hints, never proof of protocol or firmware compatibility.
public enum ScaleAdvertisementClassifier {
    public static let timemoreServiceUUID = "0000fff0-0000-1000-8000-00805f9b34fb"
    public static let timemoreManufacturerID = 0xFFFF

    private static let knownNonTimemoreScaleServices: [String] = [
        "00000ffe-0000-1000-8000-00805f9b34fb",
        "0000ffe0-0000-1000-8000-00805f9b34fb",
        "00001820-0000-1000-8000-00805f9b34fb",
        "49535343-fe7d-4ae5-8fa9-9fafd205e455",
        "000000ee-0000-1000-8000-00805f9b34fb",
        "000000dd-0000-1000-8000-00805f9b34fb",
        "0000181d-0000-1000-8000-00805f9b34fb",
    ]

    /// Preserve supported live advertisements; cached peripheral names are discovery fallbacks.
    public static func discoveryName(
        deviceName: String?,
        localName: String?,
        serviceUUIDs: [String] = [],
        timemoreManufacturerData: [UInt8]? = nil
    ) -> String {
        func isSupported(_ name: String?) -> Bool {
            guard let name else { return false }
            return containsInsensitive(name, "HOYI") || protocolId(name: name) != nil
        }
        let liveLocal = localName.flatMap { isBlank($0) ? nil : $0 }
        if let liveLocal,
           !containsInsensitive(liveLocal, "HOYI"),
           timemoreManufacturerProtocolId(serviceUUIDs: serviceUUIDs, data: timemoreManufacturerData) != nil {
            return liveLocal
        }
        if isSupported(localName), let localName { return localName }
        if isSupported(deviceName), let deviceName { return deviceName }
        if let liveLocal { return liveLocal }
        return deviceName ?? ""
    }

    public static func protocolId(
        name: String,
        serviceUUIDs: [String] = [],
        timemoreManufacturerData: [UInt8]? = nil
    ) -> String? {
        let normalized = normalizeName(name)
        guard !normalized.isEmpty, !containsInsensitive(name, "HOYI") else {
            return nil
        }
        if containsInsensitive(name, "BOOKOO") { return BookooScaleProtocolAdapter.id }
        if containsInsensitive(name, "ULTRA") { return BookooUltraLegacyScaleProtocolAdapter.id }
        if containsInsensitive(name, "FELICITA") { return FelicitaScaleProtocolAdapter.id }
        if ["PEARL", "LUNAR", "PYXIS", "CINCO", "ACAIAS-P"].contains(where: { containsInsensitive(name, $0) }) {
            return AcaiaPearlScaleProtocolAdapter.id
        }
        if ["PROCHBT", "ACAIA"].contains(where: { containsInsensitive(name, $0) }) {
            return AcaiaLegacyScaleProtocolAdapter.id
        }
        if containsInsensitive(name, "Mb Ti") { return DiFluidTiScaleProtocolAdapter.id }
        if containsInsensitive(name, "Microbalance") || containsInsensitive(name, "difluid") {
            return DiFluidScaleProtocolAdapter.id
        }
        if let mfgMatch = timemoreManufacturerProtocolId(serviceUUIDs: serviceUUIDs, data: timemoreManufacturerData) {
            return mfgMatch
        }
        if normalized.wholeMatch(of: /(?:timemore )?(?:dot|tes017)(?: [a-z0-9]+)?/) != nil {
            return TimemoreDotScaleProtocolAdapter.id
        }
        if normalized.wholeMatch(of: /(?:timemore )?(?:basic ?3 link|tes016)(?: [a-z0-9]+)?/) != nil {
            return TimemoreBasicLinkScaleProtocolAdapter.id
        }
        if normalized.wholeMatch(of: /(?:timemore )?(?:black ?mirror )?(?:espro|tes015)(?: [a-z0-9]+)?/) != nil {
            return TimemoreEspScaleProtocolAdapter.id
        }
        if normalized.wholeMatch(of: /(?:timemore (?:black ?mirror |bm )?|black ?mirror |bm )esp(?: [a-z0-9]+)?/) != nil {
            return TimemoreEspScaleProtocolAdapter.id
        }
        if normalized == "timemore scale" {
            return TimemoreLegacyReadOnlyScaleProtocolAdapter.id
        }
        return nil
    }

    public static func diagnosticSummary(
        deviceName: String?,
        localName: String?,
        serviceUUIDs: [String],
        timemoreManufacturerData: [UInt8]?,
        matchedProtocolId: String?
    ) -> String? {
        timemoreScanDiagnostic(
            deviceName: deviceName,
            localName: localName,
            serviceUUIDs: serviceUUIDs,
            timemoreManufacturerData: timemoreManufacturerData,
            matchedProtocolId: matchedProtocolId
        ) ?? scaleScanDiagnostic(
            deviceName: deviceName,
            localName: localName,
            serviceUUIDs: serviceUUIDs,
            matchedProtocolId: matchedProtocolId
        )
    }

    /// Bounded, MAC-free diagnostic summary for Timemore-like scan packets; nil for unrelated devices.
    public static func timemoreScanDiagnostic(
        deviceName: String?,
        localName: String?,
        serviceUUIDs: [String],
        timemoreManufacturerData: [UInt8]?,
        matchedProtocolId: String?
    ) -> String? {
        let hasFff0 = serviceUUIDs.contains { matchesServiceUUID($0, canonical: timemoreServiceUUID) }
        let hints = ["timemore", "tes015", "tes016", "tes017", "espro", "black mirror", "bm-esp", "bm esp"]
        let timemoreHint = hasFff0
            || (matchedProtocolId?.hasPrefix("timemore-") == true)
            || [deviceName, localName].compactMap { $0 }.contains { candidate in
                hints.contains { containsInsensitive(candidate, $0) }
            }
        guard timemoreHint else { return nil }

        let mfgHex: String
        if let data = timemoreManufacturerData {
            mfgHex = data.isEmpty ? "empty" : ByteFrame(Array(data.prefix(16))).hex.lowercased()
        } else {
            mfgHex = "none"
        }
        return "proto=\(matchedProtocolId ?? "none") fff0=\(hasFff0) mfg=\(mfgHex) local=\(cleanLabel(localName)) cached=\(cleanLabel(deviceName))"
    }

    /// Bounded, MAC-free diagnostic summary for non-Timemore scale scan candidates; nil for unrelated devices.
    public static func scaleScanDiagnostic(
        deviceName: String?,
        localName: String?,
        serviceUUIDs: [String],
        matchedProtocolId: String?
    ) -> String? {
        if matchedProtocolId?.hasPrefix("timemore-") == true { return nil }
        let matchedServices = serviceUUIDs.filter { uuid in
            knownNonTimemoreScaleServices.contains { matchesServiceUUID(uuid, canonical: $0) }
        }
        if matchedProtocolId == nil && matchedServices.isEmpty { return nil }
        let uuids = serviceUUIDs.isEmpty
            ? "none"
            : serviceUUIDs.prefix(4).map { String($0.lowercased().prefix(8)) }.joined(separator: ",")
        return "proto=\(matchedProtocolId ?? "none") uuids=\(uuids) local=\(cleanLabel(localName)) cached=\(cleanLabel(deviceName))"
    }

    private static func timemoreManufacturerProtocolId(
        serviceUUIDs: [String],
        data: [UInt8]?
    ) -> String? {
        guard let data, data.count >= 2 else { return nil }
        guard serviceUUIDs.contains(where: { matchesServiceUUID($0, canonical: timemoreServiceUUID) }) else {
            return nil
        }
        let broadcastType = data[0]
        guard broadcastType == 1 || broadcastType == 2 else { return nil }
        switch data[1] {
        case 1: return TimemoreDotScaleProtocolAdapter.id
        case 2: return TimemoreBasicLinkScaleProtocolAdapter.id
        case 3: return TimemoreEspScaleProtocolAdapter.id
        default: return nil
        }
    }

    /// Matches full 128-bit UUID case-insensitively and 16-bit SIG shorthand (e.g. CoreBluetooth `"FFF0"`).
    private static func matchesServiceUUID(_ candidate: String, canonical: String) -> Bool {
        let lower = candidate.lowercased()
        if lower == canonical { return true }
        if lower.count == 4 && canonical.hasPrefix("0000") && canonical.hasSuffix("-0000-1000-8000-00805f9b34fb") {
            let short = canonical.dropFirst(4).prefix(4)
            return lower == short
        }
        return false
    }

    private static func normalizeName(_ name: String) -> String {
        var result = ""
        result.reserveCapacity(name.count)
        var pendingSpace = false
        for scalar in name.lowercased().unicodeScalars {
            if scalar == "-" || scalar == "_" || scalar.properties.isWhitespace {
                if !result.isEmpty { pendingSpace = true }
            } else {
                if pendingSpace {
                    result.append(" ")
                    pendingSpace = false
                }
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private static func isBlank(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { $0.properties.isWhitespace }
    }

    private static func containsInsensitive(_ text: String, _ needle: String) -> Bool {
        text.lowercased().contains(needle.lowercased())
    }

    private static func cleanLabel(_ raw: String?) -> String {
        guard let raw else { return "<null>" }
        var cleaned = ""
        cleaned.reserveCapacity(min(raw.count, 32))
        var pendingSpace = false
        for scalar in raw.unicodeScalars {
            if scalar == "\r" || scalar == "\n" || scalar == "\t" {
                pendingSpace = true
            } else {
                if pendingSpace {
                    if !cleaned.isEmpty { cleaned.append(" ") }
                    pendingSpace = false
                }
                cleaned.unicodeScalars.append(scalar)
            }
        }
        let trimmed = trimWhitespace(cleaned)
        if trimmed.isEmpty { return "<blank>" }
        return String(trimmed.prefix(32))
    }

    private static func trimWhitespace(_ text: String) -> String {
        var start = text.startIndex
        var end = text.endIndex
        while start < end && text[start].unicodeScalars.allSatisfy({ $0.properties.isWhitespace }) {
            start = text.index(after: start)
        }
        while end > start {
            let prev = text.index(before: end)
            if text[prev].unicodeScalars.allSatisfy({ $0.properties.isWhitespace }) {
                end = prev
            } else {
                break
            }
        }
        return String(text[start..<end])
    }
}
