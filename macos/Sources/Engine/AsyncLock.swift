import Foundation

/// A read/write lock for async code that grants in arrival order, so a
/// waiting writer isn't starved by a stream of readers and a waiting reader
/// isn't overtaken by a later writer. Held across awaits, which NSLock can't be.
final class AsyncRWLock: @unchecked Sendable {
    private enum Waiter {
        case read(CheckedContinuation<Void, Never>)
        case write(CheckedContinuation<Void, Never>)
    }

    private let lock = NSLock()
    private var readers = 0
    private var writing = false
    private var queue: [Waiter] = []

    func withRead<T>(_ body: () async throws -> T) async rethrows -> T {
        await lockRead()
        defer { unlockRead() }
        return try await body()
    }

    func withWrite<T>(_ body: () async throws -> T) async rethrows -> T {
        await lockWrite()
        defer { unlockWrite() }
        return try await body()
    }

    private func lockRead() async {
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            lock.lock()
            if !writing && queue.isEmpty {
                readers += 1
                lock.unlock()
                waiter.resume()
            } else {
                queue.append(.read(waiter))
                lock.unlock()
            }
        }
    }

    private func lockWrite() async {
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            lock.lock()
            if !writing && readers == 0 && queue.isEmpty {
                writing = true
                lock.unlock()
                waiter.resume()
            } else {
                queue.append(.write(waiter))
                lock.unlock()
            }
        }
    }

    private func unlockRead() {
        let wake: [CheckedContinuation<Void, Never>] = lock.withLock {
            readers -= 1
            return grant()
        }
        wake.forEach { $0.resume() }
    }

    private func unlockWrite() {
        let wake: [CheckedContinuation<Void, Never>] = lock.withLock {
            writing = false
            return grant()
        }
        wake.forEach { $0.resume() }
    }

    /// Hands the lock to the waiters at the head of the queue: one writer, or
    /// every reader up to the next writer. Called with `lock` held.
    private func grant() -> [CheckedContinuation<Void, Never>] {
        var wake: [CheckedContinuation<Void, Never>] = []
        while let first = queue.first {
            switch first {
            case .write(let waiter):
                if readers == 0 && !writing {
                    writing = true
                    queue.removeFirst()
                    wake.append(waiter)
                }
                return wake
            case .read(let waiter):
                if writing { return wake }
                readers += 1
                queue.removeFirst()
                wake.append(waiter)
            }
        }
        return wake
    }
}
