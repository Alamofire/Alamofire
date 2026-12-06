//
//  WebSocketTests.swift
//
//  Copyright (c) 2021-2026 Alamofire Software Foundation (http://alamofire.org/)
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

#if canImport(Darwin) && !canImport(FoundationNetworking) // Only Apple platforms support URLSessionWebSocketTask.

@testable import Alamofire
import Foundation
import Testing

@Suite(.storesInstances)
struct WebSocketTests {
    @Test
    func webSocketsCanReceiveMessageEvents() async {
        // Given
        let session = stored(Session.independent())

        // When
        let events = await session.webSocketRequest(.websocket()).streamingMessageEvents().collect()

        // Then
        #expect(events == [.connected(protocol: nil),
                           .receivedMessage,
                           .disconnected(closeCode: .normalClosure, reason: nil),
                           .completed(error: .nil)])
    }

    @Test
    func webSocketsCanBeCreatedWithParameters() async {
        // Given
        let session = stored(Session.independent())

        // When
        let events = await session.webSocketRequest(to: Endpoint(path: .websocket),
                                                    parameters: ["closeCode": URLSessionWebSocketTask.CloseCode.goingAway.rawValue])
            .streamingMessageEvents()
            .collect()

        // Then
        #expect(events == [.connected(protocol: nil),
                           .receivedMessage,
                           .disconnected(closeCode: .goingAway, reason: nil),
                           .completed(error: .nil)])
    }

    @Test
    func webSocketsCanReceiveAMessage() async throws {
        // Given
        let session = stored(Session.independent())

        // When
        let messages = await session.webSocketRequest(.websocket()).streamingMessages().collect()

        // Then
        try #require(messages.count == 1)
        #expect(messages[0].data != nil)
    }

    @Test
    func webSocketsCanReceiveADecodableMessage() async {
        // Given
        let session = stored(Session.independent())

        // When
        let events = await session.webSocketRequest(.websocketCount(1)).streamingDecodableEvents(TestResponse.self).collect()

        // Then
        #expect(events == [.connected(protocol: nil),
                           .receivedMessage,
                           .disconnected(closeCode: .normalClosure, reason: nil),
                           .completed(error: .nil)])
    }

    @Test
    func webSocketsCanReceiveADecodableValue() async {
        // Given
        let session = stored(Session.independent())

        // When
        let values = await session.webSocketRequest(.websocket()).streamingDecodable(TestResponse.self).collect()

        // Then
        #expect(values.count == 1)
    }

    @Test
    func webSocketsCanReceiveADecoderFailure() async {
        // Given
        struct Unmatched: Decodable, Equatable, Sendable, TestKindReceivedValue {
            let doesNotExist: Int
        }

        let session = stored(Session.independent())

        // When
        let events = await session.webSocketRequest(.websocket()).streamingDecodableEvents(Unmatched.self).collect()

        // Then
        #expect(events == [.connected(protocol: nil),
                           .decoderFailed,
                           .disconnected(closeCode: .normalClosure, reason: nil),
                           .completed(error: .nil)])
    }

    @Test
    func valuesAreEncodedOnTheSerializationQueue() async {
        // Given
        struct QueueRecordingEncoder: DataEncoder {
            let queueLabel: Protected<String?>

            func encode<Value: Encodable>(_ value: Value) throws -> Data {
                queueLabel.write { $0 = String(cString: __dispatch_queue_get_label(nil)) }
                return try JSONEncoder().encode(value)
            }
        }

        let serializationQueue = DispatchQueue(label: "org.alamofire.tests.serializationQueue")
        let session = stored(Session.independent(serializationQueue: serializationQueue))
        let queueLabel = Protected<String?>(nil)
        let request = session.webSocketRequest(.websocketEcho)
        request.resume()

        // When
        let result: Result<Void, WebSocketRequest.SendError<WebSocketRequest.EncodingError>> =
            await request.send(1, using: QueueRecordingEncoder(queueLabel: queueLabel))

        // Then
        #expect(result.isSuccess, "Send completed with \(result).")
        #expect(queueLabel.read { $0 } == "org.alamofire.tests.serializationQueue")

        await request.cancelAndWaitForFinish()
    }

    @Test
    func messagesAreDecodedOnTheSerializationQueueForEveryHandler() async {
        // Given
        struct QueueRecordingDecoder: WebSocketMessageDecoder {
            let queueLabels: Protected<[String]>

            func decode(_ message: URLSessionWebSocketTask.Message) -> URLSessionWebSocketTask.Message {
                queueLabels.write { $0.append(String(cString: __dispatch_queue_get_label(nil))) }
                return message
            }
        }

        let monitor = MessageCountingMonitor()
        let serializationQueue = DispatchQueue(label: "org.alamofire.tests.serializationQueue")
        let session = stored(Session.independent(serializationQueue: serializationQueue, eventMonitors: [monitor]))
        let queueLabels = Protected<[String]>([])
        let request = session.webSocketRequest(.websocketCount(3))

        // When
        for _ in 0..<2 {
            request.streamSerializer(QueueRecordingDecoder(queueLabels: queueLabels), on: .global()) { _ in }
        }
        await monitor.waitForFinish()

        // Then
        #expect(queueLabels.read { $0 } == Array(repeating: "org.alamofire.tests.serializationQueue", count: 6))
    }

    @Test(arguments: [false, true])
    func messagesWaitingOnAnEncodingAreSentInOrder(encodingFails: Bool) async {
        // Given
        struct FailingEncoder: DataEncoder {
            struct Failure: Error {}

            func encode<Value: Encodable>(_ value: Value) throws -> Data {
                throw Failure()
            }
        }

        let serializationQueue = DispatchQueue(label: "org.alamofire.tests.serializationQueue")
        let session = stored(Session.independent(serializationQueue: serializationQueue))
        let request = session.webSocketRequest(.websocketEcho)
        var events = request.streamingMessageEvents().makeAsyncIterator()
        await events.waitForConnection()
        let expected: [URLSessionWebSocketTask.Message] = (encodingFails ? [] : [.data(Data("1".utf8))]) + [.string("second")]

        // When
        // Holds the first value's encoding, so the second message waits behind it.
        serializationQueue.suspend()
        if encodingFails {
            request.send(1, using: FailingEncoder(), queue: .global()) { _ in }
        } else {
            request.send(1, queue: .global()) { _ in }
        }
        request.send("second", queue: .global()) { _ in }
        serializationQueue.resume()
        var received: [URLSessionWebSocketTask.Message] = []
        while let message = await events.nextMessage() {
            received.append(message)
            if received.count == expected.count { request.close(sending: .normalClosure) }
        }

        // Then
        #expect(received == expected)
    }

    @Test
    func burstsOfMessagesAreSentInOrder() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketEcho)
        let stream = request.streamingMessages()
        let count = 1000
        let failures = Protected(0)

        // When
        for index in 0..<count {
            if index.isMultiple(of: 2) {
                request.send(index, queue: .global()) { if case .failure = $0 { failures.write { $0 += 1 } } }
            } else {
                request.send("\(index)", queue: .global()) { if case .failure = $0 { failures.write { $0 += 1 } } }
            }
        }
        var received: [URLSessionWebSocketTask.Message] = []
        for await message in stream {
            received.append(message)
            if received.count == count { request.close(sending: .normalClosure) }
        }

        // Then
        let expected: [URLSessionWebSocketTask.Message] = (0..<count).map { index in
            index.isMultiple(of: 2) ? .data(Data("\(index)".utf8)) : .string("\(index)")
        }
        #expect(received == expected)
        #expect(failures.read { $0 } == 0)
    }

    @Test
    func cancellingAQueuedSendDoesNotAffectTheOthers() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketEcho(openDelay: 200))
        let stream = request.streamingMessages()
        request.send("first", queue: .global()) { _ in }
        let secondSend = Task { await request.send("second") as Result<Void, WebSocketRequest.SendError<Never>> }
        try? await Task.sleep(for: .milliseconds(20))
        request.send("third", queue: .global()) { _ in }

        // When
        secondSend.cancel()
        var received: [URLSessionWebSocketTask.Message] = []
        for await message in stream {
            received.append(message)
            if received.count == 2 { request.close(sending: .normalClosure) }
        }

        // Then
        #expect(received == [.string("first"), .string("third")])
        #expect(await secondSend.value.failure?.isLost == true)
    }

    @Test
    func messagesWaitingOnACancelledEncodingAreSent() async throws {
        // Given
        let serializationQueue = DispatchQueue(label: "org.alamofire.tests.serializationQueue")
        let session = stored(Session.independent(serializationQueue: serializationQueue))
        let request = session.webSocketRequest(.websocketEcho)
        var events = request.streamingMessageEvents().makeAsyncIterator()
        await events.waitForConnection()
        // Holds the first value's encoding, so the second message waits behind it.
        serializationQueue.suspend()
        let firstSend = Task {
            await request.send(1) as Result<Void, WebSocketRequest.SendError<WebSocketRequest.EncodingError>>
        }
        // The first message is accepted inside `firstSend`, so wait for it before sending the second behind it.
        var isAccepted = false
        for _ in 0..<2000 where !isAccepted {
            try await Task.sleep(for: .milliseconds(1))
            isAccepted = !request.socketMutableState.read(\.messages.isEmpty)
        }

        // When
        request.send("second", queue: .global()) { _ in }
        firstSend.cancel()
        let firstResult = await firstSend.value
        serializationQueue.resume()
        var received: [URLSessionWebSocketTask.Message] = []
        while let message = await events.nextMessage() {
            received.append(message)
            request.close(sending: .normalClosure)
        }

        // Then
        #expect(isAccepted)
        #expect(received == [.string("second")])
        #expect(firstResult.failure?.isLost == true)
    }

    @Test
    func webSocketsCanStreamMessagesUsingAHandler() async {
        // Given
        let session = stored(Session.independent())
        let messages = Protected<[URLSessionWebSocketTask.Message]>([])

        // When
        let request = session.webSocketRequest(.websocket())
        await withCheckedContinuation { continuation in
            request.streamMessages { message in
                messages.write { $0.append(message) }
                continuation.resume()
            }
        }

        // Then
        let received = messages.read { $0 }
        #expect(received.count == 1 && TestMessage.data.matches(received[0]))

        await request.cancelAndWaitForFinish()
    }

    @Test
    func webSocketsCanStreamDecodableValuesUsingAHandler() async {
        // Given
        let session = stored(Session.independent())
        let values = Protected<[TestResponse]>([])

        // When
        let request = session.webSocketRequest(.websocketCount(1))
        await withCheckedContinuation { continuation in
            request.streamDecodable(TestResponse.self) { value in
                values.write { $0.append(value) }
                continuation.resume()
            }
        }

        // Then
        #expect(values.read { $0 }.count == 1)

        await request.cancelAndWaitForFinish()
    }

    @Test(arguments: [["protocol"], ["first", "second"]])
    func webSocketsConnectWithTheFirstRequestedProtocol(protocols: [String]) async {
        // Given
        let session = stored(Session.independent())

        // When
        let events = await session.webSocketRequest(.websocket(), configuration: .protocols(protocols)).streamingMessageEvents().collect()

        // Then
        #expect(events == [.connected(protocol: protocols[0]),
                           .receivedMessage,
                           .disconnected(closeCode: .normalClosure, reason: nil),
                           .completed(error: .nil)])
    }

    @Test
    func webSocketsCanReceiveMultipleMessages() async {
        // Given
        let count = 5
        let session = stored(Session.independent())

        // When
        let events = await session.webSocketRequest(.websocketCount(count)).streamingMessageEvents().collect()

        // Then
        let expected: [TestKind<TestMessage>] = [.connected(protocol: nil)] +
            Array(repeating: .receivedMessage, count: count) +
            [.disconnected(closeCode: .normalClosure, reason: nil), .completed(error: .nil)]
        #expect(events == expected)
    }

    @Test
    func everyHandlerReceivesEveryEventInOrder() async {
        // Given
        let monitor = MessageCountingMonitor()
        let session = stored(Session.independent(eventMonitors: [monitor]))
        let request = session.webSocketRequest(.websocketEcho)
        let messages = (0..<10).map(String.init)
        let recordedEvents = (0..<3).map { _ in Protected<[String]>([]) }

        // When
        for (index, events) in recordedEvents.enumerated() {
            request.streamMessageEvents(on: DispatchQueue(label: "org.alamofire.tests.handler\(index)")) { event in
                let description = switch event.kind {
                case .connected: "connected"
                case let .receivedMessage(.string(string)): string
                case .receivedMessage, .decoderFailed: "unexpected"
                case .disconnected: "disconnected"
                case .completed: "completed"
                }
                let count = events.write { events in
                    events.append(description)
                    return events.count
                }
                // One handler closes the socket once every message has been echoed, after `.connected`.
                if index == 0, count == messages.count + 1 {
                    event.socket?.close(sending: .normalClosure)
                }
            }
        }
        for message in messages {
            request.send(.string(message), queue: .global()) { _ in }
        }
        await monitor.waitForFinish()

        // Then
        let expected = ["connected"] + messages + ["disconnected", "completed"]
        for events in recordedEvents {
            #expect(events.read { $0 } == expected)
        }
    }

    @Test
    func webSocketsCanSendAndReceiveMessages() async {
        // Given
        let session = stored(Session.independent())
        let sentMessage = URLSessionWebSocketTask.Message.string("Echo")

        // When
        let request = session.webSocketRequest(.websocketEcho)
        request.streamMessageEvents { [unowned request] event in
            switch event.kind {
            case .connected:
                request.send(sentMessage) { _ in }
            case .receivedMessage:
                event.socket?.close(sending: .normalClosure)
            default:
                break
            }
        }
        let events = await request.streamingMessageEvents().collect()

        // Then
        #expect(events == [.connected(protocol: nil),
                           .receivedMessage(.string("Echo")),
                           .disconnected(closeCode: .normalClosure, reason: nil),
                           .completed(error: .nil)])
    }

    @Test
    func connectionReportedAfterCancellingIsIgnored() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(performing: Endpoint.websocketEcho, shouldAutomaticallyResume: false)
        let stream = request.streamingMessageEvents()

        // When
        // Simulate a `didOpenWithProtocol` callback already enqueued when the request was cancelled.
        request.underlyingQueue.sync {
            request.cancel()
            request.didConnect(protocol: nil)
        }
        let events = await stream.collect()

        // Then
        #expect(events == [.completed(error: .nonNil)])
        let isConnected = request.socketMutableState.read(\.isConnected)
        #expect(!isConnected)
    }

    // Each "é" is 2 bytes, so only 61 fit within the 123 byte limit without splitting one.
    @Test(arguments: [(reason: "bye", sentReason: "bye"),
                      (reason: String(repeating: "é", count: 100), sentReason: String(repeating: "é", count: 61))])
    func webSocketsCanCloseWithAReasonTruncatedToCompleteCharacters(reason: String, sentReason: String) async {
        // Given
        let session = stored(Session.independent())

        // When
        let events = await session.webSocketRequest(.websocketEcho).collectEvents { request in
            request.close(sending: .normalClosure, reason: reason)
        }

        // Then
        #expect(events == [.connected(protocol: nil),
                           .disconnected(closeCode: .normalClosure, reason: Data(sentReason.utf8)),
                           .completed(error: .nil)])
    }

    @Test(arguments: [URLSessionWebSocketTask.CloseCode.invalid, .noStatusReceived, .abnormalClosure, .tlsHandshakeFailure])
    func reservedCloseCodesAreSentAsNormalClosure(closeCode: URLSessionWebSocketTask.CloseCode) async {
        // Given
        let session = stored(Session.independent())

        // When
        let events = await session.webSocketRequest(.websocketEcho).collectEvents { $0.close(sending: closeCode) }

        // Then
        #expect(events == [.connected(protocol: nil),
                           .disconnected(closeCode: .normalClosure, reason: nil),
                           .completed(error: .nil)])
    }

    @Test
    func encodableMessagesCanBeSentAsStrings() async throws {
        // Given
        struct CodableMessage: Equatable, Codable, Sendable {
            var field = "value"
        }

        let session = stored(Session.independent())
        let sendResult = Capture<Result<Void, WebSocketRequest.SendError<WebSocketRequest.EncodingError>>?>()

        // When
        let request = session.webSocketRequest(.websocketEcho)
        request.streamMessageEvents { [unowned request] event in
            switch event.kind {
            case .connected:
                request.send(CodableMessage(), using: .json(messageType: .string), queue: .global()) { sendResult.value = $0 }
            case .receivedMessage:
                request.close(sending: .normalClosure)
            default:
                break
            }
        }
        let messages = await request.streamingMessages().collect()

        // Then
        #expect(sendResult.value?.isSuccess == true)
        let message = try #require(messages.first)
        guard case let .string(string) = message else {
            Issue.record("Expected a .string message, received \(message).")
            return
        }
        #expect(try JSONDecoder().decode(CodableMessage.self, from: Data(string.utf8)) == CodableMessage())
    }

    @Test
    func encodableMessageEncoderDefaultsToDataMessages() throws {
        // Given
        let encoder = JSONWebSocketMessageEncoder<String>(encoder: JSONEncoder())

        // When
        let message = try encoder.encode("value")

        // Then
        #expect(encoder.messageType == .data)
        #expect(message == .data(Data(#""value""#.utf8)))
    }

    @Test
    func encodableMessageEncoderThrowsForNonUTF8Strings() {
        // Given
        struct NonUTF8Encoder: DataEncoder {
            func encode<Value>(_ value: Value) throws -> Data where Value: Encodable {
                Data([0xFF])
            }
        }

        let encoder = EncodableWebSocketMessageEncoder<String, NonUTF8Encoder>(encoder: NonUTF8Encoder(), messageType: .string)

        // When
        let result = Result { () throws(WebSocketRequest.EncodingError) in try encoder.encode("value") }

        // Then
        let isInvalidUTF8 = if case .invalidUTF8(Data([0xFF])) = result.failure { true } else { false }
        #expect(isInvalidUTF8, "Encoding completed with \(result).")
    }

    @Test
    func webSocketsCanSendAndReceiveCodableMessages() async {
        // Given
        struct CodableMessage: Equatable, Codable, Sendable, TestKindReceivedValue {
            var field = "value"
        }

        let session = stored(Session.independent())
        let sentMessage = CodableMessage()

        // When
        let request = session.webSocketRequest(.websocketEcho)
        request.streamDecodableEvents(CodableMessage.self) { [unowned request] event in
            switch event.kind {
            case .connected:
                request.send(sentMessage) { _ in }
            case .receivedMessage:
                event.socket?.close(sending: .normalClosure)
            default:
                break
            }
        }
        let events = await request.streamingDecodableEvents(CodableMessage.self).collect()

        // Then
        #expect(events == [.connected(protocol: nil),
                           .receivedMessage(sentMessage),
                           .disconnected(closeCode: .normalClosure, reason: nil),
                           .completed(error: .nil)])
    }

    @Test
    func webSocketsCanBeCancelled() async {
        // Given
        let session = stored(Session.independent())

        // When
        let request = session.webSocketRequest(.websocketEcho)
        let events = await request.collectEvents { $0.cancel() }

        // Then
        #expect(events == [.connected(protocol: nil), .completed(error: .nonNil)])
        let completionError = if case let .completed(completion) = events.last?.kind { completion.error } else { AFError?.none }
        #expect(completionError?.isExplicitlyCancelledError == true)
        #expect(request.error?.isExplicitlyCancelledError == true)
    }

    @Test
    func sendReturnsStateErrorBeforeResume() async {
        // Given
        let session = stored(Session.independent(startRequestsImmediately: false))
        let request = session.webSocketRequest(.websocketEcho)

        // When
        let result: Result<Void, WebSocketRequest.SendError<Never>> = await request.send("hello")

        // Then
        #expect(result.failure?.failedState == .initialized)
    }

    @Test
    func sendAndPingAreAcceptedWhileAutomaticResumeIsPending() async {
        // Given
        let rootQueue = DispatchQueue(label: "org.alamofire.testRootQueue")
        let session = stored(Session.independent(rootQueue: rootQueue))
        let request = session.webSocketRequest(.websocketEcho)
        // Prevent the automatic resume scheduled by adding a handler from running until after the send and ping.
        rootQueue.suspend()
        request.streamMessageEvents { _ in }

        // When
        let sendResult = Protected<Result<Void, WebSocketRequest.SendError<Never>>?>(nil)
        let pingResult = Protected<WebSocketRequest.PingResult?>(nil)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let remaining = Protected(2)
            let complete: @Sendable () -> Void = {
                if remaining.write({ $0 -= 1; return $0 }) == 0 { continuation.resume() }
            }
            request.send("hello", queue: .global()) { result in sendResult.write { $0 = result }; complete() }
            request.sendPing(respondingOn: .global()) { result in pingResult.write { $0 = result }; complete() }
            rootQueue.resume()
        }

        // Then
        #expect(sendResult.read { $0?.isSuccess } == true, "Send completed with \(String(describing: sendResult.read { $0 })).")
        let isPong = if case .pong = pingResult.read({ $0 }) { true } else { false }
        #expect(isPong, "Ping completed with \(String(describing: pingResult.read { $0 })) rather than .pong.")

        await request.cancelAndWaitForFinish()
    }

    @Test(arguments: [false, true], [false, true])
    func pendingSendsAreLostWhenTheRequestEndsBeforeConnecting(closing: Bool, hasStreamHandler: Bool) async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketEcho, interceptor: ConnectionGate())
        request.resume()
        let events = hasStreamHandler ? request.streamingMessageEvents() : nil

        // When
        let result = await withCheckedContinuation { continuation in
            request.send("hello") { result in continuation.resume(returning: result) }
            request.end(closing: closing)
        }

        // Then
        #expect(result.failure?.isLost == true, "Send completed with \(result) rather than .lost.")
        if let events {
            #expect(await events.collect() == [.completed(error: closing ? .nil : .nonNil)])
        }
    }

    @Test
    func sendHandedToSocketCompletesWithSocketResultWhenClosed() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketEcho)
        let sendResult = Capture<Result<Void, WebSocketRequest.SendError<Never>>?>()

        // When
        request.streamMessageEvents { [unowned request] event in
            guard case .connected = event.kind else { return }

            // Large enough that the socket completes the send after its task completes.
            request.send(.data(Data(count: 200_000)), queue: .global()) { sendResult.value = $0 }
            request.close(sending: .normalClosure)
        }
        let events = await request.streamingMessageEvents().collect()

        // Then
        // The socket may finish sending before closing, or cancel the send, but the message was handed to it, so it's
        // never lost.
        let isSocketResult = switch sendResult.value {
        case .success, .failure(.socket): true
        default: false
        }
        #expect(isSocketResult, "Send completed with \(String(describing: sendResult.value)).")
        #expect(events.suffix(1) == [.completed(error: .nil)])
    }

    @Test
    func sendReturnsLostWhenTaskIsCancelledBeforeSending() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketEcho, interceptor: ConnectionGate())
        request.resume()

        // When
        let sendTask = Task { () -> Result<Void, WebSocketRequest.SendError<Never>> in await request.send("hello") }
        sendTask.cancel()
        let result = await sendTask.value

        // Then
        #expect(result.failure?.isLost == true, "Send completed with \(result) rather than .lost.")

        await request.cancelAndWaitForFinish()
    }

    @Test
    func sendsBeforeConnectingAreSentInOrder() async {
        // Given
        let session = stored(Session.independent())
        let messages = (0..<20).map { "\($0)" }
        let received = Protected<[String]>([])

        // When
        let gate = ConnectionGate()
        let request = session.webSocketRequest(.websocketEcho, interceptor: gate)
        request.streamMessageEvents { [unowned request] event in
            guard case let .receivedMessage(.string(string)) = event.kind else { return }

            let count = received.write { $0.append(string); return $0.count }
            if count == messages.count {
                request.close(sending: .normalClosure)
            }
        }
        let stream = request.streamingMessageEvents()
        async let events = stream.collect()
        let results = Protected<[String]>([])
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let remaining = Protected(messages.count)
            for message in messages {
                request.send(message, queue: .main) { result in
                    if result.isSuccess { results.write { $0.append(message) } }
                    if remaining.write({ $0 -= 1; return $0 }) == 0 { continuation.resume() }
                }
            }
            gate.open()
        }
        _ = await events

        // Then
        #expect(results.read { $0 } == messages)
        #expect(received.read { $0 } == messages)
    }

    @Test
    func sendCompletionHandlersAreCalledBeforeCompletion() async {
        // Given
        let session = stored(Session.independent())
        let sendsCompleted = Protected(0)

        // When
        let request = session.webSocketRequest(.websocketEcho, interceptor: ConnectionGate())
        let sendCountAtCompletion = await withCheckedContinuation { (continuation: CheckedContinuation<Int, Never>) in
            request.streamMessageEvents { event in
                if case .completed = event.kind {
                    continuation.resume(returning: sendsCompleted.read { $0 })
                }
            }
            for index in 0..<5 {
                // Concurrent queue ensures handlers aren't ordered before `.completed` merely by queue order.
                request.send("\(index)", queue: .global()) { _ in sendsCompleted.write { $0 += 1 } }
            }
            request.close(sending: .normalClosure)
        }

        // Then
        #expect(sendCountAtCompletion == 5)
    }

    @Test
    func sendAfterCompletionFailsWithFinishedState() async {
        // Given
        let session = stored(Session.independent())

        // When
        let request = session.webSocketRequest(.websocket())
        _ = await request.streamingMessageEvents().collect()
        let result: Result<Void, WebSocketRequest.SendError<Never>> = await request.send("late")

        // Then
        #expect(result.failure?.failedState == .finished)
    }

    @Test
    func sendFailsWithEncoderError() async {
        // Given
        struct EncodingFailure: Error, Equatable {}
        struct ThrowingEncoder: DataEncoder {
            func encode<Value>(_ value: Value) throws -> Data where Value: Encodable {
                throw EncodingFailure()
            }
        }

        let session = stored(Session.independent())

        // When
        let request = session.webSocketRequest(.websocketEcho)
        let stream = request.streamingMessageEvents()
        async let events = stream.collect()
        let result: Result<Void, WebSocketRequest.SendError<WebSocketRequest.EncodingError>> = await request.send("hello", using: ThrowingEncoder())
        request.cancel()
        _ = await events

        // Then
        let isEncodingFailure = if case let .encoder(.encoding(error)) = result.failure { error is EncodingFailure } else { false }
        #expect(isEncodingFailure, "Send completed with \(result).")
    }

    @Test
    func repeatedPingsReceivePongs() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketEcho)
        request.resume()

        // When
        var pongs = 0
        for _ in 0..<100 {
            if case .pong = await request.sendPing() { pongs += 1 }
        }
        await request.cancelAndWaitForFinish()

        // Then
        #expect(pongs == 100)
    }

    @Test
    func sendPingReturnsUnsentAfterCompletion() async {
        // Given
        let session = stored(Session.independent())

        // When
        let request = session.webSocketRequest(.websocket())
        _ = await request.streamingMessageEvents().collect()
        let result = await request.sendPing()

        // Then
        let isUnsent = if case .unsent = result { true } else { false }
        #expect(isUnsent)
    }

    @Test
    func sendPingReturnsUnsentBeforeResume() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketEcho)

        // When
        let result = await request.sendPing()

        // Then
        let isUnsent = if case .unsent = result { true } else { false }
        #expect(isUnsent, "Unresumed request completed ping with \(result) rather than .unsent.")

        await request.cancelAndWaitForFinish()
    }

    @Test
    func sendPingBeforeConnectingIsSentOnceConnected() async throws {
        // Given
        let session = stored(Session.independent())
        let gate = ConnectionGate()
        let request = session.webSocketRequest(.websocketPings(count: 10), interceptor: gate)
        request.resume()
        let timeout = Duration.milliseconds(250)

        // When: ping is sent with a resumed request, but the socket isn't connected until after the timeout elapses.
        async let pingResult = request.sendPing(timeout: timeout)
        // Only a minimum wait, which can't cause a spurious failure, as the ping can't be sent until the gate opens.
        try await Task.sleep(for: timeout * 2)
        gate.open()
        let result = await pingResult

        // Then: the ping waits for the connection, and the timeout only applies once it's sent.
        let isPong = if case .pong = result { true } else { false }
        #expect(isPong, "Ping sent before connection completed with \(result) rather than .pong.")

        await request.cancelAndWaitForFinish()
    }

    @Test
    func sendPingTimesOutWhenPongIsDelayed() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketPings(count: 10, pongDelay: 2000))
        request.resume()

        // When
        let result = await request.sendPing(timeout: .milliseconds(100))

        // Then
        let isTimedOut = if case .timedOut = result { true } else { false }
        #expect(isTimedOut, "Ping completed with \(result) rather than .timedOut.")

        await request.cancelAndWaitForFinish()
    }

    @Test
    func sendPingWithTimeoutReceivesPong() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketEcho)
        request.resume()

        // When
        let result = await request.sendPing(timeout: .seconds(10))

        // Then
        let isPong = if case .pong = result { true } else { false }
        #expect(isPong, "Ping completed with \(result) rather than .pong.")

        await request.cancelAndWaitForFinish()
    }

    @Test(arguments: [false, true], [false, true])
    func pendingPingsAreLostWhenTheRequestEndsBeforeConnecting(closing: Bool, hasStreamHandler: Bool) async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketPings(count: 10), interceptor: ConnectionGate())
        request.resume()
        if hasStreamHandler { request.streamMessageEvents { _ in } }

        // When
        let result = await withCheckedContinuation { continuation in
            request.sendPing { result in continuation.resume(returning: result) }
            request.end(closing: closing)
        }

        // Then
        let isLost = if case .lost = result { true } else { false }
        #expect(isLost, "Ping completed with \(result) rather than .lost.")
    }

    @Test
    func sendPingReturnsLostWhenTaskIsCancelled() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketPings(count: 10), interceptor: ConnectionGate())
        request.resume()

        // When
        let pingTask = Task { await request.sendPing() }
        pingTask.cancel()
        let result = await pingTask.value

        // Then
        let isLost = if case .lost = result { true } else { false }
        #expect(isLost, "Ping completed with \(result) rather than .lost.")

        await request.cancelAndWaitForFinish()
    }

    @Test
    func automaticPingsAreSent() async {
        // Given
        let session = stored(Session.independent())

        // When
        // The server closes with .goingAway once it receives the expected number of pings.
        let events = await session.webSocketRequest(.websocketPings(), configuration: .pingInterval(0.01))
            .streamingMessageEvents()
            .collect()

        // Then
        #expect(events == [.connected,
                           .disconnected(closeCode: .goingAway, reason: nil),
                           .completed(error: .nil)])
    }

    @Test(arguments: [Duration.zero, .seconds(-1), .nanoseconds(1)])
    func automaticPingIntervalIsAtLeastOneMillisecond(interval: Duration) {
        // Given
        let failingPing = WebSocketRequest.Configuration.AutomaticPing(interval: interval)
        let waitingPing = WebSocketRequest.Configuration.AutomaticPing(interval: interval,
                                                                       timeout: .seconds(1),
                                                                       unansweredPingAction: .keepWaiting)
        var mutatedPing = WebSocketRequest.Configuration.AutomaticPing()

        // When
        mutatedPing.interval = interval

        // Then
        #expect(failingPing.interval == .milliseconds(1))
        #expect(failingPing.effectiveTimeout == .milliseconds(1))
        #expect(waitingPing.interval == .milliseconds(1))
        #expect(waitingPing.effectiveTimeout == .seconds(1))
        #expect(mutatedPing.interval == .milliseconds(1))
    }

    @Test
    func automaticPingIntervalDefaultsTo25Seconds() {
        // Given, When
        let automaticPing = WebSocketRequest.Configuration.AutomaticPing()

        // Then
        #expect(automaticPing.interval == .seconds(25))
    }

    @Test
    func pingResultsAreReportedToEventMonitors() async {
        // Given
        let monitor = PingRecordingMonitor()
        let session = stored(Session.independent(startRequestsImmediately: false, eventMonitors: [monitor]))
        let request = session.webSocketRequest(.websocketEcho)
        let unconnectedRequest = session.webSocketRequest(.websocketEcho, interceptor: ConnectionGate())

        // When
        _ = await request.sendPing()
        request.resume()
        _ = await request.sendPing()
        unconnectedRequest.resume()
        await withCheckedContinuation { continuation in
            unconnectedRequest.sendPing { _ in continuation.resume() }
            unconnectedRequest.cancel()
        }
        await monitor.queue.pendingWork()
        await request.cancelAndWaitForFinish()

        // Then
        #expect(monitor.results.read { $0 } == ["unsent", "pong", "lost"])
    }

    @Test
    func automaticPingResultsAreReportedToEventMonitors() async {
        // Given
        let monitor = PingRecordingMonitor()
        let session = stored(Session.independent(eventMonitors: [monitor]))
        // The server closes the connection once it receives 3 pings.
        let automaticPing = WebSocketRequest.Configuration.AutomaticPing(interval: .milliseconds(10),
                                                                         timeout: .seconds(5),
                                                                         unansweredPingAction: .keepWaiting)
        let request = session.webSocketRequest(.websocketPings(count: 3), configuration: .init(automaticPing: automaticPing))

        // When
        _ = await request.streamingMessageEvents().collect()
        await monitor.queue.pendingWork()

        // Then
        let results = monitor.results.read { $0 }
        #expect(results.prefix(3) == ["automatic pong", "automatic pong", "automatic pong"], "Recorded \(results).")
        #expect(results.allSatisfy { $0.hasPrefix("automatic") })
    }

    @Test
    func automaticPingTimeoutsFailRequest() async {
        // Given
        let monitor = CloseRecordingMonitor()
        let session = stored(Session.independent(eventMonitors: [monitor]))
        let automaticPing = WebSocketRequest.Configuration.AutomaticPing(interval: .milliseconds(10),
                                                                         timeout: .milliseconds(50),
                                                                         failureAction: .failRequest(count: 2),
                                                                         unansweredPingAction: .keepWaiting)

        let request = session.webSocketRequest(.websocketPings(count: 100, pongDelay: 2000),
                                               configuration: .init(automaticPing: automaticPing))

        // When
        let events = await request.streamingMessageEvents().collect()

        // Then
        #expect(events == [.connected, .completed(error: .nonNil)])
        #expect(request.error?.pingFailure == WebSocketRequest.PingFailure(consecutiveFailures: 2))
        #expect(!request.isCancelled)
        #expect(monitor.closeCodes.read { $0 }.isEmpty)
    }

    @Test
    func connectionFailuresTakePrecedenceOverPingFailures() {
        // Given
        let pingFailure = WebSocketRequest.PingFailure(consecutiveFailures: 2)
        let connectionLost = AFError.sessionTaskFailed(error: URLError(.networkConnectionLost))
        let cancelled = AFError.sessionTaskFailed(error: URLError(.cancelled))

        // When
        let afterConnectionLoss = WebSocketRequest.reportedError(for: connectionLost, pingFailure: pingFailure, isClosed: false)
        let afterCancellation = WebSocketRequest.reportedError(for: cancelled, pingFailure: pingFailure, isClosed: false)
        let afterClose = WebSocketRequest.reportedError(for: cancelled, pingFailure: nil, isClosed: true)
        let withoutPingFailure = WebSocketRequest.reportedError(for: cancelled, pingFailure: nil, isClosed: false)

        // Then
        #expect((afterConnectionLoss?.underlyingError as? URLError)?.code == .networkConnectionLost)
        #expect(afterCancellation?.pingFailure == pingFailure)
        #expect(afterClose == nil)
        #expect((withoutPingFailure?.underlyingError as? URLError)?.code == .cancelled)
    }

    @Test
    func requestsFailedByAutomaticPingsCanBeRetried() async {
        // Given
        let session = stored(Session.independent())
        let automaticPing = WebSocketRequest.Configuration.AutomaticPing(interval: .milliseconds(10),
                                                                         timeout: .milliseconds(50),
                                                                         failureAction: .failRequest(count: 1),
                                                                         unansweredPingAction: .keepWaiting)
        let retrier = Retrier { request, _, error, completion in
            completion(request.retryCount == 0 && error.asAFError?.pingFailure != nil ? .retry : .doNotRetry)
        }
        let request = session.webSocketRequest(.websocketPings(count: 100, pongDelay: 2000),
                                               configuration: .init(automaticPing: automaticPing),
                                               interceptor: retrier)

        // When
        let events = await request.streamingMessageEvents().collect()

        // Then
        #expect(events == [.connected, .connected, .completed(error: .nonNil)])
        #expect(request.retryCount == 1)
        #expect(request.error?.pingFailure == WebSocketRequest.PingFailure(consecutiveFailures: 1))
    }

    @Test(.timeLimit(seconds: 60))
    func unansweredAutomaticPingFailsByDefault() async {
        // Given
        let session = stored(Session.independent())
        // Without a timeout, pongs are delayed far longer than the interval, as for a half-open connection.
        let automaticPing = WebSocketRequest.Configuration.AutomaticPing(interval: .milliseconds(10),
                                                                         timeout: nil,
                                                                         failureAction: .failRequest(count: 1))
        let request = session.webSocketRequest(.websocketPings(count: 1000, pongDelay: 60_000),
                                               configuration: .init(automaticPing: automaticPing))

        // When
        let events = await request.streamingMessageEvents().collect()

        // Then
        #expect(events == [.connected, .completed(error: .nonNil)])
        #expect(request.error?.pingFailure == WebSocketRequest.PingFailure(consecutiveFailures: 1))
    }

    @Test
    func unansweredAutomaticPingKeepsWaitingForLatePong() async {
        // Given
        let session = stored(Session.independent())
        // Pongs arrive after the interval, which would fail the request if late pongs were failed.
        let automaticPing = WebSocketRequest.Configuration.AutomaticPing(interval: .milliseconds(1),
                                                                         timeout: nil,
                                                                         failureAction: .failRequest(count: 1),
                                                                         unansweredPingAction: .keepWaiting)
        let request = session.webSocketRequest(.websocketPings(count: 2, pongDelay: 50),
                                               configuration: .init(automaticPing: automaticPing))

        // When
        let events = await request.streamingMessageEvents().collect()

        // Then
        #expect(events == [.connected, .disconnected(closeCode: .goingAway, reason: nil), .completed(error: .nil)])
        #expect(request.error == nil)
    }

    @Test
    func webSocketFailsWithTooSmallMaximumMessageSize() async {
        // Given
        let session = stored(Session.independent())

        // When
        let events = await session.webSocketRequest(.websocket(), configuration: .maximumMessageSize(1))
            .streamingMessageEvents()
            .collect()

        // Then
        #expect(events == [.connected, .completed(error: .nonNil)])
    }

    @Test
    func webSocketsCanHaveMultipleHandlers() async {
        // Given
        let session = stored(Session.independent())

        // When
        let request = session.webSocketRequest(.websocket(closeCode: .goingAway))
        let firstStream = request.streamingMessageEvents()
        let secondStream = request.streamingMessageEvents()
        async let firstEvents = firstStream.collect()
        async let secondEvents = secondStream.collect()
        let (first, second) = await (firstEvents, secondEvents)

        // Then
        let expected: [TestKind<TestMessage>] = [.connected(protocol: nil),
                                                 .receivedMessage(.data),
                                                 .disconnected(closeCode: .goingAway, reason: nil),
                                                 .completed(error: .nil)]
        #expect(first == expected)
        #expect(second == expected)
    }

    @Test
    func webSocketsCanConnectAfterRedirectToAnotherHost() async {
        // Given
        let session = stored(Session.independent())
        var components = URLComponents(url: Endpoint.websocketEcho.url, resolvingAgainstBaseURL: false)!
        // Firewalk only upgrades the first request on a connection, so redirect to another host for a new connection.
        components.host = components.host == "localhost" ? "127.0.0.1" : "localhost"
        let request = session.webSocketRequest(.redirectTo(components.url!.absoluteString))
        var events = request.streamingMessageEvents().makeAsyncIterator()
        await events.waitForConnection()

        // When
        let result: Result<Void, WebSocketRequest.SendError<Never>> = await request.send("redirected")
        let message = await events.nextMessage()
        request.close(sending: .normalClosure)
        while await events.next() != nil {}

        // Then
        #expect(result.isSuccess, "Send completed with \(result).")
        #expect(message == .string("redirected"))
        #expect(request.response?.statusCode == 101)
        #expect(request.response?.url?.host == components.host)
    }

    @Test(arguments: [("http://example.com/socket", "ws://example.com/socket"),
                      ("https://example.com/socket", "wss://example.com/socket"),
                      ("ws://example.com/socket", "ws://example.com/socket"),
                      ("wss://example.com/socket", "wss://example.com/socket")])
    func cURLRequestUsesWebSocketSchemeAndRequestedProtocols(url: String, expectedURL: String) {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(to: url, configuration: .protocols(["chat", "superchat"]))

        // When
        let cURLRequest = request.cURLRequest(for: URLRequest(url: URL(string: url)!))

        // Then
        #expect(cURLRequest.url?.absoluteString == expectedURL)
        #expect(cURLRequest.headers["Sec-WebSocket-Protocol"] == "chat, superchat")
    }

    @Test
    func cURLDescriptionDescribesWebSocketHandshake() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketEcho, configuration: .protocols(["chat"]))

        // When
        let description = await withCheckedContinuation { continuation in
            request.cURLDescription { continuation.resume(returning: $0) }
            request.resume()
        }
        await request.cancelAndWaitForFinish()

        // Then
        let expectedURL = Endpoint.websocketEcho.url.absoluteString.replacingOccurrences(of: "http://", with: "ws://")
        #expect(description.hasSuffix("\"\(expectedURL)\""), "Description: \(description)")
        #expect(description.contains("-H \"Sec-WebSocket-Protocol: chat\""), "Description: \(description)")
        #expect(request.request?.headers["Sec-WebSocket-Protocol"] == nil)
    }

    @Test
    func messagesEncodedAfterCancellingStartsAreLost() async {
        // Given
        let serializationQueue = DispatchQueue(label: "org.alamofire.tests.serializationQueue")
        let session = stored(Session.independent(serializationQueue: serializationQueue))
        let request = session.webSocketRequest(.websocketEcho)
        var events = request.streamingMessageEvents(closing: .never).makeAsyncIterator()
        await events.waitForConnection()
        let lostResults = Protected<[Bool]>([])
        // Holds the first value's encoding, so the second message waits behind it.
        serializationQueue.suspend()
        request.send(1, queue: .global()) { result in lostResults.write { $0.append(result.failure?.isLost == true) } }
        request.send(Data("second".utf8), queue: .global()) { result in
            lostResults.write { $0.append(result.failure?.isLost == true) }
        }

        // When
        // `cancel()` transitions the state before draining unsent messages, so simulate encoding finishing in between.
        request.mutableState.write { $0.state = .cancelled }
        serializationQueue.resume()
        serializationQueue.sync {}
        let isStillQueued = !request.socketMutableState.read(\.messages.isEmpty)
        request.mutableState.write { $0.state = .resumed }
        request.cancel()
        while await events.next() != nil {}

        // Then
        #expect(isStillQueued)
        #expect(lostResults.read { $0 } == [true, true])
    }

    @Test
    func suspendingWithAPingAwaitingAVeryLongTimeoutDoesNotCrash() async throws {
        // Given
        let session = stored(Session.independent())
        // Pongs are never sent within the test, so the ping stays inflight.
        let request = session.webSocketRequest(.websocketPings(count: 1000, pongDelay: 60_000))
        request.resume()
        async let pingResult = request.sendPing(timeout: .seconds(Int64.max))
        var isPingInflight = false
        for _ in 0..<2000 where !isPingInflight {
            try await Task.sleep(for: .milliseconds(1))
            isPingInflight = request.socketMutableState.read { $0.pings.values.contains(where: \.isSent) }
        }

        // When
        request.suspend()
        request.resume()
        await request.cancelAndWaitForFinish()
        let isLost = if case .lost = await pingResult { true } else { false }

        // Then
        #expect(isPingInflight)
        #expect(isLost)
    }

    @Test
    func timedPingsDontKeepRequestAliveAfterFinishing() async throws {
        // Given
        let session = stored(Session.independent())
        weak var weakRequest: WebSocketRequest?
        var isPong = false

        // When
        do {
            let request = session.webSocketRequest(.websocketEcho)
            weakRequest = request
            var events = request.streamingMessageEvents(closing: .never).makeAsyncIterator()
            await events.waitForConnection()
            if case .pong = await request.sendPing(timeout: .seconds(60)) { isPong = true }
            request.close(sending: .normalClosure)
            while await events.next() != nil {}
        }
        for _ in 0..<1000 where weakRequest != nil {
            try await Task.sleep(for: .milliseconds(1))
        }

        // Then
        #expect(isPong)
        #expect(weakRequest == nil)
    }

    @Test
    func closingBeforeTaskIsCreatedDoesNotReportClose() async {
        // Given
        let monitor = CloseRecordingMonitor()
        let session = stored(Session.independent(startRequestsImmediately: false, eventMonitors: [monitor]))
        let request = session.webSocketRequest(.websocketEcho)

        // When
        request.close(sending: .goingAway)
        await monitor.waitForFinish()

        // Then
        #expect(request.state == .cancelled)
        #expect(monitor.closeCodes.read { $0 }.isEmpty)
    }

    @Test
    func completedEventCarriesRequestResponseAndMetrics() async {
        // Given
        let session = stored(Session.independent())

        // When
        let events = await session.webSocketRequest(.websocket()).streamingMessageEvents().collect()

        // Then
        #expect(events == [.connected(protocol: nil),
                           .receivedMessage,
                           .disconnected(closeCode: .normalClosure, reason: nil),
                           .completed(request: .nonNil, response: .nonNil, metrics: .nonNil, error: .nil)])
    }

    @Test
    func streamsThatNeverCloseLeaveRequestAlive() async {
        // Given
        let session = stored(Session.independent())

        // When
        let request = session.webSocketRequest(.websocketEcho)
        let stream = request.streamingMessageEvents(closing: .never)
        _ = await stream.first { if case .connected = $0.kind { true } else { false } }
        let ping = await request.sendPing()

        // Then
        let isPong = if case .pong = ping { true } else { false }
        #expect(isPong)

        // Cleanup: the request is still alive, so it must be explicitly finished.
        await request.cancelAndWaitForFinish()
    }

    @Test(arguments: [WebSocketRequest.StreamClosingBehavior.immediately, .afterLastObserver])
    func endingTheLastStreamEarlyClosesTheSocket(closing: WebSocketRequest.StreamClosingBehavior) async {
        // Given
        let monitor = CloseRecordingMonitor()
        let session = stored(Session.independent(eventMonitors: [monitor]))
        let request = session.webSocketRequest(.websocketEcho)

        // When
        _ = await request.streamingMessageEvents(closing: closing).first { if case .connected = $0.kind { true } else { false } }
        await monitor.waitForFinish()

        // Then
        #expect(monitor.closeCodes.read { $0 } == [.goingAway])
        #expect(request.error == nil)
    }

    @Test
    func endingAStreamEarlyClosesTheSocketForOtherHandlers() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketEcho)
        let events = request.streamingMessageEvents()

        // When
        _ = await request.streamingMessageEvents().first { if case .connected = $0.kind { true } else { false } }
        let collectedEvents = await events.collect()

        // Then
        #expect(collectedEvents == [.connected(protocol: nil),
                                    .disconnected(closeCode: .goingAway, reason: nil),
                                    .completed(error: .nil)])
    }

    @Test
    func endingAStreamEarlyAfterTheLastObserverLeavesTheSocketOpenForOtherHandlers() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketEcho)
        var messages = request.streamingMessages().makeAsyncIterator()

        // When
        _ = await request.streamingMessageEvents(closing: .afterLastObserver).first { if case .connected = $0.kind { true } else { false } }
        request.send("hello", queue: .global()) { _ in }
        let message = await messages.next()
        await request.cancelAndWaitForFinish()

        // Then
        #expect(message == .string("hello"))
    }

    @Test
    func closingBeforeConnectingCompletesWithoutCancellationError() async {
        // Given
        let session = stored(Session.independent())

        // When
        // The server doesn't accept the connection during the test, so the task never connects. The delay is never
        // waited on, as the close cancels the task.
        let request = session.webSocketRequest(.websocketEcho(openDelay: 60_000))
        request.onURLSessionTaskCreation { _ in request.close(sending: .normalClosure) }
        let events = await request.streamingMessageEvents().collect()

        // Then
        #expect(events == [.completed(error: .nil)])
        #expect(request.error == nil)
    }

    @Test
    func taskCompletingAfterFinishDoesNotFinishAgain() async {
        // Given
        let finishCount = Protected(0)
        let monitorQueue = DispatchQueue(label: "org.alamofire.tests.finishCount")
        let monitor = ClosureEventMonitor(queue: monitorQueue)
        monitor.requestDidFinish = { _ in finishCount.write { $0 += 1 } }
        let session = stored(Session.independent(startRequestsImmediately: false, eventMonitors: [monitor]))
        let request = session.webSocketRequest(.websocketEcho)

        // When
        await withCheckedContinuation { continuation in
            request.onFinish { continuation.resume() }
            request.close(sending: .goingAway)
        }
        // Simulate a task created while `close` raced the request's start, which completes after the request has
        // already finished.
        let task = URLSession.shared.webSocketTask(with: URL(string: "ws://localhost:8080")!)
        request.underlyingQueue.async { request.didCompleteTask(task, with: nil) }
        // Wait for any finish the completion triggers: `didCompleteTask` and `notifyRequestDidFinish` each run on
        // `underlyingQueue`, then `requestDidFinish` is delivered on the monitor's queue.
        await request.underlyingQueue.pendingWork()
        await request.underlyingQueue.pendingWork()
        await monitorQueue.pendingWork()

        // Then
        #expect(finishCount.read { $0 } == 1)
    }

    @Test
    func requestDidFinishIsCalledAfterStreamHandlersReceiveCompletion() async {
        // Given
        let order = Protected<[String]>([])
        let continuation = Protected<CheckedContinuation<Void, Never>?>(nil)
        let record: @Sendable (String) -> Void = { value in
            if order.write({ $0.append(value); return $0.count }) == 2 { continuation.read { $0 }?.resume() }
        }
        let rootQueue = DispatchQueue(label: "org.alamofire.tests.rootQueue")
        let monitorQueue = DispatchQueue(label: "org.alamofire.tests.monitorQueue")
        // Holds delivery of all stream events until the final `.completed` event has been produced.
        let handlerQueue = DispatchQueue(label: "org.alamofire.tests.handlerQueue")
        handlerQueue.suspend()
        let monitor = WebSocketEventMonitor(queue: monitorQueue,
                                            didReceiveCompletedEvent: {
                                                // `.completed` is now enqueued on `handlerQueue`. Before delivering
                                                // it, let any `requestDidFinish` it doesn't wait for fire: notified on
                                                // `rootQueue`, then delivered on `monitorQueue`.
                                                rootQueue.async {
                                                    rootQueue.async { monitorQueue.async { handlerQueue.resume() } }
                                                }
                                            },
                                            requestDidFinish: { record("requestDidFinish") })
        let session = stored(Session.independent(rootQueue: rootQueue, eventMonitors: [monitor]))

        // When
        await withCheckedContinuation { (checkedContinuation: CheckedContinuation<Void, Never>) in
            continuation.write { $0 = checkedContinuation }
            session.webSocketRequest(.websocket()).streamMessageEvents(on: handlerQueue) { event in
                if case .completed = event.kind { record("completed") }
            }
        }

        // Then
        #expect(order.read { $0 } == ["completed", "requestDidFinish"])
    }

    @Test
    func addingStreamToFinishedRequestDoesNotChangeState() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocket(closeCode: .goingAway))
        _ = await request.streamingMessageEvents().collect()

        // When
        let stream = request.streamingMessageEvents()
        let stateAfterAdding = request.state
        let events = await stream.collect()

        // Then
        #expect(stateAfterAdding == .finished)
        #expect(request.state == .finished)
        #expect(events == [.completed(error: .nil)])
    }

    @Test
    func allMessagesSentBeforeServerCloseAreReceived() async {
        // Given
        let session = stored(Session.independent())
        let count = 1000

        // When
        let events = await session.webSocketRequest(.websocketCount(count)).streamingMessageEvents().collect()

        // Then
        let expected: [TestKind<TestMessage>] = [.connected]
            + Array(repeating: .receivedMessage, count: count)
            + [.disconnected(closeCode: .normalClosure, reason: nil), .completed(error: .nil)]
        #expect(events.count == expected.count)
        #expect(events == expected)
    }

    @Test(arguments: [false, true], [false, true])
    func cancellingWhileRetryIsPendingFinishesRequest(closing: Bool, afterRetryDecision: Bool) async {
        // Given
        let session = stored(Session.independent())
        let interceptor = HeldInterceptor()
        let request = session.webSocketRequest(.status(500), interceptor: interceptor)
        let events = Task { await request.streamingMessageEvents(closing: .never).collect() }
        var retries = interceptor.retries.makeAsyncIterator()
        let completeRetry = await retries.next()

        // When
        if afterRetryDecision {
            // The delay is never waited on, as stopping the request finishes it immediately.
            completeRetry?(.retryWithDelay(60))
            // The retry decision is delivered on `rootQueue`, then handled by the request on `underlyingQueue`.
            await request.underlyingQueue.pendingWork()
            await request.underlyingQueue.pendingWork()
        }
        if closing {
            request.close(sending: .normalClosure)
        } else {
            request.cancel()
        }
        if !afterRetryDecision {
            completeRetry?(.retry)
        }
        let collected = await withTimeout { await events.value }

        // Then
        #expect(collected != nil)
        if let collected {
            #expect(collected == [.completed(error: .nonNil)])
        }
    }

    @Test
    func resumedSocketContinuesReceivingMessagesAfterSuspension() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketEcho)
        let stream = request.streamingMessageEvents(closing: .never)
        let firstMessage = Task { await stream.first { if case .receivedMessage = $0.kind { true } else { false } } }
        // A pong means the socket has connected.
        _ = await request.sendPing()

        // When
        request.suspend()
        await request.underlyingQueue.pendingWork()
        request.resume()
        await request.underlyingQueue.pendingWork()
        let sendResult = await withTimeout { () async -> Result<Void, WebSocketRequest.SendError<Never>> in
            await request.send(.string("after resume"))
        }
        let received = await withTimeout { await firstMessage.value }

        // Then
        #expect(sendResult?.isSuccess == true)
        #expect(received??.kind == .receivedMessage(.string("after resume")))

        await request.cancelAndWaitForFinish()
    }

    @Test
    func failedAutomaticPingAfterConnectionDropDoesNotMaskConnectionError() async {
        // Given
        let session = stored(Session.independent())
        // The server drops the connection, without a close frame, on receipt of the first ping, while its pong is
        // delayed, so the inflight ping fails along with the connection.
        let automaticPing = WebSocketRequest.Configuration.AutomaticPing(interval: .milliseconds(1),
                                                                         timeout: nil,
                                                                         failureAction: .failRequest(count: 1),
                                                                         unansweredPingAction: .keepWaiting)
        let request = session.webSocketRequest(.websocketPings(count: 1, pongDelay: 5000, drop: true),
                                               configuration: .init(automaticPing: automaticPing))

        // When
        let events = await request.streamingMessageEvents().collect()

        // Then
        #expect(events.first?.kind == .connected(protocol: nil))
        #expect(request.error?.isSessionTaskError == true)
        #expect(request.error?.isExplicitlyCancelledError == false)
        #expect(!request.isCancelled)
    }

    @Test
    func failedAutomaticPingFromDroppedConnectionDoesNotFailRetriedRequest() async {
        // Given
        let session = stored(Session.independent())
        let automaticPing = WebSocketRequest.Configuration.AutomaticPing(interval: .milliseconds(1),
                                                                         timeout: nil,
                                                                         failureAction: .failRequest(count: 1),
                                                                         unansweredPingAction: .keepWaiting)
        let retrier = Retrier { request, _, _, completion in
            completion(request.retryCount == 0 ? .retry : .doNotRetry)
        }
        let request = session.webSocketRequest(.websocketPings(count: 1, pongDelay: 5000, drop: true),
                                               configuration: .init(automaticPing: automaticPing),
                                               interceptor: retrier)

        // When
        let events = await request.streamingMessageEvents().collect()

        // Then
        #expect(events.count { $0.kind == .connected(protocol: nil) } == 2)
        #expect(request.retryCount == 1)
        #expect(request.error?.isSessionTaskError == true)
        #expect(!request.isCancelled)
    }

    @Test
    func failedAutomaticPingAfterServerCloseDoesNotFailRequest() async {
        // Given
        let session = stored(Session.independent())
        // The server closes on receipt of the first ping, while its pong is delayed, so the ping fails after the
        // server has already disconnected.
        let automaticPing = WebSocketRequest.Configuration.AutomaticPing(interval: .milliseconds(1),
                                                                         timeout: nil,
                                                                         failureAction: .failRequest(count: 1),
                                                                         unansweredPingAction: .keepWaiting)
        let request = session.webSocketRequest(.websocketPings(count: 1, pongDelay: 5000),
                                               configuration: .init(automaticPing: automaticPing))

        // When
        let events = await request.streamingMessageEvents().collect()

        // Then
        #expect(events == [.connected, .disconnected(closeCode: .goingAway, reason: nil), .completed(error: .nil)])
        #expect(request.error == nil)
    }

    @Test
    func automaticPingsContinueAfterSuspension() async throws {
        // Given
        let session = stored(Session.independent())
        // The server closes the connection once it receives 5 pings.
        let automaticPing = WebSocketRequest.Configuration.AutomaticPing(interval: .milliseconds(10))
        let request = session.webSocketRequest(.websocketPings(count: 5), configuration: .init(automaticPing: automaticPing))
        let stream = request.streamingMessageEvents(closing: .never)
        _ = await request.sendPing()

        // When
        request.suspend()
        // Long enough for every remaining ping to be sent, if pings were sent while suspended.
        try await Task.sleep(for: .milliseconds(100))
        let stateAfterSuspension = request.state
        request.resume()
        let events = await stream.collect()

        // Then
        #expect(stateAfterSuspension == .suspended)
        #expect(events == [.connected, .disconnected(closeCode: .goingAway, reason: nil), .completed(error: .nil)])
    }

    @Test
    func closingAfterTaskCompletesButBeforeItsCompletionIsDeliveredFinishesRequest() async throws {
        // Given
        func waitForTaskState(of request: WebSocketRequest, _ state: URLSessionTask.State) async throws -> Bool {
            for _ in 0..<2000 {
                if request.task?.state == state { return true }
                try await Task.sleep(for: .milliseconds(1))
            }
            return false
        }

        let rootQueue = DispatchQueue(label: "org.alamofire.tests.rootQueue")
        let monitor = CloseRecordingMonitor()
        let session = stored(Session.independent(rootQueue: rootQueue, eventMonitors: [monitor]))
        // A delayed, non-upgrade response keeps the handshake in flight long enough to block `rootQueue`, then fails it.
        let request = session.webSocketRequest(.delay(1))
        let stream = request.streamingMessageEvents(closing: .never)
        let isRunning = try await waitForTaskState(of: request, .running)
        // Block delivery of the task's delegate callbacks, which are delivered on `rootQueue`. The failed handshake
        // still completes the task.
        let blocker = DispatchSemaphore(value: 0)
        rootQueue.async { blocker.wait() }
        let isCompleted = try await waitForTaskState(of: request, .completed)

        // When
        request.close(sending: .normalClosure)
        blocker.signal()
        let events = await stream.collect()

        // Then
        #expect(isRunning)
        #expect(isCompleted)
        #expect(events == [.completed(error: .nonNil)])
        // No close frame can be sent on a completed task.
        await monitor.waitForFinish()
        #expect(monitor.closeCodes.read { $0 }.isEmpty)
        #expect(request.state == .cancelled)
    }

    @Test
    func suspendingWithInflightAutomaticPingDoesNotFailRequest() async throws {
        // Given
        let session = stored(Session.independent())
        // Pongs are never sent, so an automatic ping is always inflight, and only times out if its timeout elapses while
        // resumed. The timeout leaves a wide margin for suspending after the socket connects, even on a loaded machine.
        let automaticPing = WebSocketRequest.Configuration.AutomaticPing(interval: .milliseconds(1),
                                                                         timeout: .milliseconds(500),
                                                                         failureAction: .failRequest(count: 1),
                                                                         unansweredPingAction: .keepWaiting)
        let request = session.webSocketRequest(.websocketPings(count: 1000, pongDelay: 60_000),
                                               configuration: .init(automaticPing: automaticPing))
        request.resume()
        var isPingInflight = false
        for _ in 0..<2000 where !isPingInflight {
            try await Task.sleep(for: .milliseconds(1))
            isPingInflight = request.socketMutableState.read { $0.pings.values.contains(where: \.isSent) }
        }

        // When
        request.suspend()
        // Wait past the inflight ping's timeout.
        try await Task.sleep(for: .milliseconds(700))

        // Then
        #expect(isPingInflight)
        #expect(request.state == .suspended)

        await request.cancelAndWaitForFinish()
    }

    @Test
    func pingSentBeforeSuspendingDoesNotTimeOutWhileSuspended() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketEcho)
        let stream = request.streamingMessageEvents(closing: .never)
        _ = await request.sendPing()
        let resumedAt = Protected<ContinuousClock.Instant?>(nil)

        // When
        let (result, completedAt) = await withCheckedContinuation { continuation in
            request.sendPing(timeout: .milliseconds(200)) { continuation.resume(returning: ($0, ContinuousClock.now)) }
            request.suspend()
            // Stay suspended past the timeout.
            request.underlyingQueue.asyncAfter(deadline: .now() + .milliseconds(400)) {
                resumedAt.write { $0 = .now }
                request.resume()
            }
        }

        // Then
        // URLSession may lose a ping that's inflight while suspended, so it can still time out, but only once its
        // remaining timeout has elapsed after resuming.
        switch result {
        case .pong:
            break
        case .timedOut:
            let resumedAt = resumedAt.read { $0 }
            #expect(resumedAt != nil, "Timed out while suspended.")
            if let resumedAt {
                #expect(completedAt - resumedAt >= .milliseconds(150), "Timed out \(completedAt - resumedAt) after resuming.")
            }
        default:
            Issue.record("Ping completed with \(result).")
        }
        _ = stream

        await request.cancelAndWaitForFinish()
    }

    @Test
    func pausedPingTimeoutStillTimesOutAfterResuming() async {
        // Given
        let session = stored(Session.independent())
        // The server closes after the second ping, so it stays connected while the first pong is delayed.
        let request = session.webSocketRequest(.websocketPings(count: 2, pongDelay: 5000))
        let stream = request.streamingMessageEvents(closing: .never)

        // When
        let result = await withCheckedContinuation { continuation in
            request.sendPing(timeout: .milliseconds(100)) { continuation.resume(returning: $0) }
            request.suspend()
            request.resume()
        }

        // Then
        let isTimedOut = if case .timedOut = result { true } else { false }
        #expect(isTimedOut, "\(result)")
        _ = stream

        await request.cancelAndWaitForFinish()
    }

    @Test
    func addingStreamToCancelledRequestFinishesOnce() async {
        // Given
        let finishCount = Protected(0)
        let (didFinish, didFinishContinuation) = AsyncStream<Void>.makeStream()
        let monitorQueue = DispatchQueue(label: "org.alamofire.tests.finishCount")
        let monitor = ClosureEventMonitor(queue: monitorQueue)
        monitor.requestDidFinish = { _ in
            finishCount.write { $0 += 1 }
            didFinishContinuation.yield()
        }
        let session = stored(Session.independent(eventMonitors: [monitor]))
        let request = session.webSocketRequest(.websocketEcho)
        _ = await request.streamingMessageEvents(closing: .never).first { if case .connected = $0.kind { true } else { false } }
        await request.cancelAndWaitForFinish()

        // When
        let events = await request.streamingMessageEvents().collect()
        // `requestDidFinish` waits for every stream handler to finish delivering `.completed`, which can happen after
        // the stream has finished, so wait for it directly. Then let any second `requestDidFinish` arrive.
        _ = await didFinish.first { true }
        await request.underlyingQueue.pendingWork()
        await monitorQueue.pendingWork()

        // Then
        #expect(events == [.completed(error: .nonNil)])
        #expect(request.state == .cancelled)
        #expect(finishCount.read { $0 } == 1)
    }

    // MARK: - Receiving Without Handlers

    @Test
    func messagesReceivedWithoutHandlersWaitForTheNextHandler() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketCount(3))
        request.resume()

        // When
        let didPark = await request.waitForReceivingToPause()
        let events = await request.streamingMessageEvents().collect()

        // Then
        #expect(didPark)
        #expect(events == [.receivedMessage, .receivedMessage, .receivedMessage, .disconnected, .completed(error: .nil)])
    }

    @Test
    func pingsAndServerClosesAreReceivedWithoutHandlers() async {
        // Given
        let monitor = MessageCountingMonitor()
        let session = stored(Session.independent(eventMonitors: [monitor]))
        let request = session.webSocketRequest(.websocketPings(count: 1))
        request.resume()

        // When
        let ping = await request.sendPing(timeout: .seconds(2))
        let didFinish = await withTimeout { await monitor.waitForFinish() } != nil

        // Then
        let isPong = if case .pong = ping { true } else { false }
        #expect(isPong, "Ping completed with \(ping) rather than .pong.")
        #expect(didFinish)
        #expect(request.error == nil)
    }

    @Test
    func pingTimeoutsArePausedWhileAMessageIsParked() async {
        // Given
        let session = stored(Session.independent())
        // Everything is sent once the delayed connection opens, so the ping's timeout starts before the first echo is
        // parked. More messages are echoed behind it than URLSession reads ahead, or the socket buffers hold, so the pong
        // isn't read until they're received. The timeout is long enough not to elapse before parking, even under load.
        let request = session.webSocketRequest(.websocketEcho(openDelay: 50))
        request.resume()
        request.send("first", queue: .global()) { _ in }
        for _ in 0..<640 {
            request.send(.data(Data(count: 16_000)), queue: .global()) { _ in }
        }

        // When
        async let pingResult = request.sendPing(timeout: .seconds(10))
        let didPark = await request.waitForReceivingToPause()
        let isTimeoutPaused = await request.waitForPingTimeoutToPause()
        await request.cancelAndWaitForFinish()
        let result = await pingResult

        // Then
        #expect(didPark)
        #expect(isTimeoutPaused, "Ping completed with \(result).")
    }

    @Test
    func receiveReturnsAReplyToAMessageSentBeforeReceiving() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketEcho)
        request.resume()

        // When
        let sendResult: Result<Void, WebSocketRequest.SendError<Never>> = await request.send("hello")
        let reply = await request.receive()
        await request.cancelAndWaitForFinish()

        // Then
        #expect(sendResult.isSuccess)
        #expect(reply == .string("hello"))
    }

    @Test
    func consecutiveReceivesReturnEveryMessageInOrder() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketEcho)
        let messages = (0..<20).map { URLSessionWebSocketTask.Message.string("\($0)") }
        request.resume()

        // When
        for message in messages {
            request.send(message, queue: .global()) { _ in }
        }
        var received: [URLSessionWebSocketTask.Message] = []
        for _ in messages {
            if let message = await request.receive() { received.append(message) }
        }
        await request.cancelAndWaitForFinish()

        // Then
        #expect(received == messages)
    }

    @Test
    func receiveReturnsNilOnceTheRequestCompletes() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocket())

        // When
        let message = await request.receive()
        let afterCompletion = await request.receive()

        // Then
        #expect(message?.data != nil)
        #expect(afterCompletion == nil)
    }

    @Test
    func receiveDecodesValues() async throws {
        // Given
        struct Unmatched: Decodable, Sendable {
            let doesNotExist: Int
        }

        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketCount(2))

        // When
        let value = try await request.receive(TestResponse.self)
        let failure: WebSocketRequest.DecodingError?
        do throws(WebSocketRequest.DecodingError) {
            _ = try await request.receive(Unmatched.self)
            failure = nil
        } catch {
            failure = error
        }
        await request.cancelAndWaitForFinish()

        // Then
        #expect(value != nil)
        let isDecodingFailure = if case .decoding = failure { true } else { false }
        #expect(isDecodingFailure, "Receive completed with \(String(describing: failure)).")
    }

    @Test
    func cancellingReceiveLeavesTheNextMessageForLaterReceives() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketEcho)
        request.resume()

        // When
        let receiveTask = Task { await request.receive() }
        receiveTask.cancel()
        let cancelledResult = await receiveTask.value
        request.send("hello", queue: .global()) { _ in }
        let message = await request.receive()
        await request.cancelAndWaitForFinish()

        // Then
        #expect(cancelledResult == nil)
        #expect(message == .string("hello"))
    }

    @Test
    func receiveDoesNotTakeMessagesFromOtherHandlers() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketEcho)
        var messages = request.streamingMessages().makeAsyncIterator()

        // When
        request.send("hello", queue: .global()) { _ in }
        let received = await request.receive()
        let streamed = await messages.next()
        await request.cancelAndWaitForFinish()

        // Then
        #expect(received == .string("hello"))
        #expect(streamed == .string("hello"))
    }

    // MARK: - Buffered Message Limit

    @Test
    func receivingPausesWhenAHandlersBufferedMessagesReachTheHighWatermark() async throws {
        // Given
        let monitor = MessageCountingMonitor()
        let session = stored(Session.independent(eventMonitors: [monitor]))
        let handlerQueue = DispatchQueue(label: "org.alamofire.tests.handlerQueue")
        let handledMessages = Protected(0)
        let request = session.webSocketRequest(.websocketCount(100), configuration: .init(bufferLimit: .messages(high: 4)))
        // Keeps handled messages buffered, so receiving pauses once 4 are received.
        handlerQueue.suspend()

        // When
        request.streamMessages(on: handlerQueue) { _ in handledMessages.write { $0 += 1 } }
        let didPause = await request.waitForReceivingToPause()
        try await Task.sleep(for: .milliseconds(100))
        let messagesReceivedWhilePaused = monitor.receivedMessages
        handlerQueue.resume()
        await monitor.waitForFinish()

        // Then
        #expect(didPause)
        #expect(messagesReceivedWhilePaused == 4)
        #expect(handledMessages.read { $0 } == 100)
    }

    @Test
    func receivingPausesUntilStreamedMessagesAreConsumed() async throws {
        // Given
        let monitor = MessageCountingMonitor()
        let session = stored(Session.independent(eventMonitors: [monitor]))
        let request = session.webSocketRequest(.websocketCount(100), configuration: .init(bufferLimit: .messages(high: 4)))

        // When
        let messages = request.streamingMessages()
        let didPause = await request.waitForReceivingToPause()
        try await Task.sleep(for: .milliseconds(100))
        let messagesReceivedWhilePaused = monitor.receivedMessages
        let consumedMessages = await messages.collect()

        // Then
        #expect(didPause)
        #expect(messagesReceivedWhilePaused == 4)
        #expect(consumedMessages.count == 100)
    }

    @Test
    func abandonedStreamsDontKeepReceivingPaused() async {
        // Given
        let monitor = MessageCountingMonitor()
        let session = stored(Session.independent(eventMonitors: [monitor]))
        let request = session.webSocketRequest(.websocketCount(100), configuration: .init(bufferLimit: .messages(high: 4)))
        let handledMessages = Protected(0)
        request.streamMessages(on: .global()) { _ in handledMessages.write { $0 += 1 } }

        // When
        var didPause = false
        do {
            // Never consumed, so it pauses receiving until it's released.
            let abandonedMessages = request.streamingMessages(closing: .never)
            didPause = await request.waitForReceivingToPause()
            withExtendedLifetime(abandonedMessages) {}
        }
        let didFinish = await withTimeout { await monitor.waitForFinish() } != nil

        // Then
        #expect(didPause)
        #expect(didFinish)
        #expect(handledMessages.read { $0 } == 100)

        request.cancel()
    }

    @Test
    func messagesDroppedByAStreamsBufferingPolicyDontPauseReceiving() async {
        // Given
        let monitor = MessageCountingMonitor()
        let session = stored(Session.independent(eventMonitors: [monitor]))
        let request = session.webSocketRequest(.websocketCount(100), configuration: .init(bufferLimit: .messages(high: 4)))

        // When
        let messages = request.streamingMessages(bufferingPolicy: .bufferingNewest(1))
        let didFinish = await withTimeout { await monitor.waitForFinish() } != nil
        let consumedMessages = await messages.collect()

        // Then
        #expect(didFinish)
        #expect(monitor.receivedMessages == 100)
        #expect(consumedMessages.count == 1)

        request.cancel()
    }

    @Test
    func receivingPausesWhenAHandlersBufferedBytesReachTheHighWatermark() async throws {
        // Given
        let monitor = MessageCountingMonitor()
        let session = stored(Session.independent(eventMonitors: [monitor]))
        let handlerQueue = DispatchQueue(label: "org.alamofire.tests.handlerQueue")
        let request = session.webSocketRequest(.websocketEcho, configuration: .init(bufferLimit: .bytes(high: 2000)))
        request.streamMessageEvents(on: handlerQueue) { _ in }
        var isConnected = false
        for _ in 0..<2000 where !isConnected {
            try await Task.sleep(for: .milliseconds(1))
            isConnected = request.socketMutableState.read(\.isConnected)
        }

        // When
        // Keeps echoed messages buffered, so receiving pauses once 2000 bytes are received.
        handlerQueue.suspend()
        for _ in 0..<4 {
            request.send(.data(Data(count: 1000)), queue: .global()) { _ in }
        }
        let didPause = await request.waitForReceivingToPause()
        try await Task.sleep(for: .milliseconds(100))
        let messagesReceivedWhilePaused = monitor.receivedMessages
        handlerQueue.resume()
        await request.cancelAndWaitForFinish()

        // Then
        #expect(isConnected)
        #expect(didPause)
        #expect(messagesReceivedWhilePaused == 2)
    }

    @Test(arguments: [(low: Int?.none, consumedBeforeResuming: 3), (low: 1, consumedBeforeResuming: 4)])
    func receivingResumesOnceBufferedMessagesDropBelowTheLowWatermark(low: Int?, consumedBeforeResuming: Int) async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketCount(100),
                                               configuration: .init(bufferLimit: .messages(high: 4, low: low)))
        var messages = request.streamingMessages().makeAsyncIterator()
        let didPause = await request.waitForReceivingToPause()

        // When
        var pausedAfterConsuming: [Bool] = []
        for _ in 0..<consumedBeforeResuming {
            _ = await messages.next()
            pausedAfterConsuming.append(request.socketMutableState.read { $0.pausedReceiveSocket != nil })
        }
        await request.cancelAndWaitForFinish()

        // Then
        #expect(didPause)
        #expect(pausedAfterConsuming == Array(repeating: true, count: consumedBeforeResuming - 1) + [false])
    }

    @Test
    func streamsReleaseTheBufferedBytesOfConsumedMessages() async {
        // Given
        let session = stored(Session.independent())
        let request = session.webSocketRequest(.websocketCount(100), configuration: .init(bufferLimit: .bytes(high: 16)))

        // When
        let messageCount = await withTimeout { await request.streamingMessages().collect().count }

        // Then
        #expect(messageCount == 100)

        request.cancel()
    }

    @Test
    func bufferLimitsClampTheirWatermarks() {
        // Given, When
        let zero = WebSocketRequest.BufferLimit.messages(high: 0)
        let lowAboveHigh = WebSocketRequest.BufferLimit.bytes(high: 10, low: 20)
        let lowBelowOne = WebSocketRequest.BufferLimit.messages(high: 10, low: 0)
        let defaultLow = WebSocketRequest.BufferLimit.bytes(high: 1)

        // Then
        #expect(zero.high == 1)
        #expect(zero.low == 1)
        #expect(lowAboveHigh.low == 10)
        #expect(lowBelowOne.low == 1)
        #expect(defaultLow.low == 1)
    }

    @Test
    func bufferLimitsWeighMessagesByUnit() {
        // Given
        let messages = WebSocketRequest.BufferLimit.messages(high: 10)
        let bytes = WebSocketRequest.BufferLimit.bytes(high: 10)

        // When, Then
        #expect(messages.weight(of: .data(Data(count: 1000))) == 1)
        #expect(bytes.weight(of: .data(Data(count: 1000))) == 1000)
        #expect(bytes.weight(of: .string("héllo")) == 6)
        #expect(bytes.weight(of: .data(Data())) == 1)
        #expect(bytes.weight(of: .string("")) == 1)
    }

    @Test
    func pingTimeoutsArePausedWhileReceivingIsPaused() async throws {
        // Given
        let session = stored(Session.independent())
        let handlerQueue = DispatchQueue(label: "org.alamofire.tests.handlerQueue")
        let request = session.webSocketRequest(.websocketEcho, configuration: .init(bufferLimit: .messages(high: 1)))
        request.streamMessageEvents(on: handlerQueue) { _ in }
        var isConnected = false
        for _ in 0..<2000 where !isConnected {
            try await Task.sleep(for: .milliseconds(1))
            isConnected = request.socketMutableState.read(\.isConnected)
        }

        // When
        // Keeps the first echoed message buffered, so the rest, and the pong behind them, aren't received.
        handlerQueue.suspend()
        for message in ["1", "2", "3"] {
            request.send(message, queue: .global()) { _ in }
        }
        let didPause = await request.waitForReceivingToPause()
        async let pingResult = request.sendPing(timeout: .seconds(10))
        let isTimeoutPaused = await request.waitForPingTimeoutToPause()
        handlerQueue.resume()
        let result = await pingResult
        await request.cancelAndWaitForFinish()

        // Then
        #expect(isConnected)
        #expect(didPause)
        #expect(isTimeoutPaused)
        let isPong = if case .pong = result { true } else { false }
        #expect(isPong, "Ping completed with \(result).")
    }
}

/// Holds requests before their `URLSessionTask` is created until `open()` is called, so a resumed `WebSocketRequest`
/// deterministically remains unconnected.
final class ConnectionGate: RequestInterceptor, Sendable {
    private let state = Protected<(isOpen: Bool, pending: [@Sendable () -> Void])>((false, []))

    func adapt(_ urlRequest: URLRequest,
               for session: Session,
               completion: @escaping @Sendable (_ result: Result<URLRequest, any Error>) -> Void) {
        let isOpen = state.write { state in
            if !state.isOpen { state.pending.append { completion(.success(urlRequest)) } }
            return state.isOpen
        }

        if isOpen { completion(.success(urlRequest)) }
    }

    func open() {
        let pending = state.write { state in
            state.isOpen = true
            defer { state.pending = [] }
            return state.pending
        }

        pending.forEach { $0() }
    }
}

/// Observes `WebSocketRequest` events not available through `ClosureEventMonitor`.
final class WebSocketEventMonitor: EventMonitor {
    let queue: DispatchQueue
    private let didReceiveCompletedEvent: @Sendable () -> Void
    private let didFinish: @Sendable () -> Void

    init(queue: DispatchQueue,
         didReceiveCompletedEvent: @escaping @Sendable () -> Void,
         requestDidFinish: @escaping @Sendable () -> Void) {
        self.queue = queue
        self.didReceiveCompletedEvent = didReceiveCompletedEvent
        didFinish = requestDidFinish
    }

    func request<Success: Sendable, Failure: Error>(_ request: WebSocketRequest,
                                                    didReceiveEvent event: WebSocketRequest.Event<Success, Failure>) {
        if case .completed = event.kind { didReceiveCompletedEvent() }
    }

    func requestDidFinish(_ request: Request) {
        didFinish()
    }
}

@Suite
struct WebSocketMessageQueueTests {
    private let lastID = Protected<WebSocketRequest.MessageID>(0)

    private func makeMessage(_ state: WebSocketRequest.PendingMessage.State) -> WebSocketRequest.PendingMessage {
        let id = lastID.write { lastID in
            lastID += 1
            return lastID
        }
        return WebSocketRequest.PendingMessage(id: id, state: state) { _ in }
    }

    private func removeEncodedPrefix(from queue: inout WebSocketRequest.MessageQueue) -> [WebSocketRequest.MessageID] {
        var ids: [WebSocketRequest.MessageID] = []
        queue.removeEncodedPrefix { pendingMessage, _ in ids.append(pendingMessage.id) }
        return ids
    }

    @Test
    func encodedMessagesAreRemovedInOrderUntilAMessageIsEncoding() {
        // Given
        var queue = WebSocketRequest.MessageQueue()
        let messages = [makeMessage(.encoded(.string("a"))),
                        makeMessage(.encoded(.string("b"))),
                        makeMessage(.encoding),
                        makeMessage(.encoded(.string("d")))]
        messages.forEach { queue.append($0) }

        // When
        let firstIDs = removeEncodedPrefix(from: &queue)
        let didSetEncoded = queue.setEncoded(messages[2].id, .string("c"))
        let secondIDs = removeEncodedPrefix(from: &queue)
        let remaining = queue.removeAll()

        // Then
        #expect(firstIDs == [messages[0].id, messages[1].id])
        #expect(didSetEncoded)
        #expect(secondIDs == [messages[2].id, messages[3].id])
        #expect(remaining.isEmpty)
    }

    @Test
    func removedMessagesAreSkipped() {
        // Given
        var queue = WebSocketRequest.MessageQueue()
        let encoding = makeMessage(.encoding)
        let encoded = makeMessage(.encoded(.string("b")))
        queue.append(encoding)
        queue.append(encoded)

        // When
        let removed = queue.remove(encoding.id)
        let didSetEncoded = queue.setEncoded(encoding.id, .string("a"))
        let ids = removeEncodedPrefix(from: &queue)

        // Then
        #expect(removed?.id == encoding.id)
        #expect(!queue.contains(encoding.id))
        #expect(!didSetEncoded)
        #expect(ids == [encoded.id])
    }

    @Test
    func removeAllReturnsRemainingMessagesInOrder() {
        // Given
        var queue = WebSocketRequest.MessageQueue()
        let messages = [makeMessage(.encoded(.string("a"))),
                        makeMessage(.encoding),
                        makeMessage(.encoding),
                        makeMessage(.encoded(.string("d")))]
        messages.forEach { queue.append($0) }
        _ = removeEncodedPrefix(from: &queue)
        _ = queue.remove(messages[2].id)

        // When
        let remaining = queue.removeAll()
        let remainingAfterRemoval = queue.removeAll()

        // Then
        #expect(remaining.map(\.id) == [messages[1].id, messages[3].id])
        #expect(remainingAfterRemoval.isEmpty)
    }

    @Test
    func orderIsPreservedAcrossCompactions() {
        // Given
        var queue = WebSocketRequest.MessageQueue()
        let messages = (0..<3000).map { _ in makeMessage(.encoding) }
        messages.forEach { queue.append($0) }

        // When
        var ids: [WebSocketRequest.MessageID] = []
        for (index, message) in messages.enumerated() {
            _ = queue.setEncoded(message.id, .string("\(index)"))
            ids += removeEncodedPrefix(from: &queue)
            if index.isMultiple(of: 100) { queue.append(makeMessage(.encoding)) }
        }

        let remaining = queue.removeAll()

        // Then
        #expect(ids == messages.map(\.id))
        #expect(remaining.count == 30)
    }

    @Test
    func messageIDsAreNotReusedAfterReset() {
        // Given
        var state = WebSocketRequest.SocketMutableState()
        let firstID = state.nextMessageID()

        // When
        _ = state.resetReturningPendingWork()
        let secondID = state.nextMessageID()

        // Then
        #expect(secondID > firstID)
    }

    @Test
    func storageIsReleasedOnceALargeBacklogIsSent() {
        // Given
        var queue = WebSocketRequest.MessageQueue()
        (0..<5000).forEach { _ in queue.append(makeMessage(.encoded(.string("a")))) }
        let backlogCapacity = queue.orderCapacity

        // When
        let sentCount = removeEncodedPrefix(from: &queue).count

        // Then
        #expect(backlogCapacity >= 5000)
        #expect(sentCount == 5000)
        #expect(queue.orderCapacity == 0)
        #expect(queue.isEmpty)
    }

    @Test
    func storageIsKeptOnceASmallBacklogIsSent() {
        // Given
        var queue = WebSocketRequest.MessageQueue()
        (0..<100).forEach { _ in queue.append(makeMessage(.encoded(.string("a")))) }

        // When
        let sentCount = removeEncodedPrefix(from: &queue).count
        queue.append(makeMessage(.encoding))

        // Then
        #expect(sentCount == 100)
        #expect(queue.orderCapacity >= 100)
        #expect(!queue.isEmpty)
    }
}

@Suite(.storesInstances)
struct WebSocketIntegrationTests {
    @Test
    func webSocketsCanReceiveMessageEventsAfterRetry() async {
        // Given
        let session = stored(Session.independent())

        // When
        let events = await session.webSocketRequest(performing: .endpoints(.status(500), .websocket()),
                                                    interceptor: .retryPolicy)
            .streamingMessageEvents()
            .collect()

        // Then
        #expect(events == [.connected(protocol: nil),
                           .receivedMessage,
                           .disconnected(closeCode: .normalClosure, reason: nil),
                           .completed(error: .nil)])
    }

    @Test
    func webSocketRequestFiresAllEventMonitorEvents() async {
        // Given
        let session = stored(Session.independent())
        let monitor = StreamEventMonitor()
        async let _monitorEvents = monitor.stream.collect(until: "requestDidFinish(_:)")
        let streamEvents = await session.webSocketRequest(.websocket())
            .eventMonitor(monitor)
            .streamingMessageEvents()
            .collect()
        let monitorEvents = await _monitorEvents

        #expect(streamEvents == [.connected(protocol: nil),
                                 .receivedMessage,
                                 .disconnected(closeCode: .normalClosure, reason: nil),
                                 .completed(error: .nil)])
        #expect(monitorEvents == ["requestDidResume(_:)",
                                  "request(_:didCreateInitialURLRequest:)",
                                  "request(_:didCreateURLRequest:)",
                                  "request(_:didCreateTask:)",
                                  "request(_:didResumeTask:)",
                                  "request(_:didGatherMetrics:)",
                                  "request(_:didConnectWithProtocol:)",
                                  "request(_:didReceiveEvent:)",
                                  "request(_:didReceiveMessage:)",
                                  "request(_:didReceiveEvent:)",
                                  "request(_:didDisconnectWithCloseCode:reason:)",
                                  "request(_:didReceiveEvent:)",
                                  "request(_:didReceiveEvent:)",
                                  "requestDidFinish(_:)"])
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension Foundation.URLSessionWebSocketTask.Message: Swift.Equatable {
    public static func ==(lhs: URLSessionWebSocketTask.Message, rhs: URLSessionWebSocketTask.Message) -> Bool {
        switch (lhs, rhs) {
        case let (.string(left), .string(right)):
            left == right
        case let (.data(left), .data(right)):
            left == right
        default:
            false
        }
    }

    var string: String? {
        guard case let .string(string) = self else { return nil }

        return string
    }

    var data: Data? {
        guard case let .data(data) = self else { return nil }

        return data
    }
}

/// Marker protocol opting a decoded event payload into direct-equality comparisons via `TestKind.receivedMessage`.
/// Conform a type used as a `WebSocketRequest.Event`'s `Success` (e.g. with `streamDecodableEvents`) to enable
/// `TestKind<YourType>` comparisons. `URLSessionWebSocketTask.Message` intentionally does not conform: its raw
/// message payloads are compared via `TestMessage` instead, which supports wildcard/partial matching rather than
/// requiring an exact value.
@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate protocol TestKindReceivedValue: Equatable, Sendable {}

/// Opts `TestResponse` into `TestKind`'s generic same-type comparison path.
@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension TestResponse: TestKindReceivedValue {}

/// Mirrors `URLSessionWebSocketTask.Message`, supporting wildcard matching of both its case and its payload. Used
/// as `TestKind<TestMessage>` to compare against raw message events (e.g. from `streamMessageEvents`).
@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate enum TestMessage: TestKindReceivedValue {
    case data(Data?)
    case string(String?)

    /// Matches any `.data` message, regardless of its payload.
    static var data: TestMessage { .data(nil) }
    /// Matches any `.string` message, regardless of its payload.
    static var string: TestMessage { .string(nil) }

    func matches(_ message: URLSessionWebSocketTask.Message) -> Bool {
        switch (self, message) {
        case let (.data(expected), .data(actual)):
            expected == nil || expected == actual
        case let (.string(expected), .string(actual)):
            expected == nil || expected == actual
        default:
            false
        }
    }
}

/// A value which can be compared, partially or fully, against a real `WebSocketRequest.Event<Success, _>.Kind`
/// value produced while streaming events. `Success` is either `TestMessage` (for raw message events, see the
/// dedicated overloads below) or any type conforming to `TestKindReceivedValue` (for decoded events).
///
/// Every case mirrors one of `Kind`'s cases but wraps its payload (or sub-payload) in an `Optional`. A `nil`
/// payload acts as a wildcard, matching any value in that position, while a non-`nil` payload requires an exact
/// match. Each case is also available without a payload at all (as a bare `static var` shadowing the case itself),
/// which is equivalent to passing `nil` for every one of its associated values, e.g.:
///
/// ```swift
/// event.kind == .receivedMessage                       // Matches any `.receivedMessage`, regardless of payload.
/// event.kind == .receivedMessage(.data)                // Matches any `.receivedMessage(.data)`, any `Data`.
/// event.kind == .receivedMessage(.data(expectedData))  // Matches only `.receivedMessage(.data(expectedData))`.
/// event.kind == .receivedMessage(decodedValue)         // Matches only `.receivedMessage(decodedValue)`.
/// ```
@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate enum TestKind<Success: TestKindReceivedValue>: Equatable {
    case connected(protocol: String??)
    case receivedMessage(Success?)
    case decoderFailed
    case disconnected(closeCode: URLSessionWebSocketTask.CloseCode?, reason: Data??)
    /// Matches a `.completed` event. Each parameter defaults to `nil`, acting as a wildcard for that field of the
    /// real `WebSocketRequest.Completion`; passing `.present` or `.absent` requires the field to be non-`nil` or
    /// `nil`, respectively, without comparing the wrapped value itself.
    case completed(request: Presence? = nil,
                   response: Presence? = nil,
                   metrics: Presence? = nil,
                   error: Presence? = nil)

    /// Whether a field on the real `WebSocketRequest.Completion` payload is expected to be `nil` or non-`nil`.
    enum Presence: Equatable {
        case nonNil, `nil`

        init<Wrapped>(_ value: Wrapped?) { self = value == nil ? .nil : .nonNil }
    }

    /// Matches any `.connected` event, regardless of negotiated protocol.
    static var connected: TestKind { .connected(protocol: nil) }
    /// Matches any `.receivedMessage` event, regardless of message.
    static var receivedMessage: TestKind { .receivedMessage(nil) }
    /// Matches any `.disconnected` event, regardless of close code or reason.
    static var disconnected: TestKind { .disconnected(closeCode: nil, reason: nil) }
    /// Matches any `.completed` event, regardless of completion payload.
    static var completed: TestKind { .completed() }

    /// Matches every case that doesn't depend on `Success` (i.e. everything but `.receivedMessage`). Returns `nil`
    /// when both sides are `.receivedMessage`, deferring that comparison to the caller, since the strategy used to
    /// compare `Success` values differs between raw-message and decoded-value flavors of `TestKind`.
    fileprivate func matchesNonMessageFields<ActualSuccess, Failure>(
        _ kind: WebSocketRequest.Event<ActualSuccess, Failure>.Kind
    ) -> Bool? {
        switch (self, kind) {
        case let (.connected(expectedProtocol), .connected(protocol: actualProtocol)):
            expectedProtocol == nil || expectedProtocol == actualProtocol
        case (.receivedMessage, .receivedMessage):
            nil
        case (.decoderFailed, .decoderFailed):
            true
        case let (.disconnected(expectedCloseCode, expectedReason), .disconnected(closeCode: actualCloseCode, reason: actualReason)):
            (expectedCloseCode == nil || expectedCloseCode == actualCloseCode) &&
                (expectedReason == nil || expectedReason == actualReason)
        case let (.completed(expectedRequest, expectedResponse, expectedMetrics, expectedError), .completed(actualCompletion)):
            (expectedRequest == nil || expectedRequest == Presence(actualCompletion.request)) &&
                (expectedResponse == nil || expectedResponse == Presence(actualCompletion.response)) &&
                (expectedMetrics == nil || expectedMetrics == Presence(actualCompletion.metrics)) &&
                (expectedError == nil || expectedError == Presence(actualCompletion.error))
        default:
            false
        }
    }

    /// Matches a decoded event whose real `Success` payload is directly `Equatable` to `Self.Success`.
    func matches<Failure>(_ kind: WebSocketRequest.Event<Success, Failure>.Kind) -> Bool {
        if let result = matchesNonMessageFields(kind) { return result }

        guard case let .receivedMessage(expected) = self, case let .receivedMessage(actual) = kind else { return false }

        return expected == nil || expected == actual
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension TestKind where Success == TestMessage {
    /// Matches a raw message event, whose real `Success` payload (`URLSessionWebSocketTask.Message`) is compared
    /// via `TestMessage`'s wildcard/partial matching rather than direct equality.
    func matches<Failure>(_ kind: WebSocketRequest.Event<URLSessionWebSocketTask.Message, Failure>.Kind) -> Bool {
        guard case let .receivedMessage(expected) = self else { return matchesNonMessageFields(kind) ?? false }
        guard case let .receivedMessage(actual) = kind else { return false }

        return expected == nil || expected!.matches(actual)
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate func == <Failure>(lhs: WebSocketRequest.Event<URLSessionWebSocketTask.Message, Failure>.Kind, rhs: TestKind<TestMessage>) -> Bool {
    rhs.matches(lhs)
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate func == <Failure>(lhs: TestKind<TestMessage>, rhs: WebSocketRequest.Event<URLSessionWebSocketTask.Message, Failure>.Kind) -> Bool {
    lhs.matches(rhs)
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate func == <Failure>(lhs: [WebSocketRequest.Event<URLSessionWebSocketTask.Message, Failure>.Kind], rhs: [TestKind<TestMessage>]) -> Bool {
    guard lhs.count == rhs.count else { return false }

    return zip(lhs, rhs).allSatisfy { $0 == $1 }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate func == <Failure>(lhs: [TestKind<TestMessage>], rhs: [WebSocketRequest.Event<URLSessionWebSocketTask.Message, Failure>.Kind]) -> Bool {
    rhs == lhs
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate func == <Failure>(lhs: WebSocketRequest.Event<URLSessionWebSocketTask.Message, Failure>, rhs: TestKind<TestMessage>) -> Bool {
    rhs.matches(lhs.kind)
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate func == <Failure>(lhs: TestKind<TestMessage>, rhs: WebSocketRequest.Event<URLSessionWebSocketTask.Message, Failure>) -> Bool {
    lhs.matches(rhs.kind)
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate func == <Failure>(lhs: [WebSocketRequest.Event<URLSessionWebSocketTask.Message, Failure>], rhs: [TestKind<TestMessage>]) -> Bool {
    guard lhs.count == rhs.count else { return false }

    return zip(lhs, rhs).allSatisfy { $0 == $1 }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate func == <Failure>(lhs: [TestKind<TestMessage>], rhs: [WebSocketRequest.Event<URLSessionWebSocketTask.Message, Failure>]) -> Bool {
    rhs == lhs
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate func == <Success: TestKindReceivedValue, Failure>(lhs: WebSocketRequest.Event<Success, Failure>.Kind, rhs: TestKind<Success>) -> Bool {
    rhs.matches(lhs)
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate func == <Success: TestKindReceivedValue, Failure>(lhs: TestKind<Success>, rhs: WebSocketRequest.Event<Success, Failure>.Kind) -> Bool {
    lhs.matches(rhs)
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate func == <Success: TestKindReceivedValue, Failure>(lhs: [WebSocketRequest.Event<Success, Failure>.Kind], rhs: [TestKind<Success>]) -> Bool {
    guard lhs.count == rhs.count else { return false }

    return zip(lhs, rhs).allSatisfy { $0 == $1 }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate func == <Success: TestKindReceivedValue, Failure>(lhs: [TestKind<Success>], rhs: [WebSocketRequest.Event<Success, Failure>.Kind]) -> Bool {
    rhs == lhs
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate func == <Success: TestKindReceivedValue, Failure>(lhs: WebSocketRequest.Event<Success, Failure>, rhs: TestKind<Success>) -> Bool {
    rhs.matches(lhs.kind)
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate func == <Success: TestKindReceivedValue, Failure>(lhs: TestKind<Success>, rhs: WebSocketRequest.Event<Success, Failure>) -> Bool {
    lhs.matches(rhs.kind)
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate func == <Success: TestKindReceivedValue, Failure>(lhs: [WebSocketRequest.Event<Success, Failure>], rhs: [TestKind<Success>]) -> Bool {
    guard lhs.count == rhs.count else { return false }

    return zip(lhs, rhs).allSatisfy { $0 == $1 }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
fileprivate func == <Success: TestKindReceivedValue, Failure>(lhs: [TestKind<Success>], rhs: [WebSocketRequest.Event<Success, Failure>]) -> Bool {
    rhs == lhs
}

/// `EventMonitor` which records the close codes reported for closed requests and signals when requests finish.
@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
final class CloseRecordingMonitor: EventMonitor, Sendable {
    let queue = DispatchQueue(label: "org.alamofire.tests.closeRecordingMonitor")
    let closeCodes = Protected<[URLSessionWebSocketTask.CloseCode]>([])
    private let (didFinish, didFinishContinuation) = AsyncStream<Void>.makeStream()

    func request(_ request: WebSocketRequest, didCloseWithCloseCode closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        closeCodes.write { $0.append(closeCode) }
    }

    func requestDidFinish(_ request: Request) {
        didFinishContinuation.yield()
    }

    func waitForFinish() async {
        _ = await didFinish.first { true }
    }
}

/// `EventMonitor` which records the result of each ping, prefixed with "automatic" for automatic pings.
@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
final class PingRecordingMonitor: EventMonitor, Sendable {
    let queue = DispatchQueue(label: "org.alamofire.tests.pingRecordingMonitor")
    let results = Protected<[String]>([])

    func request(_ request: WebSocketRequest, didCompletePingWithResult result: WebSocketRequest.PingResult, isAutomatic: Bool) {
        let description = switch result {
        case .pong: "pong"
        case .error: "error"
        case .timedOut: "timedOut"
        case .unsent: "unsent"
        case .lost: "lost"
        }
        results.write { $0.append(isAutomatic ? "automatic \(description)" : description) }
    }
}

/// `EventMonitor` which counts received messages and signals when requests finish.
@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
final class MessageCountingMonitor: EventMonitor, Sendable {
    let queue = DispatchQueue(label: "org.alamofire.tests.messageCountingMonitor")
    private let messageCount = Protected(0)
    private let (didFinish, didFinishContinuation) = AsyncStream<Void>.makeStream()

    var receivedMessages: Int {
        messageCount.read { $0 }
    }

    func request(_ request: WebSocketRequest, didReceiveMessage message: URLSessionWebSocketTask.Message) {
        messageCount.write { $0 += 1 }
    }

    func requestDidFinish(_ request: Request) {
        didFinishContinuation.yield()
    }

    func waitForFinish() async {
        _ = await didFinish.first { true }
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension WebSocketRequest {
    /// Collects every event, calling `onConnection` once the socket connects.
    func collectEvents(onConnection: @escaping @Sendable (WebSocketRequest) -> Void) async -> [Event<URLSessionWebSocketTask.Message, Never>] {
        streamMessageEvents { [unowned self] event in
            if case .connected = event.kind { onConnection(self) }
        }

        return await streamingMessageEvents().collect()
    }

    /// Closes or cancels the request.
    func end(closing: Bool) {
        if closing { close(sending: .normalClosure) } else { cancel() }
    }

    /// Returns whether receiving paused for the buffered message limit within 2 seconds.
    func waitForReceivingToPause() async -> Bool {
        for _ in 0..<2000 {
            if socketMutableState.read({ $0.pausedReceiveSocket != nil }) { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }

        return false
    }

    /// Returns whether a pending ping's timeout was paused within 2 seconds.
    func waitForPingTimeoutToPause() async -> Bool {
        for _ in 0..<2000 {
            let isPaused = socketMutableState.read { state in
                state.pings.values.contains { if case .paused = $0.timer { true } else { false } }
            }
            if isPaused { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }

        return false
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension StreamOf.Iterator where Element == WebSocketRequest.Event<URLSessionWebSocketTask.Message, Never> {
    /// Waits for the `.connected` event, so later sends are flushed by the send path rather than by connecting.
    mutating func waitForConnection() async {
        while let event = await next() {
            if case .connected = event.kind { return }
        }
    }

    /// Returns the next received message, skipping other events, or `nil` once the stream finishes.
    mutating func nextMessage() async -> URLSessionWebSocketTask.Message? {
        while let event = await next() {
            if let message = event.message { return message }
        }

        return nil
    }
}

extension AFError {
    /// The `WebSocketRequest.PingFailure` the instance reports, if any.
    var pingFailure: WebSocketRequest.PingFailure? {
        guard case let .responseValidationFailed(.customValidationFailed(error)) = self else { return nil }

        return error as? WebSocketRequest.PingFailure
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension WebSocketRequest.SendError {
    var isLost: Bool {
        if case .lost = self { true } else { false }
    }
}
#endif
