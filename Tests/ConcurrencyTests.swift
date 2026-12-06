//
//  ConcurrencyTests.swift
//
//  Copyright (c) 2021 Alamofire Software Foundation (http://alamofire.org/)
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

#if canImport(_Concurrency)

import Alamofire
import Foundation
import Testing

/// Expects `data` to hold exactly `count` copies of one decodable JSON payload, as Firewalk's `/payloads` endpoint sends.
///
/// URLSession can deliver several payloads in one callback when a test run is under load, so checking the combined data
/// is reliable where counting callbacks isn't.
private func expectRepeatedPayloads(in data: Data,
                                    count: Int,
                                    fileID: String = #file,
                                    filePath: String = #filePath,
                                    line: Int = #line,
                                    column: Int = #column) {
    let sourceLocation = SourceLocation(fileID: fileID, filePath: filePath, line: line, column: column)
    let payload = data.prefix(data.count / count)
    #expect((try? JSONDecoder().decode(TestResponse.self, from: payload)) != nil,
            "payload should decode as TestResponse",
            sourceLocation: sourceLocation)
    #expect(data == Data(repeatElement(payload, count: count).joined()),
            "data should be \(count) copies of one payload",
            sourceLocation: sourceLocation)
}

@Suite(.storesInstances)
struct DataRequestConcurrencyTests {
    @Test
    func dataTaskSerializesResponseUsingSerializer() async {
        // Given
        let session = stored(Session.independent())

        // When, Then
        await #expect(throws: Never.self) {
            try await session.request(.get)
                .serializingResponse(using: .data)
                .value
        }
    }

    @Test
    func dataTaskCanBeCancelledConcurrently() async {
        // Tests fix for https://github.com/Alamofire/Alamofire/issues/3978
        // Given
        let session = stored(Session.independent())

        // When: a single request has multiple DataTasks attached.
        for _ in 0..<100 {
            let request = session.request(.get)
            let first = Task {
                await request
                    .serializingDecodable(TestResponse.self)
                    .response
            }
            let second = Task {
                await request
                    .serializingDecodable(TestResponse.self)
                    .response
            }

            async let firstResponse = first.value
            async let secondResponse = second.value
            // When: both tasks are cancelled concurrently.
            async let firstCancel: Void = Task { @Sendable in first.cancel() }.value
            async let secondCancel: Void = Task { @Sendable in second.cancel() }.value

            // Then: all awaits parts should complete without continuation misuse.
            _ = await (firstResponse, secondResponse, firstCancel, secondCancel)
        }
    }

    @Test
    func status500ResponseCanBeRetried() async {
        // Given
        let session = stored(Session.independent())

        // When, Then
        await #expect(throws: Never.self) {
            try await session.request(.endpoints(.status(500), .method(.get)), interceptor: .retryPolicy)
                .serializingResponse(using: .data)
                .value
        }
    }

    @Test
    func dataTaskSerializesDecodable() async {
        // Given
        let session = stored(Session.independent())

        // When, Then
        await #expect(throws: Never.self) {
            try await session.request(.get).serializingDecodable(TestResponse.self).value
        }
    }

    @Test
    func dataTaskSerializesString() async {
        // Given
        let session = stored(Session.independent())

        // When, Then
        await #expect(throws: Never.self) {
            try await session.request(.get).serializingString().value
        }
    }

    @Test
    func dataTaskSerializesData() async {
        // Given
        let session = stored(Session.independent())

        // When, Then
        await #expect(throws: Never.self) {
            try await session.request(.get).serializingData().value
        }
    }

    @Test
    func dataTaskProducesResult() async {
        // Given
        let session = stored(Session.independent())

        // When
        let result = await session.request(.get).serializingDecodable(TestResponse.self).result

        // Then
        #expect(result.success != nil)
    }

    @Test
    func dataTaskProducesValue() async {
        // Given
        let session = stored(Session.independent())

        // When, Then
        await #expect(throws: Never.self) {
            try await session.request(.get).serializingDecodable(TestResponse.self).value
        }
    }

    @Test
    func dataTaskProperlySupportsConcurrentRequests() async {
        // Given
        let session = stored(Session.independent())

        // When
        async let first = session.request(.get).serializingDecodable(TestResponse.self).response
        async let second = session.request(.get).serializingDecodable(TestResponse.self).response
        async let third = session.request(.get).serializingDecodable(TestResponse.self).response

        // Then
        let responses = await [first, second, third]
        #expect(responses.count == 3)
        // #expect treats a key path passed to rethrowing allSatisfy as a throwing call.
        // swiftformat:disable:next preferKeyPath
        #expect(responses.allSatisfy { $0.result.isSuccess })
    }

    @Test
    func dataTaskCancellationCancelsRequest() async {
        // Given
        let session = stored(Session.independent())
        let request = session.request(.get)
        let task = request.serializingDecodable(TestResponse.self)

        // When
        task.cancel()
        let response = await task.response

        // Then
        #expect(response.error?.isExplicitlyCancelledError == true)
        #expect(request.isCancelled, "Underlying DataRequest should be cancelled.")
    }

    @Test
    func dataTaskIsAutomaticallyCancelledInTask() async {
        // Given
        let session = stored(Session.independent())
        let request = session.request(.get)

        // When
        let task = Task {
            await request.serializingDecodable(TestResponse.self).result
        }

        task.cancel()
        let result = await task.value

        // Then
        #expect(result.failure?.isExplicitlyCancelledError == true)
        #expect(task.isCancelled, "Task should be cancelled.")
        #expect(request.isCancelled, "Underlying DataRequest should be cancelled.")
    }

    @Test
    func dataTaskIsNotAutomaticallyCancelledInTaskWhenDisabled() async {
        // Given
        let session = stored(Session.independent())
        let request = session.request(.get)

        // When
        let task = Task {
            await request.serializingDecodable(TestResponse.self, automaticallyCancelling: false).result
        }

        task.cancel()
        let result = await task.value

        // Then
        #expect(task.isCancelled, "Task should be cancelled.")
        #expect(!request.isCancelled, "Underlying DataRequest should not be cancelled.")
        #expect(result.isSuccess, "DataRequest should succeed.")
    }

    @Test
    func dataTaskIsAutomaticallyCancelledInTaskGroup() async {
        // Given
        let session = stored(Session.independent())
        let request = session.request(.get)

        // When
        let task = Task {
            await withTaskGroup(of: Result<TestResponse, AFError>.self) { group -> Result<TestResponse, AFError> in
                group.addTask {
                    await request.serializingDecodable(TestResponse.self).result
                }

                return await group.first(where: { _ in true })!
            }
        }

        task.cancel()
        let result = await task.value

        // Then
        #expect(result.failure?.isExplicitlyCancelledError == true)
        #expect(task.isCancelled, "Task should be cancelled.")
        #expect(request.isCancelled, "Underlying DataRequest should be cancelled.")
    }

    @Test
    func dataTaskIsNotAutomaticallyCancelledInTaskGroupWhenDisabled() async {
        // Given
        let session = stored(Session.independent())
        let request = session.request(.get)

        // When
        let task = Task {
            await withTaskGroup(of: Result<TestResponse, AFError>.self) { group -> Result<TestResponse, AFError> in
                group.addTask {
                    await request.serializingDecodable(TestResponse.self, automaticallyCancelling: false).result
                }

                return await group.first(where: { _ in true })!
            }
        }

        task.cancel()
        let result = await task.value

        // Then
        #expect(task.isCancelled, "Task should be cancelled.")
        #expect(!request.isCancelled, "Underlying DataRequest should not be cancelled.")
        #expect(result.isSuccess, "DataRequest should succeed.")
    }
}

@Suite(.storesInstances)
struct DownloadConcurrencyTests {
    @Test
    func downloadTaskSerializesResponseFromSerializer() async {
        // Given
        let session = stored(Session.independent())

        // When, Then
        await #expect(throws: Never.self) {
            try await session.download(.get)
                .serializingDownload(using: .data)
                .value
        }
    }

    @Test
    func downloadTaskSerializesDecodable() async {
        // Given
        let session = stored(Session.independent())

        // When, Then
        await #expect(throws: Never.self) {
            try await session.download(.get).serializingDecodable(TestResponse.self).value
        }
    }

    @Test
    func downloadTaskSerializesString() async {
        // Given
        let session = stored(Session.independent())

        // When, Then
        await #expect(throws: Never.self) {
            try await session.download(.get).serializingString().value
        }
    }

    @Test
    func downloadTaskSerializesData() async {
        // Given
        let session = stored(Session.independent())

        // When, Then
        await #expect(throws: Never.self) {
            try await session.download(.get).serializingData().value
        }
    }

    @Test
    func downloadTaskSerializesURL() async {
        // Given
        let session = stored(Session.independent())

        // When, Then
        await #expect(throws: Never.self) {
            try await session.download(.get).serializingDownloadedFileURL().value
        }
    }

    @Test
    func downloadTaskProducesResult() async {
        // Given
        let session = stored(Session.independent())

        // When
        let result = await session.download(.get).serializingDecodable(TestResponse.self).result

        // Then
        #expect(result.success != nil)
    }

    @Test
    func downloadTaskProducesValue() async {
        // Given
        let session = stored(Session.independent())

        // When, Then
        await #expect(throws: Never.self) {
            try await session.download(.get).serializingDecodable(TestResponse.self).value
        }
    }

    @Test
    func downloadTaskProperlySupportsConcurrentRequests() async {
        // Given
        let session = stored(Session.independent())

        // When
        async let first = session.download(.get).serializingDecodable(TestResponse.self).response
        async let second = session.download(.get).serializingDecodable(TestResponse.self).response
        async let third = session.download(.get).serializingDecodable(TestResponse.self).response

        // Then
        let responses = await [first, second, third]
        #expect(responses.count == 3)
        // #expect treats a key path passed to rethrowing allSatisfy as a throwing call.
        // swiftformat:disable:next preferKeyPath
        #expect(responses.allSatisfy { $0.result.isSuccess })
    }

    @Test
    func downloadTaskCancelsRequest() async {
        // Given
        let session = stored(Session.independent())
        let request = session.download(.get)
        let task = request.serializingDecodable(TestResponse.self)

        // When
        task.cancel()
        let response = await task.response

        // Then
        #expect(response.error?.isExplicitlyCancelledError == true)
    }

    @Test
    func downloadTaskIsAutomaticallyCancelledInTask() async {
        // Given
        let session = stored(Session.independent())
        let request = session.download(.get)

        // When
        let task = Task {
            await request.serializingDecodable(TestResponse.self).result
        }

        task.cancel()
        let result = await task.value

        // Then
        #expect(result.failure?.isExplicitlyCancelledError == true)
        #expect(task.isCancelled, "Task should be cancelled.")
        #expect(request.isCancelled, "Underlying DownloadRequest should be cancelled.")
    }

    @Test
    func downloadTaskIsNotAutomaticallyCancelledInTaskWhenDisabled() async {
        // Given
        let session = stored(Session.independent())
        let request = session.download(.get)

        // When
        let task = Task {
            await request.serializingDecodable(TestResponse.self, automaticallyCancelling: false).result
        }

        task.cancel()
        let result = await task.value

        // Then
        #expect(task.isCancelled, "Task should be cancelled.")
        #expect(!request.isCancelled, "Underlying DownloadRequest should not be cancelled.")
        #expect(result.isSuccess, "DownloadRequest should succeed.")
    }

    @Test
    func downloadTaskIsAutomaticallyCancelledInTaskGroup() async {
        // Given
        let session = stored(Session.independent())
        let request = session.download(.get)

        // When
        let task = Task {
            await withTaskGroup(of: Result<TestResponse, AFError>.self) { group -> Result<TestResponse, AFError> in
                group.addTask {
                    await request.serializingDecodable(TestResponse.self).result
                }

                return await group.first(where: { _ in true })!
            }
        }

        task.cancel()
        let result = await task.value

        // Then
        #expect(result.failure?.isExplicitlyCancelledError == true)
        #expect(task.isCancelled, "Task should be cancelled.")
        #expect(request.isCancelled, "Underlying DownloadRequest should be cancelled.")
    }

    @Test
    func downloadTaskIsNotAutomaticallyCancelledInTaskGroupWhenDisabled() async {
        // Given
        let session = stored(Session.independent())
        let request = session.download(.get)

        // When
        let task = Task {
            await withTaskGroup(of: Result<TestResponse, AFError>.self) { group -> Result<TestResponse, AFError> in
                group.addTask {
                    await request.serializingDecodable(TestResponse.self, automaticallyCancelling: false).result
                }

                return await group.first(where: { _ in true })!
            }
        }

        task.cancel()
        let result = await task.value

        // Then
        #expect(task.isCancelled, "Task should be cancelled.")
        #expect(!request.isCancelled, "Underlying DownloadRequest should not be cancelled.")
        #expect(result.isSuccess, "DownloadRequest should succeed.")
    }
}

@Suite(.storesInstances)
struct DataStreamConcurrencyTests {
    @Test
    func dataStreamTaskCanStreamData() async {
        // Given
        let session = stored(Session.independent())

        // When
        let task = session.streamRequest(.payloads(2)).streamTask()
        var datas: [Data] = []

        for await data in task.streamingData().compactMap(\.value) {
            datas.append(data)
        }

        // Then
        #expect((1...2).contains(datas.count))
        expectRepeatedPayloads(in: datas.reduce(Data(), +), count: 2)
    }

    #if canImport(Darwin)
    @Test
    func dataStreamHasAsyncOnHTTPResponse() async {
        // Given
        let session = stored(Session.independent())
        let functionCalled = Completion("doNothing called")
        @Sendable @MainActor func fulfill() async {
            functionCalled.complete()
        }

        // When
        let task = session.streamRequest(.payloads(2))
            .onHTTPResponse { _ in
                await fulfill()
            }
            .streamTask()
        var datas: [Data] = []

        for await data in task.streamingData().compactMap(\.value) {
            datas.append(data)
        }

        await functionCalled.wait()

        // Then
        #expect((1...2).contains(datas.count))
        expectRepeatedPayloads(in: datas.reduce(Data(), +), count: 2)
    }

    @Test
    func dataOnHTTPResponseCanAllow() async {
        // Given
        let session = stored(Session.independent())
        let functionCalled = Completion("doNothing called")
        @Sendable @MainActor func fulfill() async {
            functionCalled.complete()
        }

        // When
        let task = session.streamRequest(.payloads(2))
            .onHTTPResponse { _ in
                await fulfill()
                return .allow
            }
            .streamTask()
        var datas: [Data] = []

        for await data in task.streamingData().compactMap(\.value) {
            datas.append(data)
        }

        await functionCalled.wait()

        // Then
        #expect((1...2).contains(datas.count))
        expectRepeatedPayloads(in: datas.reduce(Data(), +), count: 2)
    }

    @Test
    func dataOnHTTPResponseCanCancel() async {
        // Given
        let session = stored(Session.independent())
        var receivedCompletion: DataStreamRequest.Completion?
        let functionCalled = Completion("doNothing called")
        @Sendable @MainActor func fulfill() async {
            functionCalled.complete()
        }

        // When
        let request = session.streamRequest(.payloads(2))
            .onHTTPResponse { _ in
                await fulfill()
                return .cancel
            }
        let task = request.streamTask()

        for await stream in task.streamingResponses(serializedUsing: .passthrough) {
            switch stream.event {
            case .stream:
                Issue.record("cancelled stream should receive no data")
            case let .complete(completion):
                receivedCompletion = completion
            }
        }

        await functionCalled.wait()

        // Then
        #expect(receivedCompletion?.response?.statusCode == 200)
        #expect(request.isCancelled, "onHTTPResponse cancelled request isCancelled should be true")
        #expect(request.error?.isExplicitlyCancelledError == true, "onHTTPResponse cancelled request error should be explicitly cancelled")
    }
    #endif

    @Test
    func dataStreamTaskCanStreamStrings() async {
        // Given
        let session = stored(Session.independent())

        // When
        let task = session.streamRequest(.payloads(2)).streamTask()
        var strings: [String] = []

        for await string in task.streamingStrings().compactMap(\.value) {
            strings.append(string)
        }

        // Then
        #expect((1...2).contains(strings.count))
        expectRepeatedPayloads(in: Data(strings.joined().utf8), count: 2)
    }

    @Test
    func dataStreamTaskCanStreamDecodable() async {
        // Given
        let session = stored(Session.independent())

        // When
        // A single payload, since DecodableStreamSerializer decodes each callback's data, and Firewalk's payloads have no
        // delimiters to separate several that arrive together.
        let task = session.streamRequest(.payloads(1)).streamTask()
        let stream = task.streamingResponses(serializedUsing: DecodableStreamSerializer<TestResponse>())
        var responses: [TestResponse] = []

        for await response in stream.compactMap(\.value) {
            responses.append(response)
        }

        // Then
        #expect(responses.count == 1)
    }

    @Test
    func dataStreamTaskCanBeDirectlyCancelled() async {
        // Given
        let session = stored(Session.independent())

        // When
        // A long stream, so it's still running when the test cancels it. A loaded test run can receive several
        // payloads in one callback, which can finish a short stream before it can be cancelled.
        let expectedPayloads = 100
        let request = session.streamRequest(.payloads(expectedPayloads))
        let task = request.streamTask()
        var datas: [Data] = []

        for await data in task.streamingData().compactMap(\.value) {
            datas.append(data)
            if datas.count == 1 {
                task.cancel()
            }
        }

        // Then
        #expect(request.isCancelled)
        // Payloads that arrived before cancellation are still delivered from the stream's buffer, so more than one is
        // possible when the test is slow to run, but cancellation must end the stream before all of them arrive.
        #expect(datas.count < expectedPayloads)
    }

    @Test
    func dataStreamTaskIsCancelledByCancellingIteration() async {
        // Given
        let session = stored(Session.independent())

        // When
        // A long stream, so it's still running when the test cancels it. A loaded test run can receive several
        // payloads in one callback, which can finish a short stream before it can be cancelled.
        let expectedPayloads = 100
        let request = session.streamRequest(.payloads(expectedPayloads))
        let task = request.streamTask()
        var datas: [Data] = []

        for await data in task.streamingData().compactMap(\.value) {
            datas.append(data)
            if datas.count == 1 {
                break
            }
        }

        // Then
        #expect(request.isCancelled)
        #expect(datas.count == 1)
    }

    @Test
    func dataStreamTaskCanBeImplicitlyCancelled() async {
        // Given
        let session = stored(Session.independent())

        // When
        // A long stream, so it's still running when the test cancels it.
        let expectedPayloads = 100
        let request = session.streamRequest(.payloads(expectedPayloads))
        let task = Task<[Data], Never> {
            var datas: [Data] = []

            for await data in request.streamTask().streamingData().compactMap(\.value) {
                datas.append(data)
            }

            return datas
        }
        task.cancel()
        let datas: [Data] = await task.value

        // Then
        #expect(request.isCancelled)
        // The request starts before the task iterating it runs, so a payload can arrive and be delivered from the
        // stream's buffer before the cancellation lands, but cancellation must end the stream before all of them arrive.
        #expect(datas.count < expectedPayloads)
    }

    @Test
    func dataStreamTaskCanBeCancelledAfterStreamTurnsOffAutomaticCancellation() async {
        // Given
        let session = stored(Session.independent())

        // When
        // A long stream, so it's still running when the test cancels it. A loaded test run can receive several
        // payloads in one callback, which can finish a short stream before it can be cancelled.
        let expectedPayloads = 100
        let request = session.streamRequest(.payloads(expectedPayloads))
        let task = Task<[Data], Never> {
            var datas: [Data] = []
            let streamTask = request.streamTask()

            for await data in streamTask.streamingData(automaticallyCancelling: false).compactMap(\.value) {
                datas.append(data)
                break
            }

            for await data in streamTask.streamingData().compactMap(\.value) {
                datas.append(data)
                break
            }

            return datas
        }
        let datas: [Data] = await task.value

        // Then
        #expect(request.isCancelled)
        #expect(datas.count == 2)
    }
}

#if canImport(Darwin) && !canImport(FoundationNetworking)
@_spi(WebSocket) import Alamofire

@Suite(.storesInstances)
struct WebSocketConcurrencyTests {
    @Test
    func messageEventsCanBeStreamed() async {
        // Given
        let session = stored(Session.independent())
        let receivedEvent = Completion("receivedEvent", expectedCount: 4)

        // When
        for await _ in session.webSocketRequest(.websocket()).webSocketTask().streamingMessageEvents() {
            receivedEvent.complete()
        }

        await receivedEvent.wait()

        // Then
    }

    @Test
    func messagesCanBeStreamed() async {
        // Given
        let session = stored(Session.independent())

        // When
        let messages = await session.webSocketRequest(.websocket()).webSocketTask().streamingMessages().collect()

        // Then
        #expect(messages.count == 1)
    }
}
#endif

@Suite(.storesInstances)
struct ClosureAPIConcurrencyTests {
    @Test
    func downloadProgressStreamReturnsProgress() async {
        // Given
        let session = stored(Session.independent())

        // When
        let request = session.request(.get)
        // Start streams outside async let so the asynchrony starts later.
        let _httpResponses = request.httpResponses()
        let _uploadProgress = request.uploadProgress()
        let _downloadProgress = request.downloadProgress()
        let _requests = request.urlRequests()
        let _tasks = request.urlSessionTasks()
        let _descriptions = request.cURLDescriptions()
        // Start collecting in parallel.
        async let httpResponses = _httpResponses.collect()
        async let uploadProgress = _uploadProgress.collect()
        async let downloadProgress = _downloadProgress.collect()
        async let requests = _requests.collect()
        async let tasks = _tasks.collect()
        async let descriptions = _descriptions.collect()
        // Start request in parallel as well.
        async let response = request.serializingDecodable(TestResponse.self).response

        let values: (httpResponses: [HTTPURLResponse],
                     uploadProgresses: [Request.Progress],
                     downloadProgresses: [Request.Progress],
                     requests: [URLRequest],
                     tasks: [URLSessionTask],
                     descriptions: [String],
                     response: AFDataResponse<TestResponse>)
        values = await (httpResponses, uploadProgress, downloadProgress, requests, tasks, descriptions, response)

        // Then
        #expect(values.httpResponses.count == 1, "httpResponses should have one response")
        #expect(values.uploadProgresses.isEmpty, "uploadProgresses should be empty")
        #expect(values.downloadProgresses.last != nil, "downloadProgresses should not be empty")
        #expect(values.downloadProgresses.last?.isFinished == true, "last download progression should be finished")
        #expect(values.requests.last != nil, "requests should not be empty")
        #expect(values.tasks.last != nil, "tasks should not be empty")
        #expect(values.descriptions.last != nil, "descriptions should not be empty")
        #expect(values.response.result.isSuccess, "request should succeed")
    }
}

extension AsyncSequence {
    func collect() async rethrows -> [Element] {
        var elements: [Element] = []
        for try await element in self {
            elements.append(element)
        }

        return elements
    }
}

#endif
