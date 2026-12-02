//
//  DispatchQueue+AlamofireTests.swift
//
//  Copyright (c) 2025 Alamofire Software Foundation (http://alamofire.org/)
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

import Dispatch

extension DispatchQueue {
    func pendingWork() async {
        await withCheckedContinuation { continuation in
            self.async(flags: .barrier) {
                continuation.resume()
            }
        }
    }
}

/// Runs `DispatchQueue.concurrentPerform` on a global queue and waits for it to finish. Calling `concurrentPerform`
/// directly from a test would block one of Swift concurrency's few threads, which every test shares, until it finishes.
@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
func concurrentlyPerform(iterations: Int, execute work: @escaping @Sendable (Int) -> Void) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        DispatchQueue.global().async {
            DispatchQueue.concurrentPerform(iterations: iterations, execute: work)
            continuation.resume()
        }
    }
}

/// Runs `assertions` on `queue` and waits for them.
///
/// Running synchronously keeps the assertions in the calling test's task, so any issues they record belong to that test.
func assert(on queue: DispatchQueue, assertions: () -> Void) {
    queue.sync(execute: assertions)
}
