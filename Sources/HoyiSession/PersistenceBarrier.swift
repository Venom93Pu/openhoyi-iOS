import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// POSIX atomic durable file writer using temp file creation, full write loop,
/// `fcntl(fd, F_FULLFSYNC)` (with `fsync` fallback only for `ENOTSUP`/`EINVAL`/`ENOTTY`),
/// atomic `rename`, and parent directory `fsync`.
public enum DurableFileStore {
    public static func syncDescriptor(_ fd: Int32) -> Bool {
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

    public static func syncDirectory(at directoryURL: URL) -> Bool {
        let dirFd = open(directoryURL.path, O_RDONLY)
        guard dirFd >= 0 else { return false }
        let synced = fsync(dirFd) == 0
        let closed = close(dirFd) == 0
        return synced && closed
    }

    public static func writeAtomicDurable(
        data: Data,
        to targetURL: URL,
        fileManager: FileManager = .default,
        beforeRename: (() -> Bool)? = nil
    ) -> Bool {
        let parentURL = targetURL.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true)
        } catch {
            return false
        }

        let tempURL = parentURL.appendingPathComponent(".\(targetURL.lastPathComponent).\(UUID().uuidString).tmp")
        let tempPath = tempURL.path
        let targetPath = targetURL.path

        let fd = open(tempPath, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return false }

        var writeSucceeded = true
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var written = 0
            let total = rawBuffer.count
            while written < total {
                let count = write(fd, baseAddress.advanced(by: written), total - written)
                if count > 0 {
                    written += count
                } else if count == -1 && errno == EINTR {
                    continue
                } else {
                    writeSucceeded = false
                    break
                }
            }
        }

        let synced = writeSucceeded && syncDescriptor(fd)
        let closed = close(fd) == 0
        guard writeSucceeded && synced && closed else {
            unlink(tempPath)
            return false
        }

        if let beforeRename, !beforeRename() {
            unlink(tempPath)
            return false
        }

        guard rename(tempPath, targetPath) == 0 else {
            unlink(tempPath)
            return false
        }

        return syncDirectory(at: parentURL)
    }

    public static func removeDurable(at targetURL: URL) -> Bool {
        if unlink(targetURL.path) == 0 {
            return syncDirectory(at: targetURL.deletingLastPathComponent())
        }
        if errno == ENOENT {
            return true
        }
        return false
    }

    public static func readData(at targetURL: URL) throws -> Data? {
        let fd = open(targetURL.path, O_RDONLY)
        if fd < 0 {
            if errno == ENOENT {
                return nil
            }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { _ = close(fd) }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = buffer.withUnsafeMutableBytes { rawBuffer in
                read(fd, rawBuffer.baseAddress, rawBuffer.count)
            }
            if count > 0 {
                data.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                return data
            } else if errno == EINTR {
                continue
            } else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }
}

public struct RecoveryRecordStorage<Record: Codable & Equatable & Sendable>: Sendable {
    public let read: @Sendable () -> Record
    public let write: @Sendable (Record) -> Bool

    public init(
        read: @escaping @Sendable () -> Record,
        write: @escaping @Sendable (Record) -> Bool
    ) {
        self.read = read
        self.write = write
    }

    public static func jsonFile(
        url: URL,
        defaultWhenMissing: Record,
        corruptedFallback: Record
    ) -> RecoveryRecordStorage<Record> {
        RecoveryRecordStorage(
            read: {
                do {
                    guard let data = try DurableFileStore.readData(at: url) else {
                        return defaultWhenMissing
                    }
                    return try JSONDecoder().decode(Record.self, from: data)
                } catch {
                    return corruptedFallback
                }
            },
            write: { value in
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                guard let data = try? encoder.encode(value) else {
                    return false
                }
                return DurableFileStore.writeAtomicDurable(data: data, to: url)
            }
        )
    }
}

public struct RecoveryMarkerStorage<Record: Codable & Equatable & Sendable>: Sendable {
    public let exists: @Sendable () -> Bool
    public let read: @Sendable () -> Record?
    public let write: @Sendable (Record) -> Bool
    public let clear: @Sendable () -> Bool

    public init(
        exists: @escaping @Sendable () -> Bool,
        read: @escaping @Sendable () -> Record?,
        write: @escaping @Sendable (Record) -> Bool,
        clear: @escaping @Sendable () -> Bool
    ) {
        self.exists = exists
        self.read = read
        self.write = write
        self.clear = clear
    }

    public static func jsonFile(
        url: URL,
        corruptedFallback: Record
    ) -> RecoveryMarkerStorage<Record> {
        RecoveryMarkerStorage(
            exists: {
                FileManager.default.fileExists(atPath: url.path)
            },
            read: {
                do {
                    guard let data = try DurableFileStore.readData(at: url) else {
                        return nil
                    }
                    return try JSONDecoder().decode(Record.self, from: data)
                } catch {
                    return corruptedFallback
                }
            },
            write: { value in
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                guard let data = try? encoder.encode(value) else {
                    return false
                }
                return DurableFileStore.writeAtomicDurable(data: data, to: url)
            },
            clear: {
                DurableFileStore.removeDurable(at: url)
            }
        )
    }
}

/// Two-phase durable persistence barrier matching Android's `fd.sync()` contract via `F_FULLFSYNC`.
/// Writes `marker` before `record`, clears `marker` only after a non-pending `record` commit succeeds,
/// and always reads `marker` first. Any corrupted JSON marker restores the caller-supplied locked fallback.
public final class RecoveryPersistenceBarrier<Record: Codable & Equatable & Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let record: RecoveryRecordStorage<Record>
    private let marker: RecoveryMarkerStorage<Record>
    private let isPending: @Sendable (Record) -> Bool

    public init(
        record: RecoveryRecordStorage<Record>,
        marker: RecoveryMarkerStorage<Record>,
        isPending: @escaping @Sendable (Record) -> Bool
    ) {
        self.record = record
        self.marker = marker
        self.isPending = isPending
    }

    public convenience init(
        recordURL: URL,
        markerURL: URL,
        defaultRecord: Record,
        corruptedFallback: Record,
        isPending: @escaping @Sendable (Record) -> Bool
    ) {
        self.init(
            record: .jsonFile(
                url: recordURL,
                defaultWhenMissing: defaultRecord,
                corruptedFallback: corruptedFallback
            ),
            marker: .jsonFile(
                url: markerURL,
                corruptedFallback: corruptedFallback
            ),
            isPending: isPending
        )
    }

    public func read() -> Record {
        lock.withLock {
            marker.read() ?? record.read()
        }
    }

    public func write(_ value: Record) -> Bool {
        lock.withLock {
            let pendingValue = isPending(value)
            if pendingValue {
                guard marker.write(value) else { return false }
            } else if !marker.exists() {
                let previous = record.read()
                if isPending(previous), !marker.write(previous) {
                    return false
                }
            }
            guard record.write(value) else { return false }
            return pendingValue || marker.clear()
        }
    }
}

public struct TareRecordStorage: Sendable {
    public let read: @Sendable () -> Bool
    public let write: @Sendable (Bool) -> Bool

    public init(
        read: @escaping @Sendable () -> Bool,
        write: @escaping @Sendable (Bool) -> Bool
    ) {
        self.read = read
        self.write = write
    }

    public static func file(url: URL) -> TareRecordStorage {
        struct FlagPayload: Codable {
            let pending: Bool
        }
        return TareRecordStorage(
            read: {
                do {
                    guard let data = try DurableFileStore.readData(at: url) else {
                        return false
                    }
                    return try JSONDecoder().decode(FlagPayload.self, from: data).pending
                } catch {
                    return true
                }
            },
            write: { pending in
                guard let data = try? JSONEncoder().encode(FlagPayload(pending: pending)) else {
                    return false
                }
                return DurableFileStore.writeAtomicDurable(data: data, to: url)
            }
        )
    }
}

public struct TareMarkerStorage: Sendable {
    public let exists: @Sendable () -> Bool
    public let arm: @Sendable () -> Bool
    public let clear: @Sendable () -> Bool

    public init(
        exists: @escaping @Sendable () -> Bool,
        arm: @escaping @Sendable () -> Bool,
        clear: @escaping @Sendable () -> Bool
    ) {
        self.exists = exists
        self.arm = arm
        self.clear = clear
    }

    public static func file(url: URL) -> TareMarkerStorage {
        TareMarkerStorage(
            exists: {
                FileManager.default.fileExists(atPath: url.path)
            },
            arm: {
                DurableFileStore.writeAtomicDurable(data: Data([0x01]), to: url)
            },
            clear: {
                DurableFileStore.removeDurable(at: url)
            }
        )
    }
}

/// Durable tare barrier: arms `marker` before writing `record`, and clears `marker` only after
/// committing `pending == false` succeeds.
public final class TarePersistenceBarrier: @unchecked Sendable {
    private let lock = NSLock()
    private let record: TareRecordStorage
    private let marker: TareMarkerStorage

    public init(record: TareRecordStorage, marker: TareMarkerStorage) {
        self.record = record
        self.marker = marker
    }

    public convenience init(recordURL: URL, markerURL: URL) {
        self.init(record: .file(url: recordURL), marker: .file(url: markerURL))
    }

    public func read() -> Bool {
        lock.withLock {
            marker.exists() || record.read()
        }
    }

    public func write(pending: Bool) -> Bool {
        lock.withLock {
            marker.arm() && record.write(pending) && (pending || marker.clear())
        }
    }
}
