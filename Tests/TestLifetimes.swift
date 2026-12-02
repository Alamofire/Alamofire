//
//  TestLifetimes.swift
//
//  Copyright (c) 2026 Alamofire Software Foundation (http://alamofire.org/)
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in
//  all copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
//  THE SOFTWARE.
//

import Foundation
import Testing

/// Objects kept alive by `stored(_:)`.
final class TestLifetimeStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var objects: [AnyObject] = []

    func store(_ object: AnyObject) {
        lock.lock()
        defer { lock.unlock() }

        objects.append(object)
    }
}

@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
extension TestLifetimeStorage {
    /// The storage for the running test.
    @TaskLocal static var current: TestLifetimeStorage?
}

/// Limits how many tests run at once to the `ALAMOFIRE_TEST_CONCURRENCY` environment variable, when it's set.
///
/// Swift Testing starts every test at once. That's fine on a fast Mac, but on a small CI machine running a simulator,
/// hundreds of simultaneous requests starve the test process until timers and requests time out. Swift Testing's own
/// limit, `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH`, isn't available before Xcode 26.6. Set the variable for
/// `xcodebuild` as `TEST_RUNNER_ALAMOFIRE_TEST_CONCURRENCY`.
final class TestConcurrencyLimit: @unchecked Sendable {
    static let shared: TestConcurrencyLimit? = ProcessInfo.processInfo.environment["ALAMOFIRE_TEST_CONCURRENCY"]
        .flatMap(Int.init)
        .flatMap { $0 > 0 ? TestConcurrencyLimit(limit: $0) : nil }

    private let lock = NSLock()
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        available = limit
    }

    @available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
    func acquire() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if available > 0 {
                available -= 1
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }

    func release() {
        lock.lock()
        guard !waiters.isEmpty else {
            available += 1
            lock.unlock()
            return
        }

        let next = waiters.removeFirst()
        lock.unlock()
        next.resume()
    }
}

@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
extension TestConcurrencyLimit {
    /// Whether the running test already holds a place, so a nested scope doesn't wait for a second one.
    @TaskLocal static var isHeld = false
}

/// Gives each test its own `TestLifetimeStorage`, released when the test ends, and applies `TestConcurrencyLimit`.
@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
struct StoresInstancesTrait: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }

    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        // Scope to each test case so every run gets its own storage.
        testCase == nil ? nil : self
    }

    func provideScope(for test: Test,
                      testCase: Test.Case?,
                      performing function: @Sendable () async throws -> Void) async throws {
        guard let limit = TestConcurrencyLimit.shared, !TestConcurrencyLimit.isHeld else {
            try await withTimeLimit(for: test, onExpiration: {}) { try await withStorage(performing: function) }
            return
        }

        await limit.acquire()
        var isReleased = false
        defer { if !isReleased { limit.release() } }

        try await TestConcurrencyLimit.$isHeld.withValue(true) {
            // A test that ignores cancellation would otherwise keep its place until it finishes on its own.
            try await withTimeLimit(for: test, onExpiration: { limit.release(); isReleased = true }) {
                try await withStorage(performing: function)
            }
        }
    }

    /// Runs `function` under the test's `TestTimeLimit`, recording an issue and calling `onExpiration` if it expires.
    /// Nested scopes, like a test calling `provideScope` itself, run under the outer test's limit.
    private func withTimeLimit(for test: Test,
                               onExpiration: () -> Void,
                               performing function: @Sendable () async throws -> Void) async throws {
        guard !TestTimeLimit.isRunning else {
            try await function()
            return
        }

        let seconds = test.traits.compactMap { $0 as? TestTimeLimit }.last?.seconds ?? TestTimeLimit.defaultSeconds
        var didExpire = false
        do {
            try await withDeadline(in: seconds, onExpiration: {
                didExpire = true
                Issue.record("\(test.name) didn't finish within \(Int(seconds)) seconds, so it was cancelled.",
                             sourceLocation: test.sourceLocation)
                onExpiration()
            }) {
                try await TestTimeLimit.$isRunning.withValue(true) { try await function() }
            }
        } catch is CancellationError where didExpire {
            // Already reported as expired.
        }
    }

    private func withStorage(performing function: @Sendable () async throws -> Void) async throws {
        // A closure, rather than passing `function` directly, selects the non-deprecated
        // `nonisolated(nonsending)` overload of `withValue` on Swift 6.4 and later.
        try await TestLifetimeStorage.$current.withValue(TestLifetimeStorage()) {
            try await function()
        }
    }
}

/// How long each test may run, once it has a place in `TestConcurrencyLimit`, before `StoresInstancesTrait` records an
/// issue and cancels it. Without a limit, a test stalled on a wait that never times out, like Alamofire's async API,
/// hangs the whole run until the CI job times out. Override the limit with `.timeLimit(seconds:)` on a test or suite.
struct TestTimeLimit: TestTrait, SuiteTrait {
    static let defaultSeconds: TimeInterval = 30

    let seconds: TimeInterval

    var isRecursive: Bool { true }
}

@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
extension TestTimeLimit {
    /// Whether the running test is already under its time limit.
    @TaskLocal static var isRunning = false
}

extension Trait where Self == TestTimeLimit {
    /// Lets each test run for up to `seconds`, rather than `TestTimeLimit.defaultSeconds`.
    static func timeLimit(seconds: TimeInterval) -> Self { Self(seconds: seconds) }
}

/// A back-deployable equivalent of SE-0526's `withDeadline(in:)`, built the way its discussion recommended for older
/// runtimes: a task group racing `operation` against a sleep, each in a child task, where the first to finish cancels
/// the other.
///
/// If the deadline passes first, this calls `onExpiration`, cancels `operation`, and then waits for it, returning or
/// throwing whatever `operation` does in response to cancellation, just like `withDeadline`. Cancelling the calling task
/// cancels `operation` too, without calling `onExpiration`.
@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
func withDeadline<Return: Sendable>(in seconds: TimeInterval,
                                    onExpiration: () -> Void = {},
                                    operation: @Sendable () async throws -> Return) async throws -> Return {
    try await withoutActuallyEscaping(operation) { operation in
        let result = await withTaskGroup(of: DeadlineRace<Return>.self) { group in
            group.addTask {
                do {
                    return try await .finished(.success(operation()))
                } catch {
                    return .finished(.failure(error))
                }
            }
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    return .expired
                } catch {
                    return .cancelled
                }
            }

            switch await group.next() {
            case let .finished(result):
                group.cancelAll()
                return result
            case .expired:
                group.cancelAll()
                onExpiration()
            case .cancelled:
                // The calling task was cancelled, which cancels `operation` too.
                break
            case nil:
                fatalError("withDeadline's task group finished without a result.")
            }

            guard case let .finished(result) = await group.next() else {
                fatalError("withDeadline's operation finished without a result.")
            }

            return result
        }

        return try result.get()
    }
}

private enum DeadlineRace<Return: Sendable>: Sendable {
    case finished(Result<Return, any Error>)
    case expired
    case cancelled
}

@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
extension Trait where Self == StoresInstancesTrait {
    /// Keeps objects passed to `stored(_:)` alive until the end of each test.
    static var storesInstances: Self { Self() }
}

/// Keeps `object` alive until the end of the current test. Requires the `.storesInstances` trait on the test or its suite.
@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
@discardableResult
func stored<T: AnyObject>(_ object: T,
                          fileID: String = #fileID,
                          filePath: String = #filePath,
                          line: Int = #line,
                          column: Int = #column) -> T {
    if let storage = TestLifetimeStorage.current {
        storage.store(object)
    } else {
        Issue.record("stored(_:) needs the .storesInstances trait on the test or its suite.",
                     sourceLocation: SourceLocation(fileID: fileID, filePath: filePath, line: line, column: column))
    }

    return object
}

// MARK: - Tests

private final class LifetimeProbe {}

private final class WeakProbe: @unchecked Sendable {
    weak var probe: LifetimeProbe?
}

@Suite(.storesInstances)
struct TestLifetimesTests {
    @available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
    @Test
    func storedObjectOutlivesItsLastUse() async {
        weak var weakProbe: LifetimeProbe?
        do {
            weakProbe = stored(LifetimeProbe())
        }
        await Task.yield()

        #expect(weakProbe != nil)
    }

    @available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
    @Test
    func storedObjectIsReleasedWhenItsTestEnds() async throws {
        // Given
        let test = try #require(Test.current)
        let weakProbe = WeakProbe()

        // When: run a nested scope the way Swift Testing runs a test.
        try await StoresInstancesTrait().provideScope(for: test, testCase: Test.Case.current) {
            weakProbe.probe = stored(LifetimeProbe())
            await Task.yield()
            #expect(weakProbe.probe != nil)
        }

        // Then
        #expect(weakProbe.probe == nil)
    }
}

@Suite
struct DeadlineTests {
    @available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
    @Test
    func operationFinishingBeforeDeadlineReturnsItsValue() async throws {
        var didExpire = false
        let value = try await withDeadline(in: 60, onExpiration: { didExpire = true }) { 42 }

        #expect(value == 42)
        #expect(!didExpire)
    }

    @available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
    @Test
    func operationErrorBeforeDeadlineIsThrown() async {
        struct LocalError: Error {}

        await #expect(throws: LocalError.self) {
            try await withDeadline(in: 60) { throw LocalError() }
        }
    }

    @available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
    @Test
    func expiredDeadlineCancelsOperationAndReturnsItsResponse() async throws {
        var didExpire = false
        let wasCancelled = try await withDeadline(in: 0.1, onExpiration: { didExpire = true }) {
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            return Task.isCancelled
        }

        #expect(didExpire)
        #expect(wasCancelled)
    }

    @available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
    @Test
    func cancellingCallerCancelsOperationWithoutExpiring() async throws {
        let task = Task {
            var didExpire = false
            let wasCancelled = try await withDeadline(in: 60, onExpiration: { didExpire = true }) {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                return Task.isCancelled
            }
            return (wasCancelled, didExpire)
        }
        task.cancel()
        let (wasCancelled, didExpire) = try await task.value

        #expect(wasCancelled)
        #expect(!didExpire)
    }
}
