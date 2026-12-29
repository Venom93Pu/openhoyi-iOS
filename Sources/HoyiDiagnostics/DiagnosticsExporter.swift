import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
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
    case ioError(String)
}

/// Pure Swift + system `libz` diagnostic ZIP exporter producing:
/// `metadata.json`, decompressed `trace-*.jsonl`, `crashes/*.json`, and `exit-reasons.json`.
/// Streams each trace segment sequentially to a durable temp ZIP file without buffering
/// full uncompressed segments or the full archive in memory.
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
        let plan = try await traceStore.prepareExport(extraEntries: extraEntries)
        let targetURL = destinationURL.standardizedFileURL

        let writer = try StreamingZipArchiveWriter(destinationURL: targetURL)
        do {
            try writer.addEntry(name: "metadata.json", data: plan.metadataJSON)
            let maxBytes = Int(plan.maxSegmentBytes)
            for segment in plan.segmentURLs {
                try writer.addStreamedEntry(name: segment.name) { emit in
                    if segment.url.lastPathComponent.hasSuffix(".gz") {
                        try GzipCodec.decompressFile(at: segment.url, maxOutputBytes: maxBytes, onChunk: emit)
                    } else {
                        try DiagnosticsFS.streamFile(at: segment.url, maxBytes: maxBytes, onChunk: emit)
                    }
                }
            }
            for entry in plan.extraEntries {
                try writer.addEntry(name: entry.name, data: entry.content)
            }
            try writer.finalizeAndCommit()
            return targetURL
        } catch {
            writer.abort()
            throw error
        }
    }
}

/// Constant-memory PKZIP 2.0 streaming writer backed by a temporary file with `F_FULLFSYNC`
/// and atomic `rename` on finalize. Patches local header CRC32/sizes in-place via `pwrite`.
internal final class StreamingZipArchiveWriter {
    private struct CentralDirectoryRecord {
        let nameBytes: Data
        let method: UInt16
        let crc: UInt32
        let compressedSize: UInt32
        let uncompressedSize: UInt32
        let localHeaderOffset: UInt32
    }

    private let destinationURL: URL
    private let parentURL: URL
    private let tempURL: URL
    private var fd: Int32
    private var currentOffset: UInt64 = 0
    private var records: [CentralDirectoryRecord] = []
    private var seenNames = Set<String>()
    private var finalized = false

    init(destinationURL: URL) throws {
        let target = destinationURL.standardizedFileURL
        if DiagnosticsFS.isSymbolicLink(at: target) {
            throw TraceStoreError.symlinkDirectory
        }
        let parent = target.deletingLastPathComponent()
        try DiagnosticsFS.ensurePrivateDirectory(at: parent)

        let tmp = parent.appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString).tmp")
        let descriptor = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            throw DiagnosticsExportError.ioError("open temp zip failed: \(errno)")
        }
        self.destinationURL = target
        self.parentURL = parent
        self.tempURL = tmp
        self.fd = descriptor
    }

    deinit {
        if !finalized {
            abort()
        }
    }

    func abort() {
        if fd >= 0 {
            _ = DiagnosticsFS.closeDescriptor(fd)
            fd = -1
        }
        if !finalized {
            _ = unlink(tempURL.path)
            finalized = true
        }
    }

    func addEntry(name: String, data: Data) throws {
        try addStreamedEntry(name: name) { emit in
            if !data.isEmpty {
                try emit(data)
            }
        }
    }

    func addStreamedEntry(name: String, stream body: ((Data) throws -> Void) throws -> Void) throws {
        guard !finalized, fd >= 0 else {
            throw DiagnosticsExportError.ioError("zip writer closed")
        }
        guard !name.isEmpty,
              !name.hasPrefix("/"),
              !name.hasSuffix("/"),
              !name.contains("\\"),
              !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }),
              !name.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              seenNames.insert(name).inserted else {
            throw DiagnosticsExportError.invalidEntryName(name)
        }
        guard records.count < Int(UInt16.max) else {
            throw DiagnosticsExportError.tooManyEntries
        }
        guard currentOffset <= UInt64(UInt32.max) else {
            throw DiagnosticsExportError.archiveTooLarge
        }

        let nameBytes = Data(name.utf8)
        let localOffset = UInt32(currentOffset)

        #if canImport(zlib)
        let method: UInt16 = 8
        var header = Data()
        header.reserveCapacity(30 + nameBytes.count)
        appendUInt32(0x04034B50, to: &header)
        appendUInt16(20, to: &header)      // version needed (2.0)
        appendUInt16(0x0800, to: &header)  // UTF-8 flag
        appendUInt16(method, to: &header)  // DEFLATE
        appendUInt16(0, to: &header)       // mod time
        appendUInt16(0x0021, to: &header)  // mod date (1980-01-01)
        appendUInt32(0, to: &header)       // crc32 placeholder
        appendUInt32(0, to: &header)       // compressed size placeholder
        appendUInt32(0, to: &header)       // uncompressed size placeholder
        appendUInt16(UInt16(nameBytes.count), to: &header)
        appendUInt16(0, to: &header)       // extra len
        header.append(nameBytes)
        try writeBytes(header)

        var zstream = z_stream()
        let initStatus = deflateInit2_(
            &zstream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            -MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw DiagnosticsExportError.compressionFailed("deflateInit2 failed: \(initStatus)")
        }
        defer { _ = deflateEnd(&zstream) }

        var checksum = crc32(0, nil, 0)
        var uncompressedTotal: UInt64 = 0
        var compressedTotal: UInt64 = 0
        var outBuffer = [UInt8](repeating: 0, count: 16_384)

        func drain(flush: Int32) throws {
            var done = false
            while !done {
                let (status, produced) = try outBuffer.withUnsafeMutableBytes { rawOut -> (Int32, Int) in
                    zstream.next_out = rawOut.baseAddress?.assumingMemoryBound(to: Bytef.self)
                    zstream.avail_out = uInt(rawOut.count)
                    let code = deflate(&zstream, flush)
                    guard code == Z_OK || code == Z_STREAM_END || (flush == Z_NO_FLUSH && code == Z_BUF_ERROR) else {
                        throw DiagnosticsExportError.compressionFailed("raw deflate failed: \(code)")
                    }
                    return (code, rawOut.count - Int(zstream.avail_out))
                }
                if produced > 0 {
                    compressedTotal += UInt64(produced)
                    guard compressedTotal <= UInt64(UInt32.max) else {
                        throw DiagnosticsExportError.archiveTooLarge
                    }
                    try writeBytes(Data(outBuffer[0..<produced]))
                }
                if flush == Z_FINISH {
                    if status == Z_STREAM_END { done = true }
                } else if zstream.avail_out > 0 || status == Z_BUF_ERROR {
                    done = true
                }
            }
        }

        try body { chunk in
            guard !chunk.isEmpty else { return }
            uncompressedTotal += UInt64(chunk.count)
            guard uncompressedTotal <= UInt64(UInt32.max) else {
                throw DiagnosticsExportError.archiveTooLarge
            }
            try chunk.withUnsafeBytes { rawIn in
                guard let base = rawIn.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return }
                checksum = crc32(checksum, base, uInt(rawIn.count))
                var offset = 0
                while offset < rawIn.count {
                    let remaining = rawIn.count - offset
                    let avail = uInt(min(remaining, Int(uInt.max)))
                    zstream.next_in = UnsafeMutablePointer(mutating: base.advanced(by: offset))
                    zstream.avail_in = avail
                    try drain(flush: Z_NO_FLUSH)
                    offset += Int(avail) - Int(zstream.avail_in)
                }
            }
        }

        zstream.next_in = nil
        zstream.avail_in = 0
        try drain(flush: Z_FINISH)

        let finalCRC = UInt32(checksum)
        let finalCompressed = UInt32(compressedTotal)
        let finalUncompressed = UInt32(uncompressedTotal)
        #else
        let method: UInt16 = 0
        var header = Data()
        header.reserveCapacity(30 + nameBytes.count)
        appendUInt32(0x04034B50, to: &header)
        appendUInt16(20, to: &header)
        appendUInt16(0x0800, to: &header)
        appendUInt16(method, to: &header)
        appendUInt16(0, to: &header)
        appendUInt16(0x0021, to: &header)
        appendUInt32(0, to: &header)
        appendUInt32(0, to: &header)
        appendUInt32(0, to: &header)
        appendUInt16(UInt16(nameBytes.count), to: &header)
        appendUInt16(0, to: &header)
        header.append(nameBytes)
        try writeBytes(header)

        var uncompressedTotal: UInt64 = 0
        try body { chunk in
            uncompressedTotal += UInt64(chunk.count)
            guard uncompressedTotal <= UInt64(UInt32.max) else {
                throw DiagnosticsExportError.archiveTooLarge
            }
            try writeBytes(chunk)
        }
        let finalCRC: UInt32 = 0
        let finalCompressed = UInt32(uncompressedTotal)
        let finalUncompressed = UInt32(uncompressedTotal)
        #endif

        // Patch CRC32, compressedSize, and uncompressedSize at localOffset + 14.
        var patch = Data()
        patch.reserveCapacity(12)
        appendUInt32(finalCRC, to: &patch)
        appendUInt32(finalCompressed, to: &patch)
        appendUInt32(finalUncompressed, to: &patch)
        try pwriteAll(patch, at: off_t(UInt64(localOffset) + 14))

        records.append(CentralDirectoryRecord(
            nameBytes: nameBytes,
            method: method,
            crc: finalCRC,
            compressedSize: finalCompressed,
            uncompressedSize: finalUncompressed,
            localHeaderOffset: localOffset
        ))
    }

    func finalizeAndCommit() throws {
        guard !finalized, fd >= 0 else {
            throw DiagnosticsExportError.ioError("zip writer closed")
        }
        let cdOffset = currentOffset
        guard cdOffset <= UInt64(UInt32.max) else {
            throw DiagnosticsExportError.archiveTooLarge
        }

        for record in records {
            var entry = Data()
            entry.reserveCapacity(46 + record.nameBytes.count)
            appendUInt32(0x02014B50, to: &entry)
            appendUInt16(0x0314, to: &entry)
            appendUInt16(20, to: &entry)
            appendUInt16(0x0800, to: &entry)
            appendUInt16(record.method, to: &entry)
            appendUInt16(0, to: &entry)
            appendUInt16(0x0021, to: &entry)
            appendUInt32(record.crc, to: &entry)
            appendUInt32(record.compressedSize, to: &entry)
            appendUInt32(record.uncompressedSize, to: &entry)
            appendUInt16(UInt16(record.nameBytes.count), to: &entry)
            appendUInt16(0, to: &entry)
            appendUInt16(0, to: &entry)
            appendUInt16(0, to: &entry)
            appendUInt16(0, to: &entry)
            appendUInt32(0o100644 << 16, to: &entry)
            appendUInt32(record.localHeaderOffset, to: &entry)
            entry.append(record.nameBytes)
            try writeBytes(entry)
        }

        let cdSize = currentOffset - cdOffset
        guard cdSize <= UInt64(UInt32.max) else {
            throw DiagnosticsExportError.archiveTooLarge
        }
        let count = UInt16(records.count)
        var eocd = Data()
        eocd.reserveCapacity(22)
        appendUInt32(0x06054B50, to: &eocd)
        appendUInt16(0, to: &eocd)
        appendUInt16(0, to: &eocd)
        appendUInt16(count, to: &eocd)
        appendUInt16(count, to: &eocd)
        appendUInt32(UInt32(cdSize), to: &eocd)
        appendUInt32(UInt32(cdOffset), to: &eocd)
        appendUInt16(0, to: &eocd)
        try writeBytes(eocd)

        let synced = DiagnosticsFS.syncDescriptor(fd)
        let closed = DiagnosticsFS.closeDescriptor(fd)
        fd = -1
        guard synced && closed else {
            _ = unlink(tempURL.path)
            finalized = true
            throw DiagnosticsExportError.ioError("sync/close temp zip failed")
        }
        guard rename(tempURL.path, destinationURL.path) == 0 else {
            let err = errno
            _ = unlink(tempURL.path)
            finalized = true
            throw DiagnosticsExportError.ioError("rename zip failed: \(err)")
        }
        _ = DiagnosticsFS.syncDirectory(at: parentURL)
        finalized = true
    }

    private func writeBytes(_ data: Data) throws {
        guard !data.isEmpty else { return }
        guard currentOffset + UInt64(data.count) <= UInt64(UInt32.max) else {
            throw DiagnosticsExportError.archiveTooLarge
        }
        guard DiagnosticsFS.writeAll(fd: fd, data: data) else {
            throw DiagnosticsExportError.ioError("write temp zip failed: \(errno)")
        }
        currentOffset += UInt64(data.count)
    }

    private func pwriteAll(_ data: Data, at offset: off_t) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            let total = rawBuffer.count
            while written < total {
                let count = pwrite(fd, base.advanced(by: written), total - written, offset + off_t(written))
                if count > 0 {
                    written += count
                } else if count == -1 && errno == EINTR {
                    continue
                } else {
                    throw DiagnosticsExportError.ioError("pwrite header failed: \(errno)")
                }
            }
        }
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
