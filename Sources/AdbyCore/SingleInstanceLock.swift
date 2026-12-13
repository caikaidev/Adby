#if os(macOS)
import Foundation
import Darwin

/// Hold this descriptor for the application's lifetime. Never unlink the lock file:
/// unlinking would let a new opener lock a different inode while an old owner lives.
public final class SingleInstanceLock {
    private var descriptor: Int32 = -1
    public init() {}
    deinit { if descriptor >= 0 { close(descriptor) } }

    /// nil means ownership was acquired. A positive PID is the existing owner;
    /// zero means it is still publishing its PID.
    public func acquire(at url: URL) throws -> pid_t? {
        if descriptor >= 0 { return nil }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            defer { close(fd) }
            guard code == EWOULDBLOCK else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            var bytes = [UInt8](repeating: 0, count: 32)
            let count = pread(fd, &bytes, bytes.count, 0)
            return count > 0 ? (pid_t(String(decoding: bytes.prefix(count), as: UTF8.self)) ?? 0) : 0
        }
        let data = Array(String(getpid()).utf8)
        guard ftruncate(fd, 0) == 0, data.withUnsafeBytes({ pwrite(fd, $0.baseAddress!, $0.count, 0) }) == data.count else {
            let code = errno
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        descriptor = fd
        return nil
    }
}
#endif
