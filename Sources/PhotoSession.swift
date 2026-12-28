import Foundation
import Photos

private struct PhotoSleep: Error {}

// One gate per PhotoKit operation. Consume the continuation once, independently
// of whether PhotoKit delivers a completion after cancelDataRequest.
final class PhotoRequest<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Value,Error>?
    private var waiter: CheckedContinuation<Value,Error>?
    private var cancelSource: (@Sendable () -> Void)?
    private var abortSource = false
    private var timer: DispatchSourceTimer?
    private let timeout: TimeInterval
    private var lastProgress = 0.0
    private var deadline = DispatchTime.now()
    init(timeout: TimeInterval = 180) { self.timeout = timeout }

    func wait(_ start: @escaping @Sendable () -> Void) async throws -> Value {
        try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if let result {
                    lock.unlock()
                    continuation.resume(with: result)
                    return
                }
                waiter = continuation
                let watchdog = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                watchdog.setEventHandler { [weak self] in self?.expire() }
                timer = watchdog
                resetTimeout()
                watchdog.activate()
                lock.unlock()
                // Even request creation can block while Photos reconnects.
                DispatchQueue.global(qos: .utility).async { [self] in
                    if lock.withLock({ result == nil }) { start() }
                }
            }
        }, onCancel: { self.interrupt(CancellationError()) })
    }

    private func resetTimeout() {
        deadline = .now() + timeout
        timer?.schedule(deadline: deadline)
    }
    private func expire() {
        lock.lock()
        guard result == nil, DispatchTime.now() >= deadline else { lock.unlock(); return }
        resolveLocked(.failure(Failure("Photos ne répond plus depuis trois minutes. Vérifiez la connexion puis relancez la copie. Les fichiers terminés sont conservés.")), abort: true)
    }
    func progress(_ fraction: Double) {
        lock.withLock {
            if result == nil && fraction > lastProgress {
                lastProgress = fraction
                resetTimeout()
            }
        }
    }
    func registerCancel(_ action: @escaping @Sendable () -> Void) {
        let abort = lock.withLock {
            if result == nil { cancelSource = action }
            return abortSource
        }
        if abort { DispatchQueue.global(qos: .utility).async(execute: action) }
    }
    // Serialize writes with resolution so no callback can touch a closed file.
    func receive(_ write: () throws -> Void) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        do {
            try write()
            resetTimeout()
            lock.unlock()
        } catch { resolveLocked(.failure(error), abort: true) }
    }
    func complete(_ outcome: Result<Value,Error>) {
        lock.lock()
        resolveLocked(outcome, abort: false)
    }
    func interrupt(_ error: Error) {
        // Never block the UI on disk I/O, or call PhotoKit from its own callback.
        if lock.try() {
            resolveLocked(.failure(error), abort: true)
        } else {
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                lock.lock()
                resolveLocked(.failure(error), abort: true)
            }
        }
    }
    private func resolveLocked(_ outcome: Result<Value,Error>, abort: Bool) {
        guard result == nil else { lock.unlock(); return }
        result = outcome
        abortSource = abort
        timer?.cancel()
        timer = nil
        let cancel = cancelSource, continuation = waiter
        cancelSource = nil
        waiter = nil
        lock.unlock()
        continuation?.resume(with: outcome)
        if abort, let cancel { DispatchQueue.global(qos: .utility).async(execute: cancel) }
    }
}

// Keep the same inventory, counters and filter through sleep. Retry only the
// interrupted operation. A user stop cancels the enclosing task even in pause.
final class PhotoSession: @unchecked Sendable {
    private let lock = NSLock()
    private var paused = false
    private var interrupt: (() -> Void)?

    func pause() {
        lock.withLock {
            paused = true
            interrupt?()
        }
    }
    func resume() { lock.withLock { paused = false } }
    func ready() async throws {
        while lock.withLock({ paused }) { try await Task.sleep(for: .milliseconds(200)) }
        try Task.checkCancellation()
    }
    func perform<T,Output>(_ action: (PhotoRequest<T>) async throws -> Output) async throws -> Output {
        while true {
            try await ready()
            let request = PhotoRequest<T>()
            let registered = lock.withLock {
                if paused { return false }
                interrupt = { request.interrupt(PhotoSleep()) }
                return true
            }
            guard registered else { continue }
            defer { lock.withLock { interrupt = nil } }
            do { return try await action(request) }
            catch is PhotoSleep { continue }
        }
    }
    func read<T>(_ work: @escaping @Sendable () -> T) async throws -> T {
        try await perform { (request:PhotoRequest<T>) in
            try await request.wait { request.complete(.success(work())) }
        }
    }
}
