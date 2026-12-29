import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(zlib)
import zlib
#endif

/// Build identity only: no device IDs, user data, paths, or credentials.
public struct TraceAppInfo: Equatable, Sendable {
    public let versionName: String
    public let versionCode: Int64
    public let buildType: String

    public init(versionName: String, versionCode: Int64, buildType: String) {
        precondition(versionName.count <= 256, "versionName exceeds 256 characters")
        precondition(buildType.count <= 64, "buildType exceeds 64 characters")
        precondition(versionCode >= 0, "versionCode must be non-negative")
        self.versionName = versionName
        self.versionCode = versionCode
        self.buildType = buildType
    }
}

/// Additional diagnostic payload included alongside trace segments during ZIP export.
public struct TraceExportEntry: Equatable, Sendable {
    public let name: String
    public let content: Data

    public init(name: String, content: Data) {
        self.name = name
        self.content = content
    }
}

public struct TraceStorageInfo: Equatable, Sendable {
    public let bytes: Int64
    public let files: Int

    public init(bytes: Int64, files: Int) {
        self.bytes = bytes
        self.files = files
    }
}

public struct TraceStoreSnapshot: Sendable {
    public let sessionId: String
    public let metadataJSON: Data
    public let segments: [(name: String, data: Data)]
    public let extraEntries: [TraceExportEntry]
    public let lastSequence: Int64
    public let dropped: Int64
    public let errors: Int64
    public let retentionEvictedFiles: Int64
    public let lastError: String
}

public enum TraceStoreError: Error, Equatable, Sendable {
    case symlinkDirectory
    case directoryUnavailable
    case compressionFailed(String)
    case decompressionFailed(String)
    case capacityExceeded
    case ioError(String)
}

/// Internal POSIX durability & filesystem helpers for `HoyiDiagnostics`.
internal enum DiagnosticsFS {
    static func isSymbolicLink(at url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    static func isRegularFile(at url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    static func fileSize(at url: URL) -> Int64 {
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return 0 }
        return Int64(st.st_size)
    }

    static func modificationTimeMs(at url: URL) -> Int64 {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return 0 }
        #if canImport(Darwin)
        let sec = Int64(st.st_mtimespec.tv_sec)
        let nsec = Int64(st.st_mtimespec.tv_nsec)
        #else
        let sec = Int64(st.st_mtim.tv_sec)
        let nsec = Int64(st.st_mtim.tv_nsec)
        #endif
        return sec * 1_000 + nsec / 1_000_000
    }

    @discardableResult
    static func setModificationTimeMs(_ ms: Int64, at url: URL) -> Bool {
        let clamped = max(0, ms)
        var times = [
            timespec(tv_sec: time_t(clamped / 1_000), tv_nsec: Int((clamped % 1_000) * 1_000_000)),
            timespec(tv_sec: time_t(clamped / 1_000), tv_nsec: Int((clamped % 1_000) * 1_000_000)),
        ]
        return utimensat(AT_FDCWD, url.path, &times, 0) == 0
    }

    static func closeDescriptor(_ fd: Int32) -> Bool {
        close(fd) == 0
    }

    static func syncDescriptor(_ fd: Int32) -> Bool {
        #if canImport(Darwin)
        if fcntl(fd, F_FULLFSYNC) == 0 {
            return true
        }
        let err = errno
        guard err == ENOTSUP || err == EINVAL || err == ENOTTY else {
            return false
        }
        #endif
        return fsync(fd) == 0
    }

    static func syncDirectory(at directoryURL: URL) -> Bool {
        let dirFd = open(directoryURL.path, O_RDONLY)
        guard dirFd >= 0 else { return false }
        let synced = fsync(dirFd) == 0
        let closed = close(dirFd) == 0
        return synced && closed
    }

    static func ensurePrivateDirectory(at url: URL) throws {
        if isSymbolicLink(at: url) {
            throw TraceStoreError.symlinkDirectory
        }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDir) {
            guard isDir.boolValue else { throw TraceStoreError.directoryUnavailable }
            return
        }
        try fm.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        _ = chmod(url.path, S_IRWXU)
    }

    static func usableSpaceBytes(at directoryURL: URL) -> Int64 {
        do {
            let values = try directoryURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
            if let important = values.volumeAvailableCapacityForImportantUsage {
                return important
            }
            if let standard = values.volumeAvailableCapacity {
                return Int64(standard)
            }
        } catch {
            // Fall through to statvfs fallback.
        }
        var statBuf = statvfs()
        guard statvfs(directoryURL.path, &statBuf) == 0 else {
            return 0
        }
        return Int64(statBuf.f_bavail) * Int64(statBuf.f_frsize)
    }

    static func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return true }
            var written = 0
            let total = rawBuffer.count
            while written < total {
                let count = write(fd, baseAddress.advanced(by: written), total - written)
                if count > 0 {
                    written += count
                } else if count == -1 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    static func writeAtomicDurable(
        data: Data,
        to targetURL: URL,
        modificationTimeMs: Int64? = nil
    ) throws {
        if isSymbolicLink(at: targetURL) {
            throw TraceStoreError.symlinkDirectory
        }
        let parentURL = targetURL.deletingLastPathComponent()
        try ensurePrivateDirectory(at: parentURL)

        let tempURL = parentURL.appendingPathComponent(".\(targetURL.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw TraceStoreError.ioError("open temp failed: \(errno)")
        }

        let wrote = writeAll(fd: fd, data: data)
        let synced = wrote && syncDescriptor(fd)
        let closed = close(fd) == 0
        guard wrote && synced && closed else {
            unlink(tempURL.path)
            throw TraceStoreError.ioError("write/sync temp failed")
        }

        if let modificationTimeMs {
            setModificationTimeMs(modificationTimeMs, at: tempURL)
        }

        guard rename(tempURL.path, targetURL.path) == 0 else {
            let err = errno
            unlink(tempURL.path)
            throw TraceStoreError.ioError("rename failed: \(err)")
        }
        _ = syncDirectory(at: parentURL)
    }

    static func appendDurable(data: Data, to targetURL: URL) throws {
        let fd = open(targetURL.path, O_WRONLY | O_CREAT | O_APPEND, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw TraceStoreError.ioError("open append failed: \(errno)")
        }
        let wrote = writeAll(fd: fd, data: data)
        let closed = close(fd) == 0
        guard wrote && closed else {
            throw TraceStoreError.ioError("append failed")
        }
    }

    static func streamFile(at url: URL, maxBytes: Int, onChunk: (Data) throws -> Void) throws {
        guard isRegularFile(at: url) else {
            throw TraceStoreError.ioError("not a regular file")
        }
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else {
            throw TraceStoreError.ioError("open read failed: \(errno)")
        }
        defer { _ = close(fd) }

        var totalRead = 0
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = buffer.withUnsafeMutableBytes { rawBuffer in
                read(fd, rawBuffer.baseAddress, rawBuffer.count)
            }
            if count > 0 {
                totalRead += count
                if totalRead > maxBytes {
                    throw TraceStoreError.capacityExceeded
                }
                try onChunk(Data(buffer[0..<count]))
            } else if count == 0 {
                return
            } else if errno == EINTR {
                continue
            } else {
                throw TraceStoreError.ioError("read failed: \(errno)")
            }
        }
    }

    static func readBounded(at url: URL, maxBytes: Int) throws -> Data {
        guard isRegularFile(at: url) else {
            throw TraceStoreError.ioError("not a regular file")
        }
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else {
            throw TraceStoreError.ioError("open read failed: \(errno)")
        }
        defer { _ = close(fd) }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8_192)
        while true {
            let count = buffer.withUnsafeMutableBytes { rawBuffer in
                read(fd, rawBuffer.baseAddress, rawBuffer.count)
            }
            if count > 0 {
                if data.count + count > maxBytes {
                    throw TraceStoreError.capacityExceeded
                }
                data.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                return data
            } else if errno == EINTR {
                continue
            } else {
                throw TraceStoreError.ioError("read failed: \(errno)")
            }
        }
    }
}

/// Pure Swift + Darwin `libz` gzip codec (zero external SwiftPM dependencies).
internal enum GzipCodec {
    static func compress(_ input: Data, maxOutputBytes: Int) throws -> Data {
        #if canImport(zlib)
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            MAX_WBITS + 16,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw TraceStoreError.compressionFailed("deflateInit2 failed: \(initStatus)")
        }
        defer { _ = deflateEnd(&stream) }

        var output = Data()
        let chunkSize = 16_384
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        var finished = false
        try input.withUnsafeBytes { rawIn in
            var inputOffset = 0
            while !finished {
                let remaining = rawIn.count - inputOffset
                let availIn = uInt(min(remaining, Int(uInt.max)))
                if let base = rawIn.baseAddress?.assumingMemoryBound(to: Bytef.self) {
                    stream.next_in = UnsafeMutablePointer(mutating: base.advanced(by: inputOffset))
                } else {
                    stream.next_in = nil
                }
                stream.avail_in = availIn
                let flush = (remaining <= Int(availIn)) ? Z_FINISH : Z_NO_FLUSH

                repeat {
                    let (status, produced) = try chunk.withUnsafeMutableBytes { rawOut -> (Int32, Int) in
                        stream.next_out = rawOut.baseAddress?.assumingMemoryBound(to: Bytef.self)
                        stream.avail_out = uInt(rawOut.count)
                        let code = deflate(&stream, flush)
                        guard code == Z_OK || code == Z_STREAM_END else {
                            throw TraceStoreError.compressionFailed("deflate failed: \(code)")
                        }
                        return (code, rawOut.count - Int(stream.avail_out))
                    }
                    if output.count + produced > maxOutputBytes {
                        throw TraceStoreError.compressionFailed("compression bound exceeded")
                    }
                    if produced > 0 {
                        output.append(contentsOf: chunk[0..<produced])
                    }
                    if status == Z_STREAM_END {
                        finished = true
                        break
                    }
                } while stream.avail_out == 0

                inputOffset += Int(availIn) - Int(stream.avail_in)
            }
        }
        return output
        #else
        throw TraceStoreError.compressionFailed("zlib unavailable")
        #endif
    }

    static func decompressFile(at url: URL, maxOutputBytes: Int, onChunk: (Data) throws -> Void) throws {
        #if canImport(zlib)
        guard DiagnosticsFS.isRegularFile(at: url) else {
            throw TraceStoreError.ioError("not a regular file")
        }
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else {
            throw TraceStoreError.ioError("open gzip failed: \(errno)")
        }
        defer { _ = DiagnosticsFS.closeDescriptor(fd) }

        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            MAX_WBITS + 16,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw TraceStoreError.decompressionFailed("inflateInit2 failed: \(initStatus)")
        }
        defer { _ = inflateEnd(&stream) }

        var inBuffer = [UInt8](repeating: 0, count: 16_384)
        var outBuffer = [UInt8](repeating: 0, count: 16_384)
        var totalProduced = 0
        var finished = false

        while !finished {
            var fetched = 0
            while true {
                let count = inBuffer.withUnsafeMutableBytes { rawIn in
                    read(fd, rawIn.baseAddress, rawIn.count)
                }
                if count >= 0 {
                    fetched = count
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    throw TraceStoreError.ioError("read gzip failed: \(errno)")
                }
            }
            if fetched == 0 {
                throw TraceStoreError.decompressionFailed("truncated gzip stream")
            }

            try inBuffer.withUnsafeBytes { rawIn in
                guard let base = rawIn.baseAddress?.assumingMemoryBound(to: Bytef.self) else {
                    throw TraceStoreError.decompressionFailed("missing gzip buffer")
                }
                stream.next_in = UnsafeMutablePointer(mutating: base)
                stream.avail_in = uInt(fetched)

                while stream.avail_in > 0 && !finished {
                    var produced = 0
                    var status: Int32 = Z_OK
                    repeat {
                        (status, produced) = outBuffer.withUnsafeMutableBytes { rawOut -> (Int32, Int) in
                            stream.next_out = rawOut.baseAddress?.assumingMemoryBound(to: Bytef.self)
                            stream.avail_out = uInt(rawOut.count)
                            let code = inflate(&stream, Z_NO_FLUSH)
                            return (code, rawOut.count - Int(stream.avail_out))
                        }
                        if produced > 0 {
                            totalProduced += produced
                            if totalProduced > maxOutputBytes {
                                throw TraceStoreError.decompressionFailed("decompressed size exceeded limit")
                            }
                            try onChunk(Data(outBuffer[0..<produced]))
                        }
                        switch status {
                        case Z_STREAM_END:
                            finished = true
                        case Z_OK:
                            break
                        case Z_BUF_ERROR:
                            if stream.avail_in == 0 {
                                // Current input chunk exhausted right on a 16 KiB output boundary; fetch next input chunk.
                                break
                            }
                            throw TraceStoreError.decompressionFailed("inflate failed: \(status)")
                        default:
                            throw TraceStoreError.decompressionFailed("inflate failed: \(status)")
                        }
                    } while !finished && stream.avail_out == 0 && status != Z_BUF_ERROR
                }
            }
        }

        // Ensure no trailing garbage follows the gzip stream.
        guard stream.avail_in == 0 else {
            throw TraceStoreError.decompressionFailed("trailing bytes after gzip stream")
        }
        var extraByte: UInt8 = 0
        while true {
            let count = read(fd, &extraByte, 1)
            if count == 0 {
                break
            } else if count > 0 {
                throw TraceStoreError.decompressionFailed("trailing bytes after gzip stream")
            } else if errno == EINTR {
                continue
            } else {
                throw TraceStoreError.ioError("trailing check read failed: \(errno)")
            }
        }
        #else
        throw TraceStoreError.decompressionFailed("zlib unavailable")
        #endif
    }

    static func decompress(_ input: Data, maxOutputBytes: Int) throws -> Data {
        #if canImport(zlib)
        guard !input.isEmpty else {
            throw TraceStoreError.decompressionFailed("empty gzip input")
        }
        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            MAX_WBITS + 16,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw TraceStoreError.decompressionFailed("inflateInit2 failed: \(initStatus)")
        }
        defer { _ = inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 16_384
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        var finished = false

        try input.withUnsafeBytes { rawIn in
            guard let base = rawIn.baseAddress?.assumingMemoryBound(to: Bytef.self) else {
                throw TraceStoreError.decompressionFailed("missing gzip bytes")
            }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(rawIn.count)

            while !finished {
                let (status, produced) = chunk.withUnsafeMutableBytes { rawOut -> (Int32, Int) in
                    stream.next_out = rawOut.baseAddress?.assumingMemoryBound(to: Bytef.self)
                    stream.avail_out = uInt(rawOut.count)
                    let code = inflate(&stream, Z_NO_FLUSH)
                    return (code, rawOut.count - Int(stream.avail_out))
                }
                if produced > 0 {
                    if output.count + produced > maxOutputBytes {
                        throw TraceStoreError.decompressionFailed("decompressed size exceeded limit")
                    }
                    output.append(contentsOf: chunk[0..<produced])
                }
                switch status {
                case Z_STREAM_END:
                    finished = true
                case Z_OK:
                    if stream.avail_in == 0 && produced == 0 {
                        throw TraceStoreError.decompressionFailed("truncated gzip stream")
                    }
                default:
                    throw TraceStoreError.decompressionFailed("inflate failed: \(status)")
                }
            }
            guard stream.avail_in == 0 else {
                throw TraceStoreError.decompressionFailed("trailing bytes after gzip stream")
            }
        }
        return output
        #else
        throw TraceStoreError.decompressionFailed("zlib unavailable")
        #endif
    }
}

/// Asynchronous, bounded JSONL diagnostic journal with rotation, verified gzip archiving,
/// birth-time-pinned 7-day retention, and deterministic crash recovery.
public actor TraceStore {
    public static let defaultQueueCapacity = 512
    public static let defaultMaxFileBytes: Int64 = 256 * 1024
    public static let defaultMaxTotalBytes: Int64 = 8 * 1024 * 1024
    public static let defaultMaxAgeMs: Int64 = 7 * 24 * 60 * 60 * 1000
    public static let maxKindChars = 8_192
    public static let maxFields = 64
    public static let maxFieldsChars = 8_192

    private struct PendingRecord: Sendable {
        let kind: String
        let fields: [String: String]
        let wallclockMs: Int64
        let monotonicNs: UInt64
    }

    private final class QueueState: @unchecked Sendable {
        private let lock = NSLock()
        private let capacity: Int
        private var buffer: [PendingRecord] = []
        private var drainScheduled = false
        private var closed = false
        private var droppedValue: Int64 = 0

        init(capacity: Int) {
            self.capacity = capacity
            self.buffer.reserveCapacity(min(capacity, 64))
        }

        /// Returns `true` if caller should launch a background drain loop.
        func enqueue(_ item: PendingRecord) -> Bool {
            lock.withLock {
                if closed || buffer.count >= capacity {
                    droppedValue += 1
                    return false
                }
                buffer.append(item)
                if drainScheduled {
                    return false
                }
                drainScheduled = true
                return true
            }
        }

        func incrementDropped() {
            lock.withLock { droppedValue += 1 }
        }

        func popAllForFlush() -> [PendingRecord] {
            lock.withLock {
                guard !buffer.isEmpty else { return [] }
                let items = buffer
                buffer.removeAll(keepingCapacity: true)
                return items
            }
        }

        func popAllOrMarkIdle() -> [PendingRecord]? {
            lock.withLock {
                if buffer.isEmpty {
                    drainScheduled = false
                    return nil
                }
                let items = buffer
                buffer.removeAll(keepingCapacity: true)
                return items
            }
        }

        func markClosed() {
            lock.withLock { closed = true }
        }

        var isClosed: Bool {
            lock.withLock { closed }
        }

        var dropped: Int64 {
            lock.withLock { droppedValue }
        }
    }

    private static let segmentNameRegex = try! NSRegularExpression(
        pattern: #"\Atrace-[0-9]{20}\.jsonl(?:\.gz(?:\.tmp)?)?\z"#
    )

    public let directory: URL
    public let sessionId: String

    private let maxFileBytes: Int64
    private let maxFiles: Int
    private let maxTotalBytes: Int64
    private let maxAgeMs: Int64
    private let appInfo: TraceAppInfo?
    private let nowMs: @Sendable () -> Int64
    private let queue: QueueState

    private var sequence: Int64 = 0
    private var fileIndex: Int64 = 0
    private var activeURL: URL?
    private var segmentBirth: [String: Int64] = [:]
    private var initialized = false
    private var retentionEvictedFiles: Int64 = 0
    private var errors: Int64 = 0
    private var lastError = ""

    public init(
        directory: URL,
        queueCapacity: Int = defaultQueueCapacity,
        maxFileBytes: Int64 = defaultMaxFileBytes,
        maxFiles: Int = Int.max,
        appInfo: TraceAppInfo? = nil,
        maxTotalBytes: Int64 = defaultMaxTotalBytes,
        maxAgeMs: Int64 = defaultMaxAgeMs,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) },
        sessionId: String = UUID().uuidString.lowercased()
    ) {
        precondition(queueCapacity > 0 && maxFileBytes > 0 && maxFiles > 0 && maxTotalBytes > 0 && maxAgeMs > 0)
        self.directory = directory.standardizedFileURL
        self.sessionId = sessionId
        self.maxFileBytes = maxFileBytes
        self.maxFiles = maxFiles
        self.maxTotalBytes = maxTotalBytes
        self.maxAgeMs = maxAgeMs
        self.appInfo = appInfo
        self.nowMs = nowMs
        self.queue = QueueState(capacity: queueCapacity)
    }

    /// Never performs disk I/O or waits for queue capacity on the calling thread.
    /// Silently drops records beyond the bounded queue capacity while incrementing `dropped`.
    public nonisolated func record(kind: String, fields: [String: String] = [:]) {
        let fieldCharSum = fields.reduce(Int64(0)) { $0 + Int64($1.key.count) + Int64($1.value.count) }
        if kind.count > Self.maxKindChars || fields.count > Self.maxFields || fieldCharSum > Int64(Self.maxFieldsChars) {
            queue.incrementDropped()
            return
        }
        let item = PendingRecord(
            kind: kind,
            fields: fields,
            wallclockMs: nowMs(),
            monotonicNs: DispatchTime.now().uptimeNanoseconds
        )
        if queue.enqueue(item) {
            Task { [weak self] in
                await self?.drainFromBackground()
            }
        }
    }

    public nonisolated var currentDroppedCount: Int64 {
        queue.dropped
    }

    public func droppedCount() -> Int64 {
        queue.dropped
    }

    public func errorsCount() -> Int64 {
        errors
    }

    public func retentionEvictedFilesCount() -> Int64 {
        retentionEvictedFiles
    }

    public func status() -> String {
        let state = queue.isClosed ? "closed" : "active"
        let suffix = lastError.isEmpty ? "" : " lastError=\(lastError)"
        return "\(state) dropped=\(queue.dropped) errors=\(errors) retentionEvictedFiles=\(retentionEvictedFiles)\(suffix)"
    }

    public func close() {
        queue.markClosed()
    }

    public func flush() async {
        drainPendingSynchronously()
    }

    private func drainPendingSynchronously() {
        while true {
            let batch = queue.popAllForFlush()
            if batch.isEmpty { break }
            for item in batch {
                writeRecord(item)
            }
        }
    }

    public func storageInfo() throws -> TraceStorageInfo {
        try prepare()
        trim()
        return TraceStorageInfo(bytes: bytesUsed(), files: ownedFiles().count)
    }

    public func clear() throws -> TraceStorageInfo {
        try prepare()
        for url in ownedFiles() {
            removeFile(url, countAsRetention: false)
        }
        return TraceStorageInfo(bytes: bytesUsed(), files: ownedFiles().count)
    }

    /// Executes the entire export (`drain` -> `prepare`/`trim` -> freeze metadata -> stream all segments
    /// -> emit extra entries) synchronously in a single actor turn with zero suspension points, so
    /// concurrent `record()`/`clear()`/`trim()` calls cannot mutate or delete segments mid-export.
    public func exportStreaming(
        extraEntries: [TraceExportEntry] = [],
        writeMetadata: @Sendable (Data) throws -> Void,
        writeSegment: @Sendable (_ name: String, _ stream: ((Data) throws -> Void) throws -> Void) throws -> Void,
        writeExtra: @Sendable (TraceExportEntry) throws -> Void
    ) throws {
        drainPendingSynchronously()
        try prepare()
        trim()

        let safeExtras = collectSafeExtraEntries(extraEntries)
        let metadataJSON = buildMetadataJSON(safeExtras: safeExtras)
        try writeMetadata(metadataJSON)

        let maxBytes = Int(maxFileBytes)
        for url in segments() {
            let rawName = rawSegmentName(for: url.lastPathComponent)
            try writeSegment(rawName) { emit in
                if url.lastPathComponent.hasSuffix(".gz") {
                    try GzipCodec.decompressFile(at: url, maxOutputBytes: maxBytes, onChunk: emit)
                } else {
                    try DiagnosticsFS.streamFile(at: url, maxBytes: maxBytes, onChunk: emit)
                }
            }
        }

        for extra in safeExtras {
            try writeExtra(extra)
        }
    }

    /// Drains all accepted records, decompresses archived `.jsonl.gz` segments to plain JSONL,
    /// and returns an in-memory snapshot (for tests and small exports).
    public func exportSnapshot(extraEntries: [TraceExportEntry] = []) async throws -> TraceStoreSnapshot {
        drainPendingSynchronously()
        try prepare()
        trim()

        let safeExtras = collectSafeExtraEntries(extraEntries)
        let metadataJSON = buildMetadataJSON(safeExtras: safeExtras)
        var exportedSegments: [(name: String, data: Data)] = []
        for url in segments() {
            let rawName = rawSegmentName(for: url.lastPathComponent)
            let data = try readSegmentBytes(url)
            exportedSegments.append((name: rawName, data: data))
        }

        return TraceStoreSnapshot(
            sessionId: sessionId,
            metadataJSON: metadataJSON,
            segments: exportedSegments,
            extraEntries: safeExtras,
            lastSequence: sequence,
            dropped: queue.dropped,
            errors: errors,
            retentionEvictedFiles: retentionEvictedFiles,
            lastError: lastError
        )
    }

    private func buildMetadataJSON(safeExtras: [TraceExportEntry]) -> Data {
        let extrasField: String
        if safeExtras.isEmpty {
            extrasField = ""
        } else {
            let names = safeExtras.map { TraceJson.quote($0.name) }.joined(separator: ",")
            extrasField = ",\"extraEntries\":[\(names)]"
        }

        let metadataString =
            "{\"schema\":1,\"sessionId\":\(TraceJson.quote(sessionId))," +
            "\"retentionEvictedFiles\":\(retentionEvictedFiles)," +
            "\"dropped\":\(queue.dropped)," +
            "\"errors\":\(errors)," +
            "\"lastError\":\(TraceJson.quote(lastError))," +
            "\"lastSequence\":\(sequence)," +
            "\"exporterApp\":\(appJSON())\(extrasField)}"
        return Data(metadataString.utf8)
    }

    // MARK: - Private Worker

    private func drainFromBackground() {
        while let batch = queue.popAllOrMarkIdle() {
            for item in batch {
                writeRecord(item)
            }
        }
    }

    private func writeRecord(_ item: PendingRecord) {
        do {
            sequence += 1
            let fieldsJSON = item.fields
                .sorted { $0.key < $1.key }
                .map { "\(TraceJson.quote($0.key)):\(TraceJson.quote($0.value))" }
                .joined(separator: ",")
            let line =
                "{\"sessionId\":\(TraceJson.quote(sessionId)),\"seq\":\(sequence)," +
                "\"wallclockMs\":\(item.wallclockMs),\"monotonicNs\":\(item.monotonicNs)," +
                "\"app\":\(appJSON()),\"kind\":\(TraceJson.quote(item.kind)),\"fields\":{\(fieldsJSON)}}\n"
            let bytes = Data(line.utf8)
            guard Int64(bytes.count) <= maxFileBytes else {
                queue.incrementDropped()
                return
            }

            try prepare()
            trim()

            var target = activeURL
            if target == nil || DiagnosticsFS.fileSize(at: target!) + Int64(bytes.count) > maxFileBytes {
                let previous = target
                activeURL = nil
                if let previous {
                    compress(previous)
                }
                fileIndex += 1
                let name = String(format: "trace-%020lld.jsonl", fileIndex)
                let newURL = directory.appendingPathComponent(name)
                let fd = open(newURL.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
                guard fd >= 0 else {
                    throw TraceStoreError.ioError("Cannot create journal segment")
                }
                _ = DiagnosticsFS.closeDescriptor(fd)
                activeURL = newURL
                target = newURL
                trim()
            }

            guard let activeTarget = target else { return }
            try reserve(extra: Int64(bytes.count), protected: [activeTarget.lastPathComponent])
            let wasEmpty = DiagnosticsFS.fileSize(at: activeTarget) == 0
            try DiagnosticsFS.appendDurable(data: bytes, to: activeTarget)

            // Pin segment mtime to creation wallclock so appends/compression never extend retention.
            if wasEmpty {
                DiagnosticsFS.setModificationTimeMs(item.wallclockMs, at: activeTarget)
                segmentBirth[activeTarget.lastPathComponent] = item.wallclockMs
            } else if let birth = segmentBirth[activeTarget.lastPathComponent] {
                DiagnosticsFS.setModificationTimeMs(birth, at: activeTarget)
            } else {
                segmentBirth[activeTarget.lastPathComponent] = DiagnosticsFS.modificationTimeMs(at: activeTarget)
            }
        } catch {
            queue.incrementDropped()
            recordError(error)
        }
    }

    private func appJSON() -> String {
        guard let appInfo else { return "null" }
        return "{\"versionName\":\(TraceJson.quote(appInfo.versionName))," +
            "\"versionCode\":\(appInfo.versionCode)," +
            "\"buildType\":\(TraceJson.quote(appInfo.buildType))}"
    }

    private func matchesSegmentName(_ name: String) -> Bool {
        let range = NSRange(name.startIndex..<name.endIndex, in: name)
        return Self.segmentNameRegex.firstMatch(in: name, options: [], range: range) != nil
    }

    private func rawSegmentName(for name: String) -> String {
        name.hasSuffix(".gz") ? String(name.dropLast(3)) : name
    }

    private func allFiles() -> [URL] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return []
        }
        return entries.filter { DiagnosticsFS.isRegularFile(at: $0) }
    }

    private func ownedFiles() -> [URL] {
        allFiles().filter { matchesSegmentName($0.lastPathComponent) }
    }

    private func bytesUsed() -> Int64 {
        allFiles().reduce(Int64(0)) { $0 + DiagnosticsFS.fileSize(at: $1) }
    }

    private func segments() -> [URL] {
        var grouped: [String: [URL]] = [:]
        for url in ownedFiles() where !url.lastPathComponent.hasSuffix(".tmp") {
            let key = rawSegmentName(for: url.lastPathComponent)
            grouped[key, default: []].append(url)
        }
        return grouped.keys.sorted().compactMap { key -> URL? in
            guard let group = grouped[key] else { return nil }
            // Authoritative raw `.jsonl` wins until compression completes and deletes it.
            return group.first(where: { $0.lastPathComponent.hasSuffix(".jsonl") }) ?? group.first
        }
    }

    private func removeFile(_ url: URL, countAsRetention: Bool) {
        if unlink(url.path) == 0 || errno == ENOENT {
            let name = url.lastPathComponent
            if activeURL?.lastPathComponent == name {
                activeURL = nil
            }
            segmentBirth.removeValue(forKey: name)
            if countAsRetention {
                retentionEvictedFiles += 1
            }
        }
    }

    @discardableResult
    private func removeSegment(_ url: URL) -> Int64 {
        let rawName = rawSegmentName(for: url.lastPathComponent)
        let gzName = rawName + ".gz"
        var freed: Int64 = 0
        for file in ownedFiles() where file.lastPathComponent == rawName || file.lastPathComponent == gzName {
            freed += DiagnosticsFS.fileSize(at: file)
            removeFile(file, countAsRetention: true)
        }
        return freed
    }

    private func reserve(extra: Int64, protected: Set<String> = []) throws {
        guard extra <= maxTotalBytes else { throw TraceStoreError.capacityExceeded }
        var used = bytesUsed()
        if used <= maxTotalBytes - extra { return }
        for file in segments() {
            let name = file.lastPathComponent
            let rawName = rawSegmentName(for: name)
            if protected.contains(name) || protected.contains(rawName) || name == activeURL?.lastPathComponent {
                continue
            }
            used -= removeSegment(file)
            if used <= maxTotalBytes - extra { return }
        }
        throw TraceStoreError.capacityExceeded
    }

    private func trim() {
        let now = nowMs()
        for file in segments() {
            let mtime = DiagnosticsFS.modificationTimeMs(at: file)
            if now >= mtime && now - mtime >= maxAgeMs {
                removeSegment(file)
            }
        }
        let current = segments()
        if current.count > maxFiles {
            for file in current.prefix(current.count - maxFiles) {
                removeSegment(file)
            }
        }
        try? reserve(extra: 0)
    }

    private func compress(_ rawURL: URL) {
        let rawSize = DiagnosticsFS.fileSize(at: rawURL)
        guard rawURL.lastPathComponent != activeURL?.lastPathComponent,
              DiagnosticsFS.isRegularFile(at: rawURL),
              rawSize > 0 else {
            return
        }
        let gzURL = directory.appendingPathComponent(rawURL.lastPathComponent + ".gz")
        let tempURL = directory.appendingPathComponent(rawURL.lastPathComponent + ".gz.tmp")

        defer {
            if DiagnosticsFS.isRegularFile(at: tempURL) {
                _ = unlink(tempURL.path)
            }
        }

        do {
            let bound = rawSize + rawSize / 1_000 + 128
            guard bound <= maxTotalBytes - bytesUsed(),
                  DiagnosticsFS.usableSpaceBytes(at: directory) >= bound + 1_024 * 1_024 else {
                return
            }
            guard !FileManager.default.fileExists(atPath: tempURL.path),
                  !FileManager.default.fileExists(atPath: gzURL.path) else {
                return
            }

            let birthMs = segmentBirth[rawURL.lastPathComponent] ?? DiagnosticsFS.modificationTimeMs(at: rawURL)
            let rawData = try DiagnosticsFS.readBounded(at: rawURL, maxBytes: Int(maxFileBytes))
            let compressed = try GzipCodec.compress(rawData, maxOutputBytes: Int(bound))

            let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
            guard fd >= 0 else {
                throw TraceStoreError.ioError("open gz temp failed")
            }
            let wrote = DiagnosticsFS.writeAll(fd: fd, data: compressed)
            let synced = wrote && DiagnosticsFS.syncDescriptor(fd)
            let closed = DiagnosticsFS.closeDescriptor(fd)
            guard wrote && synced && closed else {
                throw TraceStoreError.ioError("write gz temp failed")
            }

            // Byte-for-byte decompression verification before publishing archive.
            let roundtrip = try DiagnosticsFS.readBounded(at: tempURL, maxBytes: Int(bound))
            let verified = try GzipCodec.decompress(roundtrip, maxOutputBytes: Int(maxFileBytes))
            guard verified == rawData else {
                throw TraceStoreError.compressionFailed("gzip roundtrip mismatch")
            }

            DiagnosticsFS.setModificationTimeMs(birthMs, at: tempURL)
            guard rename(tempURL.path, gzURL.path) == 0 else {
                throw TraceStoreError.ioError("rename gz failed: \(errno)")
            }
            segmentBirth[gzURL.lastPathComponent] = birthMs
            _ = DiagnosticsFS.syncDirectory(at: directory)
            removeFile(rawURL, countAsRetention: false)
        } catch {
            recordError(error)
        }
    }

    private func readSegmentBytes(_ url: URL) throws -> Data {
        if url.lastPathComponent.hasSuffix(".gz") {
            let compressed = try DiagnosticsFS.readBounded(at: url, maxBytes: Int(maxTotalBytes))
            return try GzipCodec.decompress(compressed, maxOutputBytes: Int(maxFileBytes))
        }
        return try DiagnosticsFS.readBounded(at: url, maxBytes: Int(maxFileBytes))
    }

    private func prepare() throws {
        if initialized { return }
        try DiagnosticsFS.ensurePrivateDirectory(at: directory)

        let owned = ownedFiles()
        var maxIdx: Int64 = 0
        for file in owned {
            let name = file.lastPathComponent
            if name.hasPrefix("trace-") {
                let digits = name.dropFirst("trace-".count).prefix(while: { $0.isNumber })
                if let idx = Int64(digits), idx > maxIdx {
                    maxIdx = idx
                }
            }
        }
        fileIndex = maxIdx

        // Clean leftover temp files from interrupted compressions.
        for file in owned where file.lastPathComponent.hasSuffix(".tmp") {
            removeFile(file, countAsRetention: false)
        }

        // Reconcile duplicate raw + gz segments deterministically.
        for raw in ownedFiles() where raw.lastPathComponent.hasSuffix(".jsonl") {
            let gz = directory.appendingPathComponent(raw.lastPathComponent + ".gz")
            guard matchesSegmentName(gz.lastPathComponent), DiagnosticsFS.isRegularFile(at: gz) else {
                continue
            }
            let rawData: Data
            do {
                rawData = try DiagnosticsFS.readBounded(at: raw, maxBytes: Int(maxFileBytes))
            } catch {
                // Failed to read raw: preserve both copies so a valid .gz is never lost.
                recordError(error)
                continue
            }
            let gzData: Data
            do {
                gzData = try DiagnosticsFS.readBounded(at: gz, maxBytes: Int(maxTotalBytes))
            } catch {
                // Failed to read gz (I/O or limit): preserve both copies rather than guessing corruption.
                recordError(error)
                continue
            }
            let decompressed: Data
            do {
                decompressed = try GzipCodec.decompress(gzData, maxOutputBytes: Int(maxFileBytes))
            } catch {
                // Confirmed corrupt gz while authoritative raw is readable: remove bad gz.
                removeFile(gz, countAsRetention: false)
                recordError(error)
                continue
            }
            if decompressed == rawData {
                _ = DiagnosticsFS.syncDirectory(at: directory)
                removeFile(raw, countAsRetention: false)
            } else {
                removeFile(gz, countAsRetention: false)
            }
        }

        trim()
        for raw in segments() where raw.lastPathComponent.hasSuffix(".jsonl") {
            compress(raw)
        }
        initialized = true
    }

    private func collectSafeExtraEntries(_ entries: [TraceExportEntry]) -> [TraceExportEntry] {
        var seen = Set<String>()
        var result: [TraceExportEntry] = []
        result.reserveCapacity(entries.count)
        for entry in entries where isSafeExtraEntryName(entry.name) && seen.insert(entry.name).inserted {
            result.append(entry)
        }
        return result
    }

    private func isSafeExtraEntryName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 256 else { return false }
        if name == "metadata.json" || name.hasPrefix("/") || name.hasSuffix("/") || name.contains("\\") {
            return false
        }
        if name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return false
        }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        if parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) {
            return false
        }
        if matchesSegmentName(name) {
            return false
        }
        return true
    }

    private func recordError(_ error: Error) {
        errors += 1
        lastError = String(describing: type(of: error))
    }
}
