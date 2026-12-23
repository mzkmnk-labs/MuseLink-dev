import Darwin
import Foundation

extension Data {
    mutating func put<T: FixedWidthInteger>(_ number: T) {
        var little = number.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }

    func number<T: FixedWidthInteger>(at offset: Int) throws -> T {
        guard offset >= 0, offset <= count - MemoryLayout<T>.size else { throw Failure.protocolMismatch }
        return withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
    }
}

protocol Wire: AnyObject {
    var connected: Bool { get }
    func write(_ data: Data, until: ContinuousClock.Instant) throws
    func read(_ size: Int, until: ContinuousClock.Instant) throws -> Data
}

/// Exactly one synchronous owner uses a service descriptor on the device queue.
/// A single deadline covers partial reads, callbacks and all fragments.
final class Channel: Wire {
    private let fd: Int32
    init(taking fd: Int32) throws {
        guard fd >= 0 else { throw Failure.serviceUnavailable }
        self.fd = fd
        var on: Int32 = 1
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on))) == 0
        else { throw Failure.transport }
    }
    deinit { close(fd) }

    /// Detect a closed idle channel without consuming a pending AX callback.
    var connected: Bool {
        var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let result = poll(&item, 1, 0)
        if result == 0 { return true }
        guard result > 0, item.revents & Int16(POLLERR | POLLHUP | POLLNVAL) == 0 else { return false }
        var byte: UInt8 = 0
        let count = recv(fd, &byte, 1, MSG_PEEK)
        return count > 0 || (count < 0 && (errno == EAGAIN || errno == EINTR))
    }

    func write(_ data: Data, until deadline: ContinuousClock.Instant) throws {
        try data.withUnsafeBytes { ptr in
            guard let base = ptr.baseAddress else { return }
            var written = 0
            while written < ptr.count {
                try wait(Int16(POLLOUT), deadline)
                let n = send(fd, base.advanced(by: written), ptr.count - written, 0)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { throw Failure.transport }
                written += n
            }
        }
    }

    func read(_ size: Int, until deadline: ContinuousClock.Instant) throws -> Data {
        guard (0...16_777_216).contains(size) else { throw Failure.tooLarge }
        var result = Data(count: size)
        try result.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress else { return }
            var filled = 0
            while filled < ptr.count {
                try wait(Int16(POLLIN), deadline)
                let n = recv(fd, base.advanced(by: filled), ptr.count - filled, 0)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { throw Failure.transport }
                filled += n
            }
        }
        return result
    }

    private func wait(_ events: Int16, _ until: ContinuousClock.Instant) throws {
        var p = pollfd(fd: fd, events: events, revents: 0)
        while true {
            let remaining = ContinuousClock.now.duration(to: until)
            guard remaining > .zero else { throw Failure.timeout }
            let parts = remaining.components
            let ms = parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000
            let result = poll(&p, 1, Int32(clamping: ms + 1))
            if result < 0 && errno == EINTR { continue }
            guard result > 0 else { throw result == 0 ? Failure.timeout : Failure.transport }
            guard p.revents & events != 0 else { throw Failure.transport }
            return
        }
    }
}
