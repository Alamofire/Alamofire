//
//  Protected.swift
//
//  Copyright (c) 2014-2020 Alamofire Software Foundation (http://alamofire.org/)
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
#if canImport(Darwin)
import os
#else
import Synchronization
#endif

/// A thread-safe wrapper around a value, with the same `sending`-based safety as `Mutex`: values move into and out of
/// the lock in disconnected regions, so non-`Sendable` state can't escape it.
final class Protected<Value>: Sendable {
    #if canImport(Darwin)
    // `Mutex` requires iOS 18, and `OSAllocatedUnfairLock` can't vend its state as `sending`, so the value is stored
    // beside the lock, as `Mutex` stores its own.
    private let lock = OSAllocatedUnfairLock()
    private nonisolated(unsafe) var value: Value
    #else
    private let mutex: Mutex<Value>
    #endif

    init(_ value: consuming sending Value) {
        #if canImport(Darwin)
        self.value = value
        #else
        mutex = Mutex(value)
        #endif
    }

    /// Synchronously read the contained value while holding the lock.
    ///
    /// - Parameter body: The closure to execute.
    ///
    /// - Returns:        The return value of the closure passed.
    func read<Result: ~Copyable, E: Error>(_ body: (inout sending Value) throws(E) -> sending Result) throws(E) -> sending Result {
        try withLock(body)
    }

    /// Synchronously modify the contained value while holding the lock.
    ///
    /// - Parameter body: The closure to execute.
    ///
    /// - Returns:        The return value of the closure passed.
    @discardableResult
    func write<Result: ~Copyable, E: Error>(_ body: (inout sending Value) throws(E) -> sending Result) throws(E) -> sending Result {
        try withLock(body)
    }

    private func withLock<Result: ~Copyable, E: Error>(_ body: (inout sending Value) throws(E) -> sending Result) throws(E) -> sending Result {
        #if canImport(Darwin)
        lock.lock()
        defer { lock.unlock() }

        return try body(&value)
        #else
        return try mutex.withLock(body)
        #endif
    }
}

extension Protected where Value: Sendable {
    /// Synchronously replace the contained value.
    ///
    /// - Parameter newValue: The new `Value`.
    func write(_ newValue: Value) {
        write { $0 = newValue }
    }
}

extension Protected {
    /// Synchronously read a `Sendable` property of the contained value.
    ///
    /// - Parameter keyPath: The `KeyPath` of the property to read.
    ///
    /// - Returns:           The value of the property.
    func read<Property: Sendable>(_ keyPath: any KeyPath<Value, Property> & Sendable) -> Property {
        read { $0[keyPath: keyPath] }
    }
}

extension Protected where Value == Request.MutableState {
    /// Attempts to transition to the passed `State`.
    ///
    /// - Parameter state: The `State` to attempt transition to.
    ///
    /// - Returns:         Whether the transition occurred.
    func attemptToTransitionTo(_ state: Request.State) -> Bool {
        write { mutableState in
            guard mutableState.state.canTransitionTo(state) else { return false }

            mutableState.state = state

            return true
        }
    }

    /// Perform a closure while locked with the provided `Request.State`.
    ///
    /// - Parameter perform: The closure to perform while locked.
    func withState(perform: (Request.State) -> Void) {
        read { perform($0.state) }
    }
}
