import Foundation
#if canImport(zlib)
import zlib
#endif

/// Sanitized historical process-exit reason record exported in `exit-reasons.json`.
public struct ExitReasonRecord: Codable, Equatable, Sendable {
    public let timestampMs: Int64
    public let reason: String
    public let detail: String?
    public let processName: String?

    public init(timestampMs: Int64, reason: String, detail: String? = nil, processName: String? = nil) {
        self.timestampMs = timestampMs
        self.reason = reason
        self.detail = detail
        self.processName = processName
    }
}

public enum DiagnosticsExportError: Error, Equatable, Sendable {
    case archiveTooLarge
    case tooManyEntries
    case invalidEntryName(String)
    case compressionFailed(String)
}

/// Pure Swift + system `libz` diagnostic ZIP exporter producing:
/// `metadata.json`, decompressed `trace-*.jsonl`, `crashes/*.json`, and `exit-reasons.json`.
public enum DiagnosticsExporter {
    public static func exportZip(
        traceStore: TraceStore,
        crashStore: CrashReportStore,
        exitReasons: [ExitReasonRecord] = [],
        to destinationURL: URL
    ) async throws -> URL {
        let crashEntries = await crashStore.exportEntries()
        let sanitizedReasons = exitReasons.map { record in
            ExitReasonRecord(
                timestampMs: record.timestampMs,
                reason: CrashSanitizer.redact(record.reason),
                detail: record.detail.map(CrashSanitizer.redact),
                processName: record.processName.map(CrashSanitizer.redact)
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let exitData = try encoder.encode(sanitizedReasons)

        let extraEntries = crashEntries + [TraceExportEntry(name: "exit-reasons.json", content: exitData)]
        let snapshot = try await traceStore.exportSnapshot(extraEntries: extraEntries)

        var archive = ZipArchiveBuilder()
        try archive.addEntry(name: "metadata.json", data: snapshot.metadataJSON)
        for segment in snapshot.segments {
            try archive.addEntry(name: segment.name, data: segment.data)
        }
        for entry in snapshot.extraEntries {
            try archive.addEntry(name: entry.name, data: entry.content)
        }
        let zipData = try archive.finalize()
        try DiagnosticsFS.writeAtomicDurable(data: zipData, to: destinationURL.standardizedFileURL)
        return destinationURL.standardizedFileURL
    }
}

/// Minimal PKZIP 2.0 writer using system `zlib` CRC32 + raw DEFLATE (zero external deps).
internal struct ZipArchiveBuilder {
    private struct CentralDirectoryRecord {
        let nameBytes: Data
        let method: UInt16
        let crc: UInt32
        let compressedSize: UInt32
        let uncompressedSize: UInt32
        let localHeaderOffset: UInt32
    }

    private var body = Data()
    private var records: [CentralDirectoryRecord] = []
    private var seenNames = Set<String>()

    mutating func addEntry(name: String, data: Data) throws {
        guard !name.isEmpty,
              !name.hasPrefix("/"),
              !name.hasSuffix("/"),
              !name.contains("\\"),
              !name.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              seenNames.insert(name).inserted else {
            throw DiagnosticsExportError.invalidEntryName(name)
        }
        guard records.count < Int(UInt16.max) else {
            throw DiagnosticsExportError.tooManyEntries
        }
        guard data.count <= Int(UInt32.max), body.count <= Int(UInt32.max) else {
            throw DiagnosticsExportError.archiveTooLarge
        }

        let nameBytes = Data(name.utf8)
        let checksum = computeCRC32(data)
        let deflated = try rawDeflate(data)
        let useDeflate = deflated.count < data.count
        let payload = useDeflate ? deflated : data
        let method: UInt16 = useDeflate ? 8 : 0

        guard payload.count <= Int(UInt32.max), body.count <= Int(UInt32.max) else {
            throw DiagnosticsExportError.archiveTooLarge
        }
        let localOffset = UInt32(body.count)
        let uncompressedSize = UInt32(data.count)
        let compressedSize = UInt32(payload.count)

        // Local file header (30 bytes + filename).
        appendUInt32(0x04034B50, to: &body)
        appendUInt16(20, to: &body)          // version needed to extract (2.0)
        appendUInt16(0x0800, to: &body)      // general purpose bit flag (UTF-8)
        appendUInt16(method, to: &body)      // compression method
        appendUInt16(0, to: &body)           // last mod file time
        appendUInt16(0x0021, to: &body)      // last mod file date (1980-01-01)
        appendUInt32(checksum, to: &body)
        appendUInt32(compressedSize, to: &body)
        appendUInt32(uncompressedSize, to: &body)
        appendUInt16(UInt16(nameBytes.count), to: &body)
        appendUInt16(0, to: &body)           // extra field length
        body.append(nameBytes)
        body.append(payload)

        records.append(CentralDirectoryRecord(
            nameBytes: nameBytes,
            method: method,
            crc: checksum,
            compressedSize: compressedSize,
            uncompressedSize: uncompressedSize,
            localHeaderOffset: localOffset
        ))
    }

    func finalize() throws -> Data {
        var result = body
        let cdOffset = result.count
        guard cdOffset <= Int(UInt32.max) else {
            throw DiagnosticsExportError.archiveTooLarge
        }

        for record in records {
            appendUInt32(0x02014B50, to: &result)
            appendUInt16(0x0314, to: &result) // version made by (Unix, 2.0)
            appendUInt16(20, to: &result)     // version needed (2.0)
            appendUInt16(0x0800, to: &result) // UTF-8 flag
            appendUInt16(record.method, to: &result)
            appendUInt16(0, to: &result)      // mod time
            appendUInt16(0x0021, to: &result) // mod date
            appendUInt32(record.crc, to: &result)
            appendUInt32(record.compressedSize, to: &result)
            appendUInt32(record.uncompressedSize, to: &result)
            appendUInt16(UInt16(record.nameBytes.count), to: &result)
            appendUInt16(0, to: &result)      // extra len
            appendUInt16(0, to: &result)      // comment len
            appendUInt16(0, to: &result)      // disk number start
            appendUInt16(0, to: &result)      // internal file attrs
            appendUInt32(0o100644 << 16, to: &result) // external file attrs (regular file 0644)
            appendUInt32(record.localHeaderOffset, to: &result)
            result.append(record.nameBytes)
        }

        let cdSize = result.count - cdOffset
        guard cdSize <= Int(UInt32.max) else {
            throw DiagnosticsExportError.archiveTooLarge
        }
        let count = UInt16(records.count)
        appendUInt32(0x06054B50, to: &result)
        appendUInt16(0, to: &result) // disk number
        appendUInt16(0, to: &result) // disk with CD
        appendUInt16(count, to: &result)
        appendUInt16(count, to: &result)
        appendUInt32(UInt32(cdSize), to: &result)
        appendUInt32(UInt32(cdOffset), to: &result)
        appendUInt16(0, to: &result) // comment length
        return result
    }

    private func computeCRC32(_ data: Data) -> UInt32 {
        #if canImport(zlib)
        let initial = crc32(0, nil, 0)
        return data.withUnsafeBytes { rawBuffer -> UInt32 in
            guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: Bytef.self) else {
                return UInt32(initial)
            }
            return UInt32(crc32(initial, base, uInt(rawBuffer.count)))
        }
        #else
        return 0
        #endif
    }

    private func rawDeflate(_ data: Data) throws -> Data {
        #if canImport(zlib)
        guard !data.isEmpty else { return Data() }
        var stream = z_stream()
        let status = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            -MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard status == Z_OK else {
            throw DiagnosticsExportError.compressionFailed("deflateInit2 failed: \(status)")
        }
        defer { _ = deflateEnd(&stream) }

        var output = Data()
        var chunk = [UInt8](repeating: 0, count: 16_384)
        try data.withUnsafeBytes { rawIn in
            guard let base = rawIn.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(rawIn.count)
            var finished = false
            while !finished {
                let (code, produced) = try chunk.withUnsafeMutableBytes { rawOut -> (Int32, Int) in
                    stream.next_out = rawOut.baseAddress?.assumingMemoryBound(to: Bytef.self)
                    stream.avail_out = uInt(rawOut.count)
                    let status = deflate(&stream, Z_FINISH)
                    guard status == Z_OK || status == Z_STREAM_END else {
                        throw DiagnosticsExportError.compressionFailed("raw deflate failed: \(status)")
                    }
                    return (status, rawOut.count - Int(stream.avail_out))
                }
                if produced > 0 {
                    output.append(contentsOf: chunk[0..<produced])
                }
                if code == Z_STREAM_END {
                    finished = true
                }
            }
        }
        return output
        #else
        return data
        #endif
    }

    private func appendUInt16(_ value: UInt16, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendUInt32(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
