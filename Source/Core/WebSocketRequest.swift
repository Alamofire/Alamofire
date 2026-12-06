//
//  WebSocketRequest.swift
//
//  Copyright (c) 2014-2024 Alamofire Software Foundation (http://alamofire.org/)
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

import Foundation

/// `Request` subclass which manages a WebSocket connection using `URLSessionWebSocketTask`.
@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
public final class WebSocketRequest: Request, @unchecked Sendable {
    enum IncomingEvent {
        case connected(protocol: String?)
        /// `weight` is the message's contribution to each handler's buffer level, or `0` without a `BufferLimit`.
        case receivedMessage(URLSessionWebSocketTask.Message, weight: Int)
        case disconnected(closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
        case completed(Completion)
    }

    /// Event produced by a `WebSocketRequest`, delivered to stream handlers and `EventMonitor`s. `Success` is the type
    /// of a received message once decoded, and `Failure` the type of error produced when decoding fails.
    public struct Event<Success: Sendable, Failure: Error>: Sendable {
        /// Kind of `Event` produced.
        public enum Kind: Sendable {
            /// The socket connected, with the subprotocol selected by the server, if any.
            case connected(protocol: String?)
            /// A message was received and decoded.
            case receivedMessage(Success)
            /// A message was received but decoding it failed. Decoding failures don't end the stream.
            case decoderFailed(Failure)
            /// Server disconnected or WebSocketRequest was cancelled with a specific code.
            ///
            /// - Note: This event is not received when cancelling without a code or when a error is produced.
            ///
            case disconnected(closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
            /// The instance completed, with its final `Completion`.
            ///
            /// - Note: This is always the last event delivered, after every accepted send has completed.
            ///
            case completed(Completion)

            /// Whether the event was produced by a received message.
            var isMessage: Bool {
                switch self {
                case .receivedMessage, .decoderFailed: true
                case .connected, .disconnected, .completed: false
                }
            }
        }

        /// `WebSocketRequest` which produced the event. Held weakly, so `nil` if the instance has been released.
        public weak var socket: WebSocketRequest?

        /// `Kind` of the event.
        public let kind: Kind
        /// The received message, if `kind` is `.receivedMessage`, otherwise `nil`.
        public var message: Success? {
            guard case let .receivedMessage(message) = kind else { return nil }

            return message
        }

        init(socket: WebSocketRequest, kind: Kind) {
            self.socket = socket
            self.kind = kind
        }
    }

    /// Final state of a `WebSocketRequest`, delivered with the `.completed` event.
    public struct Completion: Equatable, Sendable {
        /// Last `URLRequest` issued by the instance.
        public let request: URLRequest?
        /// Last `HTTPURLResponse` received by the instance.
        public let response: HTTPURLResponse?
        /// Last `URLSessionTaskMetrics` produced for the instance.
        public let metrics: URLSessionTaskMetrics?
        /// `AFError` produced for the instance, if any.
        public let error: AFError?
    }

    /// Configuration of a `WebSocketRequest`'s connection.
    public struct Configuration: Sendable {
        /// Configuration of the automatic pings sent to the server while the socket is connected.
        public struct AutomaticPing: Sendable {
            /// Action to take when automatic pings fail, due to an error or a timeout. A pong resets the failure count.
            public enum FailureAction: Sendable {
                /// Continue automatic pings.
                case `continue`
                /// Stop automatic pings after `count` consecutive failures.
                case stopAutomaticPing(count: Int)
                /// Fail the `WebSocketRequest` after `count` consecutive failures, cancelling its
                /// `URLSessionWebSocketTask` without sending a close frame, as the server isn't responding. The
                /// instance completes with a `PingFailure`, as
                /// `AFError.responseValidationFailed(reason: .customValidationFailed(error:))`, unless the connection
                /// fails with its own error first. The instance isn't cancelled, so a `RequestRetrier` can retry it.
                case failRequest(count: Int)
            }

            /// Action to take when a ping hasn't received a pong by the time the next ping would be sent.
            public enum UnansweredPingAction: Sendable {
                /// Keep waiting for the pong, or for the `timeout`, if any, before sending the next ping.
                ///
                /// - Note: Without a `timeout`, a pong which never arrives, e.g. on a half-open connection, stops
                ///         automatic pings without applying the `failureAction`.
                case keepWaiting
                /// Treat the ping as failed once `interval` has elapsed since it was sent, applying the
                /// `failureAction`, as if it had timed out. Pings are failed after the shorter of `interval` and
                /// `timeout`.
                case fail
            }

            /// `Duration` between receiving a pong, or a ping failing, and sending the next ping. Values below 1
            /// millisecond are treated as 1 millisecond.
            public var interval: Duration {
                didSet { interval = max(interval, .minimumAutomaticPingInterval) }
            }

            /// `Duration` to wait for each pong before the ping is considered failed, if any.
            public var timeout: Duration?
            /// `FailureAction` to take when pings fail.
            public var failureAction: FailureAction
            /// `UnansweredPingAction` to take when a ping is still awaiting its pong once `interval` has elapsed.
            public var unansweredPingAction: UnansweredPingAction

            /// Creates an instance.
            ///
            /// - Parameters:
            ///   - interval:             `Duration` between receiving a pong, or a ping failing, and sending the next
            ///                           ping. Values below 1 millisecond are treated as 1 millisecond. Defaults to
            ///                           `.seconds(25)`, which keeps the connection from appearing idle to proxies and
            ///                           load balancers without keeping a cellular radio constantly active.
            ///   - timeout:              `Duration` to wait for each pong before the ping is considered failed. Time
            ///                           spent suspended doesn't count toward the timeout. `nil` by default, which
            ///                           waits according to `unansweredPingAction`.
            ///   - failureAction:        `FailureAction` to take when pings fail. `.continue` by default.
            ///   - unansweredPingAction: `UnansweredPingAction` to take when a ping is still awaiting its pong once
            ///                           `interval` has elapsed since it was sent. `.fail` by default, so a connection
            ///                           which stops responding is detected even without a `timeout`.
            public init(interval: Duration = .seconds(25),
                        timeout: Duration? = nil,
                        failureAction: FailureAction = .continue,
                        unansweredPingAction: UnansweredPingAction = .fail) {
                self.interval = max(interval, .minimumAutomaticPingInterval)
                self.timeout = timeout
                self.failureAction = failureAction
                self.unansweredPingAction = unansweredPingAction
            }

            /// The timeout used for each automatic ping, accounting for `unansweredPingAction`.
            var effectiveTimeout: Duration? {
                switch unansweredPingAction {
                case .keepWaiting: timeout
                case .fail: timeout.map { min($0, interval) } ?? interval
                }
            }
        }

        /// `Configuration` with default values: no protocols, a maximum message size of 1 MiB, and no automatic pings.
        public static var `default`: Self { Self() }

        /// Creates a `Configuration` which requests the provided subprotocols.
        ///
        /// - Parameter protocols: Subprotocols to request, sent in the `Sec-WebSocket-Protocol` header.
        ///
        /// - Returns:             The `Configuration`.
        public static func protocols(_ protocols: [String]) -> Self {
            Self(protocols: protocols)
        }

        /// Creates a `Configuration` with the provided maximum message size.
        ///
        /// - Parameter maximumMessageSize: Maximum size, in bytes, of a received message.
        ///
        /// - Returns:                      The `Configuration`.
        public static func maximumMessageSize(_ maximumMessageSize: Int) -> Self {
            Self(maximumMessageSize: maximumMessageSize)
        }

        /// Creates a `Configuration` which sends automatic pings, using the default `AutomaticPing` values other than
        /// the interval.
        ///
        /// - Parameter pingInterval: `TimeInterval`, in seconds, between receiving a pong, or a ping failing, and
        ///                           sending the next ping.
        ///
        /// - Returns:                The `Configuration`.
        public static func pingInterval(_ pingInterval: TimeInterval) -> Self {
            Self(automaticPing: .init(interval: .seconds(pingInterval)))
        }

        /// Subprotocols requested from the server.
        public var protocols: [String]
        /// Maximum size, in bytes, of a received message, applied to the `URLSessionWebSocketTask`.
        public var maximumMessageSize: Int
        /// `AutomaticPing` used once connected. `nil` if automatic pings aren't sent.
        public var automaticPing: AutomaticPing?
        /// `BufferLimit` at which the instance stops receiving until stream handlers catch up. `nil` if receiving is
        /// never paused.
        public var bufferLimit: BufferLimit?

        /// Creates an instance.
        ///
        /// - Parameters:
        ///   - protocols:               Subprotocols to request. Empty by default.
        ///   - maximumMessageSize:      Maximum size, in bytes, of a received message. 1 MiB (`1_048_576`) by default.
        ///   - automaticPing:           `AutomaticPing` to use once connected. `nil` by default, which sends no
        ///                              automatic pings.
        ///   - bufferLimit:             `BufferLimit` at which receiving pauses until stream handlers catch up. `nil`
        ///                              by default, which never pauses receiving.
        public init(protocols: [String] = [],
                    maximumMessageSize: Int = 1_048_576,
                    automaticPing: AutomaticPing? = nil,
                    bufferLimit: BufferLimit? = nil) {
            self.protocols = protocols
            self.maximumMessageSize = maximumMessageSize
            self.automaticPing = automaticPing
            self.bufferLimit = bufferLimit
        }
    }

    /// Limit on the received messages each stream handler may have buffered, using high and low watermarks. Once any
    /// handler's buffer reaches the high watermark, the instance stops receiving, letting TCP flow control slow the
    /// server. Receiving resumes once every handler's buffer drops below the low watermark.
    ///
    /// A message is buffered from when it's received until the handler's closure returns or, for `StreamOf`s, until the
    /// stream's iterator returns it. Messages dropped by a stream's `BufferingPolicy` aren't buffered, and a stream
    /// which stops being iterated no longer counts once it's released.
    ///
    /// - Note: Pongs and close frames sent by the server after the buffered messages aren't processed while receiving is
    ///         paused, so ping timeouts are paused as well, and closes are reported once the messages before them have
    ///         been received.
    public struct BufferLimit: Sendable {
        enum Unit: Sendable {
            case messages
            case bytes
        }

        let unit: Unit
        let high: Int
        let low: Int

        private init(unit: Unit, high: Int, low: Int?) {
            self.unit = unit
            self.high = max(high, 1)
            self.low = min(max(low ?? high / 2, 1), self.high)
        }

        /// Creates a `BufferLimit` counting buffered messages.
        ///
        /// - Parameters:
        ///   - high: Number of buffered messages at which receiving pauses. Values less than `1` are treated as `1`.
        ///   - low:  Number of buffered messages below which receiving resumes, clamped to `1...high`. Half of `high` by
        ///           default.
        ///
        /// - Returns:  The `BufferLimit`.
        public static func messages(high: Int, low: Int? = nil) -> Self {
            Self(unit: .messages, high: high, low: low)
        }

        /// Creates a `BufferLimit` counting the size of buffered messages: the byte count of `.data` messages and the
        /// UTF-8 byte count of `.string` messages, with every message counting as at least one byte. Messages are
        /// counted at their received size, even when a handler decodes them into larger or smaller values.
        ///
        /// - Parameters:
        ///   - high: Number of buffered bytes at which receiving pauses. Values less than `1` are treated as `1`.
        ///   - low:  Number of buffered bytes below which receiving resumes, clamped to `1...high`. Half of `high` by
        ///           default.
        ///
        /// - Returns:  The `BufferLimit`.
        public static func bytes(high: Int, low: Int? = nil) -> Self {
            Self(unit: .bytes, high: high, low: low)
        }

        /// The amount `message` adds to a handler's buffer level. Always at least `1`, so every message is tracked.
        func weight(of message: URLSessionWebSocketTask.Message) -> Int {
            switch unit {
            case .messages:
                return 1
            case .bytes:
                let size = switch message {
                case let .data(data): data.count
                case let .string(string): string.utf8.count
                @unknown default: 1
                }
                return max(size, 1)
            }
        }
    }

    /// Releases a delivered event's share of its handler's buffer, or otherwise marks it delivered, when called.
    struct DeliveryReceipt: Sendable {
        /// Buffer weight of the delivered message, or `0` for other events.
        let weight: Int
        private let onDelivery: @Sendable (_ weight: Int) -> Void

        init(weight: Int, onDelivery: @escaping @Sendable (_ weight: Int) -> Void) {
            self.weight = weight
            self.onDelivery = onDelivery
        }

        func callAsFunction() {
            onDelivery(weight)
        }
    }

    /// Error produced when automatic pings fail with `Configuration.AutomaticPing.FailureAction.failRequest(count:)`,
    /// reported as `AFError.responseValidationFailed(reason: .customValidationFailed(error:))`.
    public struct PingFailure: Error, Equatable, Sendable {
        /// Number of consecutive automatic pings which failed.
        public let consecutiveFailures: Int
    }

    /// Result of sending a ping.
    public enum PingResult: Sendable {
        /// Pong received from the server.
        public struct Pong: Sendable {
            /// Interval between handing the ping to the socket and receiving the pong.
            ///
            /// - Note: Unlike ping timeouts, latency includes any time the instance spent suspended while the ping was
            ///         awaiting its pong, as a ping handed to the socket just before suspending isn't written until the
            ///         instance is resumed.
            public let latency: TimeInterval
        }

        /// Received a pong, with the associated `Pong`.
        case pong(Pong)
        /// Received an error.
        case error(any Error)
        /// No pong was received within the timeout provided when the ping was sent.
        case timedOut
        /// Did not send the ping, the request is not resumed, or is cancelled, finishing, or finished.
        case unsent
        /// A pending or inflight ping was lost due to the request being cancelled, closed, or finished before a pong
        /// was received, or the calling `Task` being cancelled.
        case lost
    }

    /// A ping that has been accepted, either waiting for the socket to connect or inflight.
    struct PendingPing {
        let queue: DispatchQueue
        let timeout: Duration?
        /// Whether the ping was sent by `Configuration.automaticPing`, rather than `sendPing`.
        let isAutomatic: Bool
        let handler: @Sendable (_ result: PingResult) -> Void
        /// Whether the ping has been handed to the `URLSessionWebSocketTask`.
        var isSent = false
        /// Timer for the `.timedOut` result, only set once the ping has been sent with a `timeout`.
        var timer: PingTimer?
    }

    /// The state of a sent ping's timeout, which only elapses while the instance is `.resumed`.
    enum PingTimer {
        /// Fires `item` at `deadline`.
        case running(_ item: DispatchWorkItem, deadline: DispatchTime)
        /// Paused while the instance is suspended, with `remaining` time once resumed.
        case paused(remaining: Duration)

        func cancel() {
            if case let .running(item, _) = self { item.cancel() }
        }
    }

    /// The outcome of a message send, mapped to the caller's `Result` by `PendingMessage.complete`.
    enum MessageOutcome {
        case sent(URLSessionWebSocketTask.Message)
        case failed(any Error)
        case lost
    }

    /// A message that has been accepted but not yet handed to the socket, either being encoded or waiting for the
    /// socket to connect. Once handed to the socket, only the socket's callback completes it.
    struct PendingMessage {
        enum State {
            /// The value is being encoded on `serializationQueue`.
            case encoding
            /// The value has been encoded and is waiting to be handed to the `URLSessionWebSocketTask`.
            case encoded(URLSessionWebSocketTask.Message)
        }

        let id: MessageID
        var state: State
        /// Calls the caller's completion handler and event monitor, then leaves `sendGroup`. Must only be called once.
        let complete: @Sendable (_ outcome: MessageOutcome) -> Void
    }

    /// Identifies a `PendingMessage`. Assigned in increasing order by `SocketMutableState.nextMessageID()`.
    typealias MessageID = UInt64

    struct Handler {
        let id: UUID
        /// Produces the handler's event from an `IncomingEvent` and dispatches it to the handler's queue. Called on
        /// `serializationQueue`.
        let process: @Sendable (_ event: IncomingEvent, _ receipt: DeliveryReceipt?) -> Void
        /// Releases the weight of consumed messages. Created once per handler, so receipts don't allocate per message.
        let onConsumption: @Sendable (_ weight: Int) -> Void
        /// Total weight of the messages delivered to the handler which haven't been consumed. Only counted with a
        /// `BufferLimit`.
        var bufferLevel = 0
        /// Whether the handler is removed once it's been delivered a message, so later messages are left for others.
        var receivesOneMessage = false
    }

    struct SocketMutableState {
        /// Accepted messages which haven't been handed to the socket, in send order.
        var messages = MessageQueue()
        /// Most recently assigned `MessageID`. Preserved by `resetReturningPendingWork()`, so IDs are never reused.
        var lastMessageID: MessageID = 0
        var handlers: [Handler] = []
        /// Message received while no handlers were added, held for the next handler added. Receiving is paused while
        /// it's held, so later messages wait in the connection rather than being dropped.
        var parkedMessage: URLSessionWebSocketTask.Message?
        /// Socket whose receive loop is paused because a handler reached the `BufferLimit`'s high watermark, or a message
        /// is parked.
        var pausedReceiveSocket: URLSessionWebSocketTask?
        /// Whether the current `URLSessionWebSocketTask` has connected and not yet disconnected.
        var isConnected = false
        /// Set when automatic pings fail the current `URLSessionWebSocketTask`, and reported as its error unless it
        /// fails with its own.
        var pingFailure: PingFailure?
        var automaticPingTimerItem: DispatchWorkItem?
        /// Identifies the active automatic ping chain, so stale chains (e.g. from a previous connection) stop.
        var automaticPingChainID: UUID?
        var pings: [UUID: PendingPing] = [:]
        /// Whether `close(sending:reason:)` has been called. Preserved by `resetReturningPendingWork()`.
        var isClosed = false
        /// Whether `finish()` has been called, so late task completions can't finish the request again. Preserved by
        /// `resetReturningPendingWork()`.
        var hasFinished = false
    }

    let socketMutableState = Protected(SocketMutableState())

    // Ensures all accepted sends complete before the final stream event.
    private let sendGroup = DispatchGroup()

    // Ensures the final `.completed` stream event has been delivered to every registered handler before
    // `requestDidFinish` fires, guaranteeing it's always the last event received for a `WebSocketRequest`.
    private let streamCompletionGroup = DispatchGroup()

    /// `URLRequestConvertible` used to create the instance's `URLRequest`s.
    public let convertible: any URLRequestConvertible
    /// `Configuration` used by the instance.
    public let configuration: Configuration

    init(id: UUID = UUID(),
         convertible: any URLRequestConvertible,
         configuration: Configuration,
         underlyingQueue: DispatchQueue,
         serializationQueue: DispatchQueue,
         eventMonitor: (any EventMonitor)?,
         interceptor: (any RequestInterceptor)?,
         shouldAutomaticallyResume: Bool?,
         delegate: any RequestDelegate) {
        self.convertible = convertible
        self.configuration = configuration

        super.init(id: id,
                   underlyingQueue: underlyingQueue,
                   serializationQueue: serializationQueue,
                   eventMonitor: eventMonitor,
                   interceptor: interceptor,
                   shouldAutomaticallyResume: shouldAutomaticallyResume,
                   delegate: delegate)
    }

    override func task(for request: URLRequest, using session: URLSession) -> URLSessionTask {
        let task = session.webSocketTask(with: requestingProtocols(request))
        task.maximumMessageSize = configuration.maximumMessageSize

        return task
    }

    /// cURL representation of the instance's WebSocket handshake, including any requested subprotocols.
    ///
    /// - Note: The description uses a `ws` or `wss` URL, which requires a curl with WebSocket support: 7.86 or later,
    ///         built with WebSockets enabled, which is the default from 8.11.
    ///
    /// - Returns: The cURL equivalent of the instance.
    override public func cURLDescription() -> String {
        super.cURLDescription()
    }

    override func cURLRequest(for request: URLRequest) -> URLRequest {
        var request = requestingProtocols(request)
        // curl only performs the WebSocket handshake for `ws` and `wss` URLs.
        if let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            switch components.scheme?.lowercased() {
            case "http": components.scheme = "ws"
            case "https": components.scheme = "wss"
            default: break
            }
            request.url = components.url ?? url
        }

        return request
    }

    private func requestingProtocols(_ request: URLRequest) -> URLRequest {
        guard !configuration.protocols.isEmpty else { return request }

        var request = request
        request.headers.update(.websocketProtocol(configuration.protocols.joined(separator: ", ")))
        return request
    }

    override func cleanup() {
        // Anything accepted after the drain in `finish()` but before `isFinishing` was set is completed here.
        let (messages, pings) = socketMutableState.write { $0.resetReturningPendingWork() }
        completeAsLost(messages, pings)

        super.cleanup()
    }

    override func didCreateTask(_ task: URLSessionTask) {
        // A new task hasn't connected yet, so pending messages and pings must wait for its `didConnect`.
        socketMutableState.write { socketMutableState in
            socketMutableState.isConnected = false
            socketMutableState.pingFailure = nil
        }

        super.didCreateTask(task)

        startListening()
    }

    override func didCompleteTask(_ task: URLSessionTask, with error: AFError?) {
        let (hasFinished, isClosed) = socketMutableState.read { ($0.hasFinished, $0.isClosed) }

        // A task created while `close` or `cancel` raced the request's start can complete after the request has
        // already finished. Its completion must not produce events, alter the error, or finish the request again.
        guard !hasFinished else { return }

        // A completed task is no longer connected, even if it never received a close frame (e.g. the connection was
        // dropped). Pending work waits for a retried task to connect, and the automatic ping chain for this task stops,
        // so its failing pings can't cancel the request while it's retried.
        let pingFailure = socketMutableState.write { socketMutableState in
            socketMutableState.isConnected = false
            socketMutableState.cancelAutomaticPing()
            return socketMutableState.pingFailure
        }

        super.didCompleteTask(task, with: Self.reportedError(for: error, pingFailure: pingFailure, isClosed: isClosed))
    }

    /// The error to report for a completed task, given the `PingFailure` which cancelled it, if any, and whether the
    /// instance was closed.
    static func reportedError(for error: AFError?, pingFailure: PingFailure?, isClosed: Bool) -> AFError? {
        if let pingFailure, error == nil || error.isCancellation {
            // The task was cancelled for failed pings, so report them. Any other error is the connection's own failure,
            // which takes precedence.
            .responseValidationFailed(reason: .customValidationFailed(error: pingFailure))
        } else if isClosed, error.isCancellation {
            // Closing a socket which hasn't connected yet completes its task with a cancellation error, which isn't an
            // error from the user's perspective.
            nil
        } else {
            error
        }
    }

    func didClose(sending closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        dispatchPrecondition(condition: .onQueue(underlyingQueue))

        let eventMonitor = mutableState.write { mutableState in
            // Remove a cancellation error caused by closing, keeping any other error.
            if mutableState.error.isCancellation {
                mutableState.error = nil
            }

            return mutableState.eventMonitor
        }

        eventMonitor?.request(self, didCloseWithCloseCode: closeCode, reason: reason)
    }

    /// Closes the connection by sending a close frame with `closeCode` and `reason`, then cancels the instance.
    ///
    /// - Note: The WebSocket protocol only allows certain close codes to be sent. Codes reserved for reporting a close
    ///         locally, such as `.invalid`, `.noStatusReceived`, `.abnormalClosure`, and `.tlsHandshakeFailure`, are
    ///         replaced with `.normalClosure`. `reason` is limited to 123 bytes of UTF-8, so longer reasons are
    ///         truncated to the last complete `Character` that fits. The code and reason actually sent are reported to
    ///         `EventMonitor`s.
    ///
    /// - Parameters:
    ///   - closeCode: `URLSessionWebSocketTask.CloseCode` to send.
    ///   - reason:    Reason to send, if any. `nil` by default.
    ///
    /// - Returns:   The instance.
    @discardableResult
    public func close(sending closeCode: URLSessionWebSocketTask.CloseCode, reason: String? = nil) -> Self {
        let closeCode = closeCode.isSendable ? closeCode : .normalClosure
        let reason = reason.flatMap(Self.closeReasonData)

        withBothStates { mutableState, socketMutableState in
            guard mutableState.state.canTransitionTo(.cancelled) else { return }

            socketMutableState.cancelAutomaticPing()

            mutableState.state = .cancelled

            // Ensure we have an active task. If we do, didCreateTask has been called but wouldn't have changed the task
            // state since we just transitioned to cancelled. If we don't, didCreateTask hasn't been called yet, either
            // initially or for a pending retry, so we can start the finish process and return early, as didCreateTask
            // will perform the task changes but we won't receive any task delegate callback.
            // Read the task from `mutableState` rather than the `task` property, which would lock recursively.
            guard let socket = mutableState.activeTask as? URLSessionWebSocketTask else {
                underlyingQueue.async { self.finish() }
                return
            }
            // We have a task. If it's completed, cancelling it has no effect. Either its completion hasn't been delivered
            // yet, and will finish the instance, or it has, and the pending retry decision will finish the instance.
            guard socket.state != .completed else { return }

            socketMutableState.isClosed = true
            // Resume to ensure metrics are gathered.
            socket.resume()
            socket.cancel(with: closeCode, reason: reason)
            underlyingQueue.async { self.didClose(sending: closeCode, reason: reason) }
            underlyingQueue.async { self.didCancelTask(socket) }
        }

        // State is no longer `.resumed`, so no new messages or pings can be added after this drain.
        drainPendingWork()

        return self
    }

    /// Encodes `reason` as UTF-8, truncated to the last complete `Character` within `.maximumCloseReasonLength` bytes.
    /// Returns `nil` for an empty reason.
    static func closeReasonData(_ reason: String) -> Data? {
        var data = Data()
        for character in reason {
            let characterData = Data(character.utf8)
            guard data.count + characterData.count <= .maximumCloseReasonLength else { break }

            data.append(characterData)
        }

        return data.isEmpty ? nil : data
    }

    override func finish(error: AFError? = nil) {
        let isFirstFinish = socketMutableState.write { socketMutableState in
            guard !socketMutableState.hasFinished else { return false }

            socketMutableState.hasFinished = true
            return true
        }
        // Unlike other `Request`s, `isFinishing` can't prevent a second finish, as it's reset once response
        // serialization completes, so a late task completion could otherwise run the finish process again.
        guard isFirstFinish else { return }

        super.finish(error: error)

        // `isFinishing` is now set, so no new messages or pings can be added after this drain. Any added in the window
        // before `isFinishing` is set are drained in `cleanup()`.
        drainPendingWork()
    }

    // Delay `requestDidFinish` until every registered stream handler has received the final `.completed` event,
    // guaranteeing it's the last event fired for a `WebSocketRequest`, unlike the default `Request` behavior.
    override func notifyRequestDidFinish() {
        streamCompletionGroup.notify(queue: underlyingQueue) {
            self.eventMonitor?.requestDidFinish(self)
        }
    }

    /// Suspends the instance. The timeouts of any pings awaiting a pong are paused until the instance is resumed.
    ///
    /// - Returns: The instance.
    @discardableResult
    override public func suspend() -> Self {
        super.suspend()

        pausePingTimeouts()

        return self
    }

    /// Resumes the instance, resuming the timeouts of any pings awaiting a pong.
    ///
    /// - Returns: The instance.
    @discardableResult
    override public func resume() -> Self {
        super.resume()

        resumePingTimeouts()

        return self
    }

    /// Cancels the instance without sending a close code, so no `.disconnected` event is produced. Messages which
    /// haven't been handed to the socket, and all pending or inflight pings, complete with `.lost`. Use
    /// `close(sending:reason:)` to send a close frame.
    ///
    /// - Returns: The instance.
    @discardableResult
    override public func cancel() -> Self {
        cancelAutomaticPing()

        super.cancel()

        // Drain after the state transition so no new messages or pings can be added after the drain.
        drainPendingWork()

        return self
    }

    func didConnect(protocol: String?) {
        dispatchPrecondition(condition: .onQueue(underlyingQueue))

        let connection: (eventMonitor: (any EventMonitor)?,
                         socket: URLSessionWebSocketTask?,
                         pingsToSend: [(id: UUID, timeout: Duration?)])? = withBothStates { mutableState, socketMutableState in
            // A connection reported after the instance was cancelled, closed, or started finishing is ignored, as its
            // pending work has already been drained and its stream handlers expect no further events.
            guard mutableState.state != .cancelled, mutableState.state != .finished, !mutableState.isFinishing else {
                return nil
            }

            socketMutableState.isConnected = true

            deliver(.connected(protocol: `protocol`), to: socketMutableState.handlers)

            // Send messages while holding the lock so they're handed to the socket in order, before any new sends.
            if let socket = mutableState.socket {
                sendEncodedMessages(&socketMutableState, on: socket)
            }

            return (mutableState.eventMonitor, mutableState.socket, socketMutableState.markUnsentPingsSent())
        }
        guard let (eventMonitor, socket, pingsToSend) = connection else { return }

        eventMonitor?.request(self, didConnectWithProtocol: `protocol`)

        if let socket {
            for (id, timeout) in pingsToSend {
                performPing(id, timeout: timeout, on: socket)
            }
        }

        if let automaticPing = configuration.automaticPing {
            startAutomaticPing(configuration: automaticPing)
        }
    }

    /// Starts a new automatic ping chain, replacing any existing one.
    func startAutomaticPing(configuration: Configuration.AutomaticPing) {
        let chainID = UUID()
        socketMutableState.write { socketMutableState in
            socketMutableState.cancelAutomaticPing()
            socketMutableState.automaticPingChainID = chainID
        }

        scheduleAutomaticPing(configuration: configuration, chainID: chainID, failureCount: 0)
    }

    private func scheduleAutomaticPing(configuration: Configuration.AutomaticPing, chainID: UUID, failureCount: Int) {
        withBothStates { mutableState, socketMutableState in
            // A newer chain has replaced this one, or the chain was cancelled.
            guard socketMutableState.automaticPingChainID == chainID else { return }

            // Keep the chain alive while suspended so it continues once resumed. Stop once disconnected or terminal.
            guard socketMutableState.isConnected,
                  mutableState.state.is(.resumed) || mutableState.state.is(.suspended) else {
                socketMutableState.cancelAutomaticPing()
                return
            }

            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }

                sendPing(id: UUID(),
                         timeout: configuration.effectiveTimeout,
                         respondingOn: underlyingQueue,
                         isAutomatic: true) { [weak self] response in
                    guard let self else { return }

                    switch response {
                    case .pong:
                        scheduleAutomaticPing(configuration: configuration, chainID: chainID, failureCount: 0)
                    case .error, .timedOut:
                        let failureCount = failureCount + 1
                        switch configuration.failureAction {
                        case .continue:
                            scheduleAutomaticPing(configuration: configuration, chainID: chainID, failureCount: failureCount)
                        case let .stopAutomaticPing(count):
                            if failureCount < count {
                                scheduleAutomaticPing(configuration: configuration, chainID: chainID, failureCount: failureCount)
                            }
                        case let .failRequest(count):
                            if failureCount < count {
                                scheduleAutomaticPing(configuration: configuration, chainID: chainID, failureCount: failureCount)
                            } else {
                                failForFailedAutomaticPings(chainID: chainID, consecutiveFailures: failureCount)
                            }
                        }
                    case .unsent:
                        // Suspended, so try again next interval. Otherwise the request is cancelled or finishing, which
                        // stops rescheduling.
                        scheduleAutomaticPing(configuration: configuration, chainID: chainID, failureCount: failureCount)
                    case .lost:
                        // Request is cancelled, closed, or finished.
                        break
                    }
                }
            }

            socketMutableState.automaticPingTimerItem?.cancel()
            socketMutableState.automaticPingTimerItem = item
            underlyingQueue.asyncAfter(deadline: .now() + configuration.interval.timeInterval, execute: item)
        }
    }

    /// Fails the current task due to automatic ping failures, only if the failures came from the current chain. A ping
    /// from a stopped chain, e.g. one for a task which has since completed, may fail after the request has been retried.
    private func failForFailedAutomaticPings(chainID: UUID, consecutiveFailures: Int) {
        withBothStates { mutableState, socketMutableState in
            guard socketMutableState.automaticPingChainID == chainID, let socket = mutableState.socket else { return }

            socketMutableState.pingFailure = PingFailure(consecutiveFailures: consecutiveFailures)
            // The server isn't responding, so there's no point sending a close frame.
            socket.cancel()
        }
    }

    /// Ensure all access to both states uses the same lock ordering to prevent deadlocks.
    @inline(__always)
    @discardableResult
    fileprivate func withBothStates<Out>(
        _ perform: (_ mutableState: inout WebSocketRequest.MutableState,
                    _ socketMutableState: inout WebSocketRequest.SocketMutableState) -> Out
    ) -> Out {
        mutableState.write { mutableState in
            socketMutableState.write { socketMutableState in
                perform(&mutableState, &socketMutableState)
            }
        }
    }

    func cancelAutomaticPing() {
        withBothStates { $1.cancelAutomaticPing() }
    }

    func didDisconnect(closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        dispatchPrecondition(condition: .onQueue(underlyingQueue))

        let eventMonitor = withBothStates { mutableState, socketMutableState in
            socketMutableState.isConnected = false
            socketMutableState.cancelAutomaticPing()
            deliver(.disconnected(closeCode: closeCode, reason: reason), to: socketMutableState.handlers)
            return mutableState.eventMonitor
        }

        eventMonitor?.request(self, didDisconnectWithCloseCode: closeCode, reason: reason)
    }

    /// Delivers `event` to `handlers` with a single dispatch to `serializationQueue`, where each handler processes it in
    /// turn before dispatching to its own queue. Must be called while holding the `socketMutableState` lock, so events
    /// are enqueued in the order they occur.
    private func deliver(_ event: IncomingEvent, to handlers: [Handler]) {
        guard !handlers.isEmpty else { return }

        serializationQueue.async {
            for handler in handlers {
                let receipt: DeliveryReceipt? = if case let .receivedMessage(_, weight) = event, weight > 0 {
                    DeliveryReceipt(weight: weight, onDelivery: handler.onConsumption)
                } else {
                    nil
                }
                handler.process(event, receipt)
            }
        }
    }

    /// Delivers `message` to every handler, counting its weight toward their buffer levels, then removes the handlers
    /// which only receive one message. Must be called while holding the `socketMutableState` lock.
    private func deliver(_ message: URLSessionWebSocketTask.Message,
                         weight: Int,
                         _ socketMutableState: inout SocketMutableState) {
        if weight > 0 {
            for index in socketMutableState.handlers.indices {
                socketMutableState.handlers[index].bufferLevel += weight
            }
        }
        deliver(.receivedMessage(message, weight: weight), to: socketMutableState.handlers)
        // Checked first, as `deliver` shares the array's storage, so mutating it, even without removing, copies it.
        if socketMutableState.handlers.contains(where: \.receivesOneMessage) {
            socketMutableState.handlers.removeAll(where: \.receivesOneMessage)
        }
    }

    private func startListening() {
        let socket: URLSessionWebSocketTask? = withBothStates { mutableState, socketMutableState in
            guard let socket = mutableState.socket else { return nil }

            // A previous task's paused receive loop and parked message don't carry over, but handlers still at their limit
            // pause the new one.
            let wasPaused = socketMutableState.pausedReceiveSocket != nil
            socketMutableState.pausedReceiveSocket = nil
            socketMutableState.parkedMessage = nil
            if pauseReceivingIfNeeded(on: socket, &mutableState, &socketMutableState) { return nil }

            if wasPaused, mutableState.state == .resumed {
                resumePingTimeouts(&socketMutableState)
            }

            return socket
        }

        socket.map(listen(to:))
    }

    /// Receives the next message from `socket`, re-arming only while `socket` is still the instance's current task, so a
    /// receive completing on a previous task (e.g. after a retry) doesn't start a second receive loop on the new one.
    private func listen(to socket: URLSessionWebSocketTask) {
        socket.receive { [weak self] result in
            // It doesn't seem like any relevant errors are received here, just incorrect garbage, like errors when the
            // socket disconnects.
            guard let self, case let .success(message) = result else { return }

            eventMonitor?.request(self, didReceiveMessage: message)

            let weight = configuration.bufferLimit?.weight(of: message) ?? 0
            let shouldListen = withBothStates { mutableState, socketMutableState in
                guard !socketMutableState.handlers.isEmpty else {
                    guard mutableState.socket === socket else { return false }

                    socketMutableState.parkedMessage = message
                    socketMutableState.pausedReceiveSocket = socket
                    // Pongs arrive in order with messages, so they can't be received until the parked message is delivered.
                    self.pausePingTimeouts(&socketMutableState)
                    return false
                }

                self.deliver(message, weight: weight, &socketMutableState)

                guard mutableState.socket === socket else { return false }

                return !self.pauseReceivingIfNeeded(on: socket, &mutableState, &socketMutableState)
            }

            if shouldListen {
                listen(to: socket)
            }
        }
    }

    /// Pauses receiving on `socket`, and the timeouts of sent pings, if any handler has reached the `BufferLimit`'s high
    /// watermark. Returns whether receiving is paused. Must be called while holding both locks.
    private func pauseReceivingIfNeeded(on socket: URLSessionWebSocketTask,
                                        _ mutableState: inout MutableState,
                                        _ socketMutableState: inout SocketMutableState) -> Bool {
        guard let limit = configuration.bufferLimit,
              socketMutableState.handlers.contains(where: { $0.bufferLevel >= limit.high }) else { return false }

        socketMutableState.pausedReceiveSocket = socket
        // Pongs arrive in order with messages, so they can't be received until the buffered messages are.
        pausePingTimeouts(&socketMutableState)
        return true
    }

    /// Whether every handler's buffer has dropped below the `BufferLimit`'s low watermark, so receiving can resume.
    /// Resuming at the low watermark, rather than just below the high one, avoids pausing and resuming for every message.
    private func canResumeReceiving(_ socketMutableState: SocketMutableState) -> Bool {
        guard socketMutableState.pausedReceiveSocket != nil, socketMutableState.parkedMessage == nil else { return false }
        guard let limit = configuration.bufferLimit else { return true }

        return socketMutableState.handlers.allSatisfy { $0.bufferLevel < limit.low }
    }

    private func resumeReceivingIfPossible() {
        let socket: URLSessionWebSocketTask? = withBothStates { mutableState, socketMutableState in
            guard canResumeReceiving(socketMutableState), let socket = socketMutableState.pausedReceiveSocket else {
                return nil
            }

            socketMutableState.pausedReceiveSocket = nil
            if mutableState.state == .resumed {
                resumePingTimeouts(&socketMutableState)
            }

            return mutableState.socket === socket ? socket : nil
        }

        socket.map(listen(to:))
    }

    private func didConsumeMessage(handlerID: UUID, weight: Int) {
        let mayResume = socketMutableState.write { socketMutableState in
            guard let index = socketMutableState.handlers.firstIndex(where: { $0.id == handlerID }) else { return false }

            socketMutableState.handlers[index].bufferLevel -= weight
            return canResumeReceiving(socketMutableState)
        }

        if mayResume {
            resumeReceivingIfPossible()
        }
    }

    /// Removes the handler for `id`, so it receives no further events, other than `.completed`, and its buffered
    /// messages no longer pause receiving. Returns whether the handler was still added.
    @discardableResult
    private func removeHandler(_ id: UUID) -> Bool {
        let (wasAdded, mayResume) = socketMutableState.write { socketMutableState in
            let count = socketMutableState.handlers.count
            socketMutableState.handlers.removeAll { $0.id == id }
            return (socketMutableState.handlers.count != count, canResumeReceiving(socketMutableState))
        }

        if mayResume {
            resumeReceivingIfPossible()
        }

        return wasAdded
    }

    // MARK: - Unsupported Request APIs

    /// Unavailable, as `URLSessionWebSocketTask` doesn't report download progress for received messages.
    @available(*, unavailable, message: "WebSocketRequest doesn't report download progress.")
    @preconcurrency
    @discardableResult
    override public func downloadProgress(queue: DispatchQueue = .main, closure: @escaping ProgressHandler) -> Self {
        // Still reachable through a `Request` reference, so keep the inherited behavior.
        super.downloadProgress(queue: queue, closure: closure)
    }

    /// Unavailable, as `URLSessionWebSocketTask` doesn't report upload progress for sent messages.
    @available(*, unavailable, message: "WebSocketRequest doesn't report upload progress.")
    @preconcurrency
    @discardableResult
    override public func uploadProgress(queue: DispatchQueue = .main, closure: @escaping ProgressHandler) -> Self {
        // Still reachable through a `Request` reference, so keep the inherited behavior.
        super.uploadProgress(queue: queue, closure: closure)
    }

    /// Unavailable, as `URLSession` doesn't cache WebSocket handshake responses, so the handler is never called.
    @available(*, unavailable, message: "WebSocketRequest responses aren't cached.")
    @preconcurrency
    @discardableResult
    override public func cacheResponse(using handler: any CachedResponseHandler) -> Self {
        // Still reachable through a `Request` reference, so keep the inherited behavior.
        super.cacheResponse(using: handler)
    }

    // MARK: - Sending Pings

    /// Sends a ping to the server, calling `onResponse` with the result.
    ///
    /// - If the instance isn't `.resumed`, or is finishing or finished, the ping isn't sent and `.unsent` is returned
    ///   immediately. An instance which will be automatically resumed because a stream handler has been added is
    ///   treated as `.resumed`.
    /// - If the instance is `.resumed` but the socket hasn't connected yet, the ping is held until the socket connects,
    ///   at which point it's sent. If the instance is cancelled, closed, or finishes before connecting, the ping is
    ///   `.lost`.
    ///
    /// - Parameters:
    ///   - timeout:    `Duration` to wait for a pong once the ping has been sent, after which `.timedOut` is returned.
    ///                 Time spent waiting for the socket to connect, or while the instance is suspended, doesn't count
    ///                 toward the timeout. `nil` by default, which waits indefinitely.
    ///   - queue:      `DispatchQueue` on which to call `onResponse`. `.main` by default.
    ///   - onResponse: Closure called with the `PingResult`.
    public func sendPing(timeout: Duration? = nil,
                         respondingOn queue: DispatchQueue = .main,
                         onResponse: @escaping @Sendable (PingResult) -> Void) {
        sendPing(id: UUID(), timeout: timeout, respondingOn: queue, onResponse: onResponse)
    }

    /// Sends a ping to the server, returning the result.
    ///
    /// - Note: Cancelling the calling `Task` returns `.lost` but doesn't cancel the instance.
    ///
    /// - Parameter timeout: `Duration` to wait for a pong once the ping has been sent, after which `.timedOut` is
    ///                      returned. Time spent waiting for the socket to connect, or while the instance is
    ///                      suspended, doesn't count toward the timeout. `nil` by default, which waits indefinitely.
    ///
    /// - Returns: The `PingResult`.
    public func sendPing(timeout: Duration? = nil) async -> PingResult {
        let pingID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                sendPing(id: pingID, timeout: timeout, respondingOn: .streamCompletionQueue(forRequestID: self.id)) { result in
                    continuation.resume(returning: result)
                }

                // Cancellation may have occurred before the ping was registered, so the handler would have done nothing.
                if Task.isCancelled {
                    completePing(pingID, with: .lost)
                }
            }
        } onCancel: {
            completePing(pingID, with: .lost)
        }
    }

    private func sendPing(id: UUID,
                          timeout: Duration?,
                          respondingOn queue: DispatchQueue,
                          isAutomatic: Bool = false,
                          onResponse: @escaping @Sendable (PingResult) -> Void) {
        let socket: URLSessionWebSocketTask? = withBothStates { mutableState, socketMutableState in
            guard acceptsPendingWork(mutableState) else {
                mutableState.eventMonitor?.request(self, didCompletePingWithResult: .unsent, isAutomatic: isAutomatic)
                queue.async { onResponse(.unsent) }
                return nil
            }

            var ping = PendingPing(queue: queue, timeout: timeout, isAutomatic: isAutomatic, handler: onResponse)

            // Not connected yet, hold the ping until `didConnect`.
            guard socketMutableState.isConnected, let socket = mutableState.socket else {
                socketMutableState.pings[id] = ping
                return nil
            }

            ping.isSent = true
            socketMutableState.pings[id] = ping

            return socket
        }

        if let socket {
            performPing(id, timeout: timeout, on: socket)
        }
    }

    /// Sends an already registered ping using `socket`. Must not be called while holding either lock.
    private func performPing(_ id: UUID, timeout: Duration?, on socket: URLSessionWebSocketTask) {
        if let timeout {
            withBothStates { mutableState, socketMutableState in
                // If the ping has already completed there's no entry to update.
                guard socketMutableState.pings[id] != nil else { return }

                // A ping sent while suspended, e.g. when connecting while suspended, or while receiving is paused, starts
                // with its timeout paused.
                let isPaused = arePingTimeoutsPaused(mutableState, socketMutableState)
                socketMutableState.pings[id]?.timer = isPaused
                    ? .paused(remaining: timeout)
                    : startPingTimer(id, timeout: timeout)
            }
        }

        let startTimestamp = Instant()
        // Strongly capture self so the handler is always called, even if the request is otherwise released.
        socket.sendPing { error in
            if let error {
                self.completePing(id, with: .error(error))
            } else {
                let latency = Instant() - startTimestamp
                self.completePing(id, with: .pong(.init(latency: latency)))
            }
        }
    }

    /// Removes the ping for `id` and calls its handler with `result`. Does nothing if the ping was already completed.
    private func completePing(_ id: UUID, with result: PingResult) {
        guard let ping = socketMutableState.write({ $0.pings.removeValue(forKey: id) }) else { return }

        ping.timer?.cancel()
        eventMonitor?.request(self, didCompletePingWithResult: result, isAutomatic: ping.isAutomatic)
        let handler = ping.handler
        ping.queue.async { handler(result) }
    }

    /// Starts a timer completing the ping for `id` with `.timedOut` after `timeout`. Must be called while holding both
    /// locks.
    private func startPingTimer(_ id: UUID, timeout: Duration) -> PingTimer {
        // Dispatch holds a cancelled item until its deadline, so capture weakly to avoid keeping the instance alive. Pings
        // are still always completed, as finishing the instance completes any left.
        let item = DispatchWorkItem { [weak self] in self?.pingDidTimeOut(id) }
        let deadline = DispatchTime.now() + timeout.timeInterval
        underlyingQueue.asyncAfter(deadline: deadline, execute: item)

        return .running(item, deadline: deadline)
    }

    private func pingDidTimeOut(_ id: UUID) {
        let isPaused = withBothStates { mutableState, socketMutableState in
            // Paused after the timeout elapsed but before pausing timeouts, so time out immediately once resumed.
            guard arePingTimeoutsPaused(mutableState, socketMutableState), socketMutableState.pings[id] != nil else {
                return false
            }

            socketMutableState.pings[id]?.timer = .paused(remaining: .zero)
            return true
        }

        guard !isPaused else { return }

        completePing(id, with: .timedOut)
    }

    /// Whether ping timeouts are paused, as pongs can't be received while the socket is suspended or receiving is paused.
    private func arePingTimeoutsPaused(_ mutableState: MutableState, _ socketMutableState: SocketMutableState) -> Bool {
        mutableState.state == .suspended || socketMutableState.pausedReceiveSocket != nil
    }

    private func pausePingTimeouts() {
        withBothStates { mutableState, socketMutableState in
            // Resumed again before pausing.
            guard mutableState.state == .suspended else { return }

            pausePingTimeouts(&socketMutableState)
        }
    }

    /// Pauses the timeouts of all sent pings. Must be called while holding both locks.
    private func pausePingTimeouts(_ socketMutableState: inout SocketMutableState) {
        let now = DispatchTime.now()
        for (id, ping) in socketMutableState.pings {
            guard case let .running(item, deadline) = ping.timer else { continue }

            item.cancel()
            let remaining = deadline > now ? deadline.uptimeNanoseconds - now.uptimeNanoseconds : 0
            socketMutableState.pings[id]?.timer = .paused(remaining: .nanoseconds(Int64(clamping: remaining)))
        }
    }

    private func resumePingTimeouts() {
        withBothStates { mutableState, socketMutableState in
            // Suspended again before resuming, or receiving is paused.
            guard !arePingTimeoutsPaused(mutableState, socketMutableState) else { return }

            resumePingTimeouts(&socketMutableState)
        }
    }

    /// Resumes the timeouts of all sent pings paused by `pausePingTimeouts(_:)`. Must be called while holding both locks.
    private func resumePingTimeouts(_ socketMutableState: inout SocketMutableState) {
        for (id, ping) in socketMutableState.pings {
            guard case let .paused(remaining) = ping.timer else { continue }

            socketMutableState.pings[id]?.timer = startPingTimer(id, timeout: remaining)
        }
    }

    /// Whether new messages and pings can be accepted. They're accepted while the instance is `.resumed`, or is
    /// `.initialized` but has already scheduled its automatic resume by adding a stream handler, and isn't finishing or
    /// finished. Must be called while holding the `mutableState` lock.
    private func acceptsPendingWork(_ mutableState: MutableState) -> Bool {
        guard !mutableState.isFinishing, !mutableState.responseSerializerProcessingFinished else { return false }

        if mutableState.state.is(.resumed) { return true }

        // Adding a stream handler resumes the instance asynchronously, so treat it as resumed in the meantime.
        return mutableState.state.is(.initialized)
            && !mutableState.responseSerializers.isEmpty
            && (shouldAutomaticallyResume ?? delegate?.startImmediately) == true
    }

    /// Removes all pings and any messages not yet handed to the socket, completing them with `.lost`. Messages handed
    /// to the socket are completed by its callback, as the socket still sends them before closing.
    private func drainPendingWork() {
        let (messages, pings) = socketMutableState.write { $0.removeUnsentWork() }

        completeAsLost(messages, pings)
    }

    private func completeAsLost(_ messages: [PendingMessage], _ pings: [PendingPing]) {
        for message in messages {
            message.complete(.lost)
        }

        for ping in pings {
            ping.timer?.cancel()
            eventMonitor?.request(self, didCompletePingWithResult: .lost, isAutomatic: ping.isAutomatic)
            let handler = ping.handler
            ping.queue.async { handler(.lost) }
        }
    }

    // MARK: - Sending Messages

    /// Error produced when sending a message fails. `EncoderFailure` is the type of error produced by the encoder, if
    /// any.
    public enum SendError<EncoderFailure>: Error where EncoderFailure: Error {
        /// Attempted to send while the request wasn't `.resumed`, or was finishing or finished. The associated state is
        /// the state at the time of sending. Message was dropped.
        case state(Request.State)
        /// Send failed due to the associated encoder error.
        case encoder(EncoderFailure)
        /// Send failed due to the associated `URLSessionWebSocketTask` error.
        case socket(any Error)
        /// A message was lost due to the request being cancelled, closed, or finished, or the calling `Task` being
        /// cancelled, before the message was handed to the socket. Messages handed to the socket complete with the
        /// socket's result.
        case lost

        /// The associated `Request.State` if the error is `.state`, otherwise `nil`.
        public var failedState: Request.State? {
            guard case let .state(state) = self else { return nil }

            return state
        }
    }

    /// Error produced when `EncodableWebSocketMessageEncoder` fails to encode a value.
    public enum EncodingError: Error {
        /// The `DataEncoder` failed to encode the value.
        case encoding(any Error)
        /// The encoded value couldn't be sent as a `.string` message as it isn't valid UTF-8.
        case invalidUTF8(Data)
    }

    /// Sends `data` as a binary message, throwing on failure.
    ///
    /// See `send(_:using:queue:completionHandler:)` for details on when sends are held, fail, or are lost.
    ///
    /// - Note: Cancelling the calling `Task` before the message has been handed to the socket prevents it from being
    ///         sent and throws `.lost`. Once handed to the socket, the send completes normally.
    ///
    /// - Parameter data: `Data` to send.
    ///
    /// - Throws:         `.state` if the instance couldn't accept the message, `.lost` if the message wasn't handed to
    ///                   the socket, or `.socket` if the socket failed to send it.
    public func send(_ data: Data) async throws(SendError<Never>) {
        try await send(data).get()
    }

    /// Sends `data` as a binary message, returning the result.
    ///
    /// See `send(_:using:queue:completionHandler:)` for details on when sends are held, fail, or are lost.
    ///
    /// - Note: Cancelling the calling `Task` before the message has been handed to the socket prevents it from being
    ///         sent and returns `.lost`. Once handed to the socket, the send completes normally.
    ///
    /// - Parameter data: `Data` to send.
    ///
    /// - Returns:        The `Result` of the send.
    public func send(_ data: Data) async -> Result<Void, SendError<Never>> {
        await send(.data(data))
    }

    /// Sends `data` as a binary message, calling `completionHandler` with the result.
    ///
    /// See `send(_:using:queue:completionHandler:)` for details on when sends are held, fail, or are lost.
    ///
    /// - Parameters:
    ///   - data:              `Data` to send.
    ///   - queue:             `DispatchQueue` on which to call `completionHandler`. `.main` by default.
    ///   - completionHandler: Closure called with the result of the send.
    public func send(_ data: Data,
                     queue: DispatchQueue = .main,
                     completionHandler: @escaping @Sendable (_ result: Result<Void, SendError<Never>>) -> Void) {
        send(.data(data), queue: queue, completionHandler: completionHandler)
    }

    /// Sends `string` as a text message, throwing on failure.
    ///
    /// See `send(_:using:queue:completionHandler:)` for details on when sends are held, fail, or are lost.
    ///
    /// - Note: Cancelling the calling `Task` before the message has been handed to the socket prevents it from being
    ///         sent and throws `.lost`. Once handed to the socket, the send completes normally.
    ///
    /// - Parameter string: `String` to send.
    ///
    /// - Throws:           `.state` if the instance couldn't accept the message, `.lost` if the message wasn't handed
    ///                     to the socket, or `.socket` if the socket failed to send it.
    public func send(_ string: String) async throws(SendError<Never>) {
        try await send(string).get()
    }

    /// Sends `string` as a text message, returning the result.
    ///
    /// See `send(_:using:queue:completionHandler:)` for details on when sends are held, fail, or are lost.
    ///
    /// - Note: Cancelling the calling `Task` before the message has been handed to the socket prevents it from being
    ///         sent and returns `.lost`. Once handed to the socket, the send completes normally.
    ///
    /// - Parameter string: `String` to send.
    ///
    /// - Returns:          The `Result` of the send.
    public func send(_ string: String) async -> Result<Void, SendError<Never>> {
        await send(.string(string))
    }

    /// Sends `string` as a text message, calling `completionHandler` with the result.
    ///
    /// See `send(_:using:queue:completionHandler:)` for details on when sends are held, fail, or are lost.
    ///
    /// - Parameters:
    ///   - string:            `String` to send.
    ///   - queue:             `DispatchQueue` on which to call `completionHandler`. `.main` by default.
    ///   - completionHandler: Closure called with the result of the send.
    public func send(_ string: String,
                     queue: DispatchQueue = .main,
                     completionHandler: @escaping @Sendable (_ result: Result<Void, SendError<Never>>) -> Void) {
        send(.string(string), queue: queue, completionHandler: completionHandler)
    }

    /// Sends `message`, throwing on failure.
    ///
    /// See `send(_:using:queue:completionHandler:)` for details on when sends are held, fail, or are lost.
    ///
    /// - Note: Cancelling the calling `Task` before the message has been handed to the socket prevents it from being
    ///         sent and throws `.lost`. Once handed to the socket, the send completes normally.
    ///
    /// - Parameter message: `URLSessionWebSocketTask.Message` to send.
    ///
    /// - Throws:            `.state` if the instance couldn't accept the message, `.lost` if the message wasn't handed
    ///                      to the socket, or `.socket` if the socket failed to send it.
    public func send(_ message: URLSessionWebSocketTask.Message) async throws(SendError<Never>) {
        try await send(message).get()
    }

    /// Sends `message`, returning the result.
    ///
    /// See `send(_:using:queue:completionHandler:)` for details on when sends are held, fail, or are lost.
    ///
    /// - Note: Cancelling the calling `Task` before the message has been handed to the socket prevents it from being
    ///         sent and returns `.lost`. Once handed to the socket, the send completes normally.
    ///
    /// - Parameter message: `URLSessionWebSocketTask.Message` to send.
    ///
    /// - Returns:           The `Result` of the send.
    public func send(_ message: URLSessionWebSocketTask.Message) async -> Result<Void, SendError<Never>> {
        await _send { id, queue, completionHandler in
            send(id: id, message, queue: queue, completionHandler: completionHandler)
        }
    }

    /// Sends `message`, calling `completionHandler` with the result.
    ///
    /// See `send(_:using:queue:completionHandler:)` for details on when sends are held, fail, or are lost.
    ///
    /// - Parameters:
    ///   - message:           `URLSessionWebSocketTask.Message` to send.
    ///   - queue:             `DispatchQueue` on which to call `completionHandler`. `.main` by default.
    ///   - completionHandler: Closure called with the result of the send.
    public func send(_ message: URLSessionWebSocketTask.Message,
                     queue: DispatchQueue = .main,
                     completionHandler: @escaping @Sendable (_ result: Result<Void, SendError<Never>>) -> Void) {
        send(id: nil, message, queue: queue, completionHandler: completionHandler)
    }

    /// Sends `value`, encoded using `encoder` and sent as a binary message, throwing on failure.
    ///
    /// See `send(_:using:queue:completionHandler:)` for details on when sends are held, fail, or are lost.
    ///
    /// - Note: Cancelling the calling `Task` before the message has been handed to the socket prevents it from being
    ///         sent and throws `.lost`. Once handed to the socket, the send completes normally.
    ///
    /// - Parameters:
    ///   - value:   `Encodable` value to send.
    ///   - encoder: `DataEncoder` used to encode `value`. `JSONEncoder()` by default.
    ///
    /// - Throws:    `.state` if the instance couldn't accept the value, `.encoder` if encoding it failed, `.lost` if
    ///              the message wasn't handed to the socket, or `.socket` if the socket failed to send it.
    public func send<Value: Encodable & Sendable>(_ value: Value,
                                                  using encoder: some DataEncoder = JSONEncoder()) async throws(SendError<EncodingError>) {
        try await send(value, using: encoder).get()
    }

    /// Sends `value`, encoded using `encoder` and sent as a binary message, returning the result.
    ///
    /// See `send(_:using:queue:completionHandler:)` for details on when sends are held, fail, or are lost.
    ///
    /// - Note: Cancelling the calling `Task` before the message has been handed to the socket prevents it from being
    ///         sent and returns `.lost`. Once handed to the socket, the send completes normally.
    ///
    /// - Parameters:
    ///   - value:   `Encodable` value to send.
    ///   - encoder: `DataEncoder` used to encode `value`. `JSONEncoder()` by default.
    ///
    /// - Returns:   The `Result` of the send.
    public func send<Value: Encodable & Sendable>(_ value: Value,
                                                  using encoder: some DataEncoder = JSONEncoder()) async -> Result<Void, SendError<EncodingError>> {
        await send(value, using: EncodableWebSocketMessageEncoder(encoder: encoder))
    }

    /// Sends `value`, encoded using `encoder` and sent as a binary message, calling `completionHandler` with the
    /// result.
    ///
    /// See `send(_:using:queue:completionHandler:)` for details on when sends are held, fail, or are lost.
    ///
    /// - Parameters:
    ///   - value:             `Encodable` value to send.
    ///   - encoder:           `DataEncoder` used to encode `value`. `JSONEncoder()` by default.
    ///   - queue:             `DispatchQueue` on which to call `completionHandler`. `.main` by default.
    ///   - completionHandler: Closure called with the result of the send.
    public func send<Value: Encodable & Sendable>(_ value: Value,
                                                  using encoder: some DataEncoder = JSONEncoder(),
                                                  queue: DispatchQueue = .main,
                                                  completionHandler: @escaping @Sendable (_ result: Result<Void, SendError<EncodingError>>) -> Void) {
        send(value, using: EncodableWebSocketMessageEncoder(encoder: encoder), queue: queue, completionHandler: completionHandler)
    }

    /// Sends `value`, encoded using `encoder` on the instance's `serializationQueue`, throwing on failure.
    ///
    /// See `send(_:using:queue:completionHandler:)` for details on when sends are held, fail, or are lost.
    ///
    /// - Note: Cancelling the calling `Task` before the message has been handed to the socket prevents it from being
    ///         sent and throws `.lost`. Once handed to the socket, the send completes normally.
    ///
    /// - Parameters:
    ///   - value:   Value to send.
    ///   - encoder: `WebSocketMessageEncoder` used to encode `value`.
    ///
    /// - Throws:    `.state` if the instance couldn't accept the value, `.encoder` if encoding it failed, `.lost` if
    ///              the message wasn't handed to the socket, or `.socket` if the socket failed to send it.
    public func send<Value, MessageEncoder>(_ value: Value,
                                            using encoder: MessageEncoder) async throws(SendError<MessageEncoder.Failure>)
        where MessageEncoder: WebSocketMessageEncoder, MessageEncoder.Input == Value {
        try await send(value, using: encoder).get()
    }

    /// Sends `value`, encoded using `encoder` on the instance's `serializationQueue`, returning the result.
    ///
    /// - Note: Cancelling the calling `Task` before the message has been handed to the socket prevents it from being sent
    ///         and returns `.lost`. Once handed to the socket, the send completes normally.
    ///
    /// - Parameters:
    ///   - value:   Value to send.
    ///   - encoder: `WebSocketMessageEncoder` used to encode `value`.
    ///
    /// - Returns:   The `Result` of the send.
    public func send<Value, MessageEncoder>(_ value: Value,
                                            using encoder: MessageEncoder) async -> Result<Void, SendError<MessageEncoder.Failure>>
        where MessageEncoder: WebSocketMessageEncoder, MessageEncoder.Input == Value {
        await _send { id, queue, completionHandler in
            send(id: id, value, using: encoder, queue: queue, completionHandler: completionHandler)
        }
    }

    /// Sends `value`, encoded using `encoder` on the instance's `serializationQueue`, calling `completionHandler` with
    /// the result.
    ///
    /// - If the instance isn't `.resumed`, or is finishing or finished, the message isn't encoded or sent, and `.state`
    ///   is returned. An instance which will be automatically resumed because a stream handler has been added is treated
    ///   as `.resumed`.
    /// - If the instance is `.resumed` but the socket hasn't connected yet, the message is held until the socket
    ///   connects. Messages are always handed to the socket in the order they were accepted, after earlier messages have
    ///   been encoded. If the instance is cancelled, closed, or finishes before the message is handed to the socket,
    ///   `.lost` is returned. Once handed to the socket, the send completes with the socket's result, even if the
    ///   instance is closed.
    ///
    /// - Parameters:
    ///   - value:             Value to send.
    ///   - encoder:           `WebSocketMessageEncoder` used to encode `value`.
    ///   - queue:             `DispatchQueue` on which to call `completionHandler`. `.main` by default.
    ///   - completionHandler: Closure called with the result of the send.
    public func send<Value, MessageEncoder>(_ value: Value,
                                            using encoder: MessageEncoder,
                                            queue: DispatchQueue = .main,
                                            completionHandler: @escaping @Sendable (_ result: Result<Void, SendError<MessageEncoder.Failure>>) -> Void)
        where MessageEncoder: WebSocketMessageEncoder, MessageEncoder.Input == Value {
        send(id: nil, value, using: encoder, queue: queue, completionHandler: completionHandler)
    }

    /// Starts a send using `send`, returning its result. Cancelling the calling `Task` loses the message if it hasn't
    /// been handed to the socket yet.
    private func _send<Failure: Error>(
        _ send: (_ id: MessageID,
                 _ queue: DispatchQueue?,
                 _ completionHandler: @escaping @Sendable (_ result: Result<Void, SendError<Failure>>) -> Void) -> Void
    ) async -> Result<Void, SendError<Failure>> {
        // Assigned before sending, unlike completion handler sends, so cancellation can find the message.
        let messageID = socketMutableState.write { $0.nextMessageID() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Resume directly from wherever the send completes, rather than hopping to a queue first.
                send(messageID, nil) { result in
                    continuation.resume(returning: result)
                }

                // Cancellation may have occurred before the message was registered, so the handler would have done nothing.
                if Task.isCancelled {
                    cancelUnsentMessage(messageID)
                }
            }
        } onCancel: {
            cancelUnsentMessage(messageID)
        }
    }

    /// Sends `message` using `id`, or a new `MessageID` assigned when the message is accepted if `nil`.
    private func send(id: MessageID?,
                      _ message: URLSessionWebSocketTask.Message,
                      queue: DispatchQueue?,
                      completionHandler: @escaping @Sendable (_ result: Result<Void, SendError<Never>>) -> Void) {
        let complete = makeCompletion(value: message, queue: queue, completionHandler: completionHandler)
        if case let .rejected(state) = accept(id: id, state: .encoded(message), complete: complete) {
            reject(state, value: message, queue: queue, completionHandler: completionHandler)
        }
    }

    /// Sends `value` using `id`, or a new `MessageID` assigned when the message is accepted if `nil`.
    private func send<Value, MessageEncoder>(id: MessageID?,
                                             _ value: Value,
                                             using encoder: MessageEncoder,
                                             queue: DispatchQueue?,
                                             completionHandler: @escaping @Sendable (_ result: Result<Void, SendError<MessageEncoder.Failure>>) -> Void)
        where MessageEncoder: WebSocketMessageEncoder, MessageEncoder.Input == Value {
        let complete = makeCompletion(value: value, queue: queue, completionHandler: completionHandler)
        let messageID: MessageID
        switch accept(id: id, state: .encoding, complete: complete) {
        case let .accepted(acceptedID):
            messageID = acceptedID
        case let .rejected(state):
            reject(state, value: value, queue: queue, completionHandler: completionHandler)
            return
        }

        serializationQueue.async { [self] in
            // Skip encoding a message which was lost while waiting to be encoded.
            guard socketMutableState.read({ $0.messages.contains(messageID) }) else { return }

            do throws(MessageEncoder.Failure) {
                try didEncodeMessage(messageID, encoder.encode(value))
            } catch {
                // A message lost during encoding has already been completed.
                guard removeUnsentMessage(messageID) != nil else { return }

                completeSend(.failure(.encoder(error)), value: value, queue: queue, completionHandler: completionHandler)
            }
        }
    }

    /// Makes a `PendingMessage`'s `complete` closure. Made before taking the locks, so it isn't allocated while holding
    /// them.
    private func makeCompletion<Value: Sendable, Failure: Error>(
        value: Value,
        queue: DispatchQueue?,
        completionHandler: @escaping @Sendable (_ result: Result<Void, SendError<Failure>>) -> Void
    ) -> @Sendable (_ outcome: MessageOutcome) -> Void {
        { [self] outcome in
            switch outcome {
            case let .sent(message):
                eventMonitor?.request(self, didSendMessage: message)
                completeSend(.success(()), value: value, queue: queue, completionHandler: completionHandler)
            case let .failed(error):
                completeSend(.failure(.socket(error)), value: value, queue: queue, completionHandler: completionHandler)
            case .lost:
                completeSend(.failure(.lost), value: value, queue: queue, completionHandler: completionHandler)
            }
        }
    }

    private enum Acceptance {
        case accepted(MessageID)
        case rejected(Request.State)
    }

    /// Adds a message to the messages to send, using `id`, or a new `MessageID` if `nil`. Returns the message's ID, or
    /// the state which prevented it from being added.
    private func accept(id: MessageID?,
                        state: PendingMessage.State,
                        complete: @escaping @Sendable (_ outcome: MessageOutcome) -> Void) -> Acceptance {
        withBothStates { mutableState, socketMutableState in
            guard acceptsPendingWork(mutableState) else {
                return .rejected(mutableState.state.is(.resumed) ? .finished : mutableState.state)
            }

            let id = id ?? socketMutableState.nextMessageID()
            sendGroup.enter()
            socketMutableState.messages.append(PendingMessage(id: id, state: state, complete: complete))

            if socketMutableState.isConnected, let socket = mutableState.socket {
                sendEncodedMessages(&socketMutableState, on: socket)
            }

            return .accepted(id)
        }
    }

    private func reject<Value: Sendable, Failure: Error>(_ state: Request.State,
                                                         value: Value,
                                                         queue: DispatchQueue?,
                                                         completionHandler: @escaping @Sendable (_ result: Result<Void, SendError<Failure>>) -> Void) {
        let error = SendError<Failure>.state(state)
        eventMonitor?.request(self, didFailToSendMessage: value, dueToError: error)
        guard let queue else { completionHandler(.failure(error)); return }

        queue.async { completionHandler(.failure(error)) }
    }

    /// Reports a failed send of an accepted message to the event monitor, then calls `completionHandler` on `queue`, or
    /// immediately if `queue` is `nil`.
    private func completeSend<Value: Sendable, Failure: Error>(_ result: Result<Void, SendError<Failure>>,
                                                               value: Value,
                                                               queue: DispatchQueue?,
                                                               completionHandler: @escaping @Sendable (_ result: Result<Void, SendError<Failure>>) -> Void) {
        if case let .failure(error) = result {
            eventMonitor?.request(self, didFailToSendMessage: value, dueToError: error)
        }

        // Leave in the same work item as the handler, after it has run, so it's always called before the final
        // `.completed` event, even on concurrent queues.
        guard let queue else {
            completionHandler(result)
            sendGroup.leave()
            return
        }

        queue.async {
            completionHandler(result)
            self.sendGroup.leave()
        }
    }

    private func didEncodeMessage(_ id: MessageID, _ message: URLSessionWebSocketTask.Message) {
        withBothStates { mutableState, socketMutableState in
            // The message may have been lost while being encoded.
            guard socketMutableState.messages.setEncoded(id, message),
                  let socket = sendableSocket(mutableState, socketMutableState) else { return }

            sendEncodedMessages(&socketMutableState, on: socket)
        }
    }

    /// The connected socket, if messages can still be handed to it. Once the instance is cancelled, closed, or finishing,
    /// unsent messages are left for the drain to complete as `.lost`, even if the drain hasn't run yet. Must be called
    /// while holding both locks.
    private func sendableSocket(_ mutableState: MutableState,
                                _ socketMutableState: SocketMutableState) -> URLSessionWebSocketTask? {
        guard socketMutableState.isConnected,
              !mutableState.isFinishing,
              mutableState.state == .resumed || mutableState.state == .suspended else { return nil }

        return mutableState.socket
    }

    /// Hands unsent messages to `socket` in the order they were accepted, stopping at the first message still being
    /// encoded. Must be called while holding both locks, so messages are handed to the socket in order.
    private func sendEncodedMessages(_ socketMutableState: inout SocketMutableState, on socket: URLSessionWebSocketTask) {
        socketMutableState.messages.removeEncodedPrefix { pendingMessage, message in
            performSend(pendingMessage.complete, message, on: socket)
        }
    }

    /// Hands `message` to `socket`, which then owns its completion. Safe to call while holding the locks, as `socket`
    /// calls back asynchronously. The callback strongly captures `complete`, and so `self`, so it's always called.
    private func performSend(_ complete: @escaping @Sendable (_ outcome: MessageOutcome) -> Void,
                             _ message: URLSessionWebSocketTask.Message,
                             on socket: URLSessionWebSocketTask) {
        socket.send(message) { error in
            complete(error.map { .failed($0) } ?? .sent(message))
        }
    }

    /// Removes the message for `id` and completes it with `.lost`, only if it hasn't been handed to the socket yet.
    private func cancelUnsentMessage(_ id: MessageID) {
        removeUnsentMessage(id)?.complete(.lost)
    }

    /// Removes and returns the message for `id`, only if it hasn't been handed to the socket yet, then sends any encoded
    /// messages which were waiting behind it.
    private func removeUnsentMessage(_ id: MessageID) -> PendingMessage? {
        withBothStates { mutableState, socketMutableState in
            guard let pendingMessage = socketMutableState.messages.remove(id) else { return nil }

            if let socket = sendableSocket(mutableState, socketMutableState) {
                sendEncodedMessages(&socketMutableState, on: socket)
            }

            return pendingMessage
        }
    }

    // MARK: - Receiving

    /// Error produced when `DecodableWebSocketMessageDecoder` fails to decode a message.
    public enum DecodingError: Error {
        /// The `DataDecoder` failed to decode the message.
        case decoding(any Error)
        /// The message was of an unknown type.
        case unknownMessage(description: String)
    }

    /// Adds a handler which receives `Event`s for messages decoded using `serializer`. Messages are decoded on the
    /// instance's `serializationQueue`, and decoding failures are delivered as `.decoderFailed` events without ending
    /// the stream.
    ///
    /// Adding a handler may automatically resume the instance, depending on `shouldAutomaticallyResume` and the
    /// `Session`'s `startRequestsImmediately`.
    ///
    /// The final `.completed` event is always the last event delivered, after every accepted send has completed. A
    /// handler added after the instance has finished only receives `.completed`.
    ///
    /// - Parameters:
    ///   - serializer: `WebSocketMessageDecoder` used to decode received messages.
    ///   - queue:      `DispatchQueue` on which `handler` is called. `.main` by default.
    ///   - handler:    Closure called with each `Event`.
    ///
    /// - Returns:      The instance.
    @discardableResult
    public func streamSerializer<Serializer>(
        _ serializer: Serializer,
        on queue: DispatchQueue = .main,
        handler: @escaping @Sendable (_ event: Event<Serializer.Output, Serializer.Failure>) -> Void
    ) -> Self where Serializer: WebSocketMessageDecoder {
        streamSerializer(serializer, on: queue, handlerID: UUID()) { event, receipt in
            handler(event)
            receipt?()
        }
    }

    /// Adds a handler which receives `Event`s for messages decoded using `serializer`, along with a `DeliveryReceipt`
    /// which `handler` must call, when non-`nil`, once the event has been consumed.
    @discardableResult
    func streamSerializer<Serializer>(
        _ serializer: Serializer,
        on queue: DispatchQueue,
        handlerID: UUID,
        receivingOneMessage: Bool = false,
        handler: @escaping @Sendable (_ event: Event<Serializer.Output, Serializer.Failure>,
                                      _ receipt: DeliveryReceipt?) -> Void
    ) -> Self where Serializer: WebSocketMessageDecoder {
        forIncomingEvent(handlerID: handlerID, receivingOneMessage: receivingOneMessage) { [self] incomingEvent, receipt in
            let event: Event<Serializer.Output, Serializer.Failure>
            switch incomingEvent {
            case let .connected(`protocol`):
                event = .init(socket: self, kind: .connected(protocol: `protocol`))
            case let .receivedMessage(message, _):
                do throws(Serializer.Failure) {
                    let serializedMessage = try serializer.decode(message)
                    event = .init(socket: self, kind: .receivedMessage(serializedMessage))
                } catch {
                    event = .init(socket: self, kind: .decoderFailed(error))
                }
            case let .disconnected(closeCode, reason):
                event = .init(socket: self, kind: .disconnected(closeCode: closeCode, reason: reason))
            case let .completed(completion):
                event = .init(socket: self, kind: .completed(completion))
            }

            eventMonitor?.request(self, didReceiveEvent: event)

            queue.async { handler(event, receipt) }
        }
    }

    /// Adds a handler which receives `Event`s for messages decoded as `Decodable` values using `decoder`. See
    /// `streamSerializer(_:on:handler:)` for details.
    ///
    /// - Parameters:
    ///   - type:    `Decodable` type to decode from received messages. Inferred from `handler` by default.
    ///   - decoder: `DataDecoder` used to decode messages. `JSONDecoder()` by default.
    ///   - queue:   `DispatchQueue` on which `handler` is called. `.main` by default.
    ///   - handler: Closure called with each `Event`.
    ///
    /// - Returns:   The instance.
    @discardableResult
    public func streamDecodableEvents<Value>(
        _ type: Value.Type = Value.self,
        using decoder: some DataDecoder = JSONDecoder(),
        on queue: DispatchQueue = .main,
        handler: @escaping @Sendable (_ event: Event<Value, DecodingError>) -> Void
    ) -> Self where Value: Decodable & Sendable {
        streamSerializer(DecodableWebSocketMessageDecoder<Value, _>(decoder: decoder), on: queue, handler: handler)
    }

    /// Adds a handler which receives `Decodable` values decoded from received messages using `decoder`. Messages which
    /// fail to decode are dropped. Use `streamDecodableEvents(_:using:on:handler:)` to receive decoding failures and
    /// other events.
    ///
    /// - Parameters:
    ///   - type:    `Decodable` type to decode from received messages. Inferred from `handler` by default.
    ///   - decoder: `DataDecoder` used to decode messages. `JSONDecoder()` by default.
    ///   - queue:   `DispatchQueue` on which `handler` is called. `.main` by default.
    ///   - handler: Closure called with each decoded value.
    ///
    /// - Returns:   The instance.
    @discardableResult
    public func streamDecodable<Value>(
        _ type: Value.Type = Value.self,
        using decoder: some DataDecoder = JSONDecoder(),
        on queue: DispatchQueue = .main,
        handler: @escaping @Sendable (_ value: Value) -> Void
    ) -> Self where Value: Decodable & Sendable {
        streamDecodableEvents(Value.self, using: decoder, on: queue) { event in
            event.message.map(handler)
        }
    }

    /// Adds a handler which receives `Event`s for received `URLSessionWebSocketTask.Message`s, without decoding them.
    /// See `streamSerializer(_:on:handler:)` for details.
    ///
    /// - Parameters:
    ///   - queue:   `DispatchQueue` on which `handler` is called. `.main` by default.
    ///   - handler: Closure called with each `Event`.
    ///
    /// - Returns:   The instance.
    @discardableResult
    public func streamMessageEvents(
        on queue: DispatchQueue = .main,
        handler: @escaping @Sendable (_ event: Event<URLSessionWebSocketTask.Message, Never>) -> Void
    ) -> Self {
        streamMessageEvents(on: queue, handlerID: UUID()) { event, receipt in
            handler(event)
            receipt?()
        }
    }

    /// Adds a handler which receives `Event`s for received messages, along with a `DeliveryReceipt` which `handler`
    /// must call, when non-`nil`, once the event has been consumed.
    @discardableResult
    func streamMessageEvents(
        on queue: DispatchQueue,
        handlerID: UUID,
        handler: @escaping @Sendable (_ event: Event<URLSessionWebSocketTask.Message, Never>,
                                      _ receipt: DeliveryReceipt?) -> Void
    ) -> Self {
        forIncomingEvent(handlerID: handlerID) { [self] incomingEvent, receipt in
            let event: Event<URLSessionWebSocketTask.Message, Never> = switch incomingEvent {
            case let .connected(`protocol`):
                .init(socket: self, kind: .connected(protocol: `protocol`))
            case let .receivedMessage(message, _):
                .init(socket: self, kind: .receivedMessage(message))
            case let .disconnected(closeCode, reason):
                .init(socket: self, kind: .disconnected(closeCode: closeCode, reason: reason))
            case let .completed(completion):
                .init(socket: self, kind: .completed(completion))
            }

            eventMonitor?.request(self, didReceiveEvent: event)

            queue.async { handler(event, receipt) }
        }
    }

    /// Adds a handler which receives each `URLSessionWebSocketTask.Message` received, without decoding it. Use
    /// `streamMessageEvents(on:handler:)` to receive other events.
    ///
    /// - Parameters:
    ///   - queue:   `DispatchQueue` on which `handler` is called. `.main` by default.
    ///   - handler: Closure called with each message.
    ///
    /// - Returns:   The instance.
    @discardableResult
    public func streamMessages(
        on queue: DispatchQueue = .main,
        handler: @escaping @Sendable (_ message: URLSessionWebSocketTask.Message) -> Void
    ) -> Self {
        streamMessageEvents(on: queue) { event in
            event.message.map(handler)
        }
    }

    /// Registers `handler` to receive all `IncomingEvent`s on `serializationQueue`. A message parked while no handlers
    /// were added is delivered to it first.
    ///
    /// `handler` must call the provided `DeliveryReceipt`, when non-`nil`, once the event has been delivered to the
    /// user's handler. It's provided with the final `.completed` event, delaying `requestDidFinish` until called, and
    /// with `.receivedMessage` events when there's a `BufferLimit`, keeping the message buffered until called.
    ///
    /// When `receivingOneMessage` is `true`, the handler is removed once it's delivered a message, though it still
    /// receives `.completed`.
    func forIncomingEvent(
        handlerID: UUID = UUID(),
        receivingOneMessage: Bool = false,
        handler: @escaping @Sendable (_ event: IncomingEvent, _ receipt: DeliveryReceipt?) -> Void
    ) -> Self {
        // Entered here and left only once the final `.completed` event has been delivered to this handler, so
        // `notifyRequestDidFinish()` can delay `requestDidFinish` until every registered handler has received it. Entered
        // before checking whether the request has finished, so a request finishing concurrently still waits for it.
        streamCompletionGroup.enter()

        // A finished request won't produce any more events, so new handlers only receive `.completed`. Adding a response
        // serializer would transition the request from `.finished` back to `.resumed` while the serializer runs.
        let isFinished = mutableState.read { $0.state == .finished && $0.responseSerializerProcessingFinished }
        guard !isFinished else {
            let completion = Completion(request: request, response: response, metrics: metrics, error: error)
            serializationQueue.async { handler(.completed(completion), self.completionReceipt()) }

            return self
        }

        let didDeliverParkedMessage = socketMutableState.write { socketMutableState in
            socketMutableState.handlers.append(Handler(id: handlerID,
                                                       process: handler,
                                                       onConsumption: { [self] weight in
                                                           didConsumeMessage(handlerID: handlerID, weight: weight)
                                                       },
                                                       receivesOneMessage: receivingOneMessage))

            guard let message = socketMutableState.parkedMessage else { return false }

            socketMutableState.parkedMessage = nil
            deliver(message, weight: configuration.bufferLimit?.weight(of: message) ?? 0, &socketMutableState)
            return true
        }

        if didDeliverParkedMessage {
            resumeReceivingIfPossible()
        }

        appendResponseSerializer {
            self.responseSerializerDidComplete { [self] in
                let request = request
                let response = response
                let metrics = metrics
                let error = error
                sendGroup.notify(queue: serializationQueue) {
                    let completion = Completion(request: request, response: response, metrics: metrics, error: error)
                    handler(.completed(completion), self.completionReceipt())
                }
            }
        }

        return self
    }

    private func completionReceipt() -> DeliveryReceipt {
        DeliveryReceipt(weight: 0) { _ in self.streamCompletionGroup.leave() }
    }
}

// MARK: - Concurrency

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension WebSocketRequest {
    /// `StreamOf` of `WebSocketRequest.Event`s.
    public typealias EventStreamOf<Success, Failure: Error> = StreamOf<WebSocketRequest.Event<Success, Failure>>

    /// Whether a `WebSocketRequest` is closed when observation of one of its streams stops before the instance
    /// completes, for instance by `break`ing out of a loop, using `first(where:)` or cancelling the enclosing `Task`.
    /// The instance is closed with `.goingAway`, so the server receives a close frame. Streams always stop receiving
    /// events once their observation stops.
    public struct StreamClosingBehavior: Sendable {
        enum Kind {
            case immediately, afterLastObserver, never
        }

        let kind: Kind

        /// Closes the instance as soon as observation of the stream stops, ending it for every other stream and
        /// handler.
        public static let immediately = StreamClosingBehavior(kind: .immediately)
        /// Closes the instance once observation of the stream stops and no other streams or handlers remain.
        /// Handlers added using closures, like `streamMessages(on:handler:)`, remain until the instance completes, so
        /// while one is added, the instance isn't closed.
        public static let afterLastObserver = StreamClosingBehavior(kind: .afterLastObserver)
        /// Leaves the instance open, so it must be closed using `close(sending:reason:)` or `cancel()`.
        public static let never = StreamClosingBehavior(kind: .never)
    }

    /// Creates a stream of `Event`s for received `URLSessionWebSocketTask.Message`s from the underlying
    /// `WebSocketRequest`. The stream finishes after the `.completed` event.
    ///
    /// - Parameters:
    ///   - closingBehavior:           `StreamClosingBehavior` determining whether the underlying `WebSocketRequest` is
    ///                                closed when observation of the stream stops before the instance completes.
    ///                                `.immediately` by default.
    ///   - bufferingPolicy:           `BufferingPolicy` that determines the stream's buffering behavior. `.unbounded`
    ///                                by default.
    ///
    /// - Returns:                     The `EventStreamOf`.
    public func streamingMessageEvents(
        closing closingBehavior: StreamClosingBehavior = .immediately,
        bufferingPolicy: EventStreamOf<URLSessionWebSocketTask.Message, Never>.BufferingPolicy = .unbounded
    ) -> EventStreamOf<URLSessionWebSocketTask.Message, Never> {
        createStream(closing: closingBehavior,
                     bufferingPolicy: bufferingPolicy,
                     transform: { $0 }) { [self] handlerID, onEvent in
            streamMessageEvents(on: .streamCompletionQueue(forRequestID: id), handlerID: handlerID, handler: onEvent)
        }
    }

    /// Creates a stream of the `URLSessionWebSocketTask.Message`s received by the underlying `WebSocketRequest`. The
    /// stream finishes when the instance completes.
    ///
    /// - Parameters:
    ///   - closingBehavior:           `StreamClosingBehavior` determining whether the underlying `WebSocketRequest` is
    ///                                closed when observation of the stream stops before the instance completes.
    ///                                `.immediately` by default.
    ///   - bufferingPolicy:           `BufferingPolicy` that determines the stream's buffering behavior. `.unbounded`
    ///                                by default.
    ///
    /// - Returns:                     The `StreamOf` of messages.
    public func streamingMessages(
        closing closingBehavior: StreamClosingBehavior = .immediately,
        bufferingPolicy: StreamOf<URLSessionWebSocketTask.Message>.BufferingPolicy = .unbounded
    ) -> StreamOf<URLSessionWebSocketTask.Message> {
        createStream(closing: closingBehavior,
                     bufferingPolicy: bufferingPolicy,
                     transform: { $0.message }) { [self] handlerID, onEvent in
            streamMessageEvents(on: .streamCompletionQueue(forRequestID: id), handlerID: handlerID, handler: onEvent)
        }
    }

    /// Creates a stream of `Event`s for messages decoded as `Decodable` values using `decoder` from the underlying
    /// `WebSocketRequest`. Decoding failures are delivered as `.decoderFailed` events. The stream finishes after the
    /// `.completed` event.
    ///
    /// - Parameters:
    ///   - type:                      `Decodable` type to decode from received messages. Inferred by default.
    ///   - closingBehavior:           `StreamClosingBehavior` determining whether the underlying `WebSocketRequest` is
    ///                                closed when observation of the stream stops before the instance completes.
    ///                                `.immediately` by default.
    ///   - decoder:                   `DataDecoder` used to decode messages. `JSONDecoder()` by default.
    ///   - bufferingPolicy:           `BufferingPolicy` that determines the stream's buffering behavior. `.unbounded`
    ///                                by default.
    ///
    /// - Returns:                     The `EventStreamOf`.
    public func streamingDecodableEvents<Value: Decodable & Sendable>(
        _ type: Value.Type = Value.self,
        closing closingBehavior: StreamClosingBehavior = .immediately,
        using decoder: some DataDecoder = JSONDecoder(),
        bufferingPolicy: EventStreamOf<Value, DecodingError>.BufferingPolicy = .unbounded
    ) -> EventStreamOf<Value, DecodingError> {
        createStream(closing: closingBehavior,
                     bufferingPolicy: bufferingPolicy,
                     transform: \.self) { [self] handlerID, onEvent in
            streamSerializer(DecodableWebSocketMessageDecoder<Value, _>(decoder: decoder),
                             on: .streamCompletionQueue(forRequestID: id),
                             handlerID: handlerID,
                             handler: onEvent)
        }
    }

    /// Creates a stream of `Decodable` values decoded from the messages received by the underlying `WebSocketRequest`
    /// using `decoder`. Messages which fail to decode are dropped. The stream finishes when the instance completes.
    ///
    /// - Parameters:
    ///   - type:                      `Decodable` type to decode from received messages. Inferred by default.
    ///   - closingBehavior:           `StreamClosingBehavior` determining whether the underlying `WebSocketRequest` is
    ///                                closed when observation of the stream stops before the instance completes.
    ///                                `.immediately` by default.
    ///   - decoder:                   `DataDecoder` used to decode messages. `JSONDecoder()` by default.
    ///   - bufferingPolicy:           `BufferingPolicy` that determines the stream's buffering behavior. `.unbounded`
    ///                                by default.
    ///
    /// - Returns:                     The `StreamOf` of values.
    public func streamingDecodable<Value: Decodable & Sendable>(
        _ type: Value.Type = Value.self,
        closing closingBehavior: StreamClosingBehavior = .immediately,
        using decoder: some DataDecoder = JSONDecoder(),
        bufferingPolicy: StreamOf<Value>.BufferingPolicy = .unbounded
    ) -> StreamOf<Value> {
        createStream(closing: closingBehavior,
                     bufferingPolicy: bufferingPolicy,
                     transform: { $0.message }) { [self] handlerID, onEvent in
            streamSerializer(DecodableWebSocketMessageDecoder<Value, _>(decoder: decoder),
                             on: .streamCompletionQueue(forRequestID: id),
                             handlerID: handlerID,
                             handler: onEvent)
        }
    }

    /// Receives the next message, without decoding it. A message received while no handlers were added is returned
    /// first, so a reply to a message sent before calling this method isn't missed.
    ///
    /// Unlike a stream, which receives every message while it's observed, only one message is received, so later
    /// messages are left for subsequent calls and other handlers. Adding the handler may automatically resume the
    /// instance, like any other handler.
    ///
    /// - Note: Cancelling the calling `Task` returns `nil` but doesn't close or cancel the instance.
    ///
    /// - Returns: The message, or `nil` if the instance completes, or the calling `Task` is cancelled, before one is
    ///            received.
    public func receive() async -> URLSessionWebSocketTask.Message? {
        await receive(using: .passthrough)
    }

    /// Receives the next message, decoded as a `Decodable` value using `decoder`. See `receive()` for details.
    ///
    /// - Parameters:
    ///   - type:    `Decodable` type to decode from the message. Inferred by default.
    ///   - decoder: `DataDecoder` used to decode the message. `JSONDecoder()` by default.
    ///
    /// - Returns:   The decoded value, or `nil` if the instance completes, or the calling `Task` is cancelled, before a
    ///              message is received.
    /// - Throws:    `DecodingError` if the message can't be decoded. The message is consumed either way.
    public func receive<Value: Decodable & Sendable>(
        _ type: Value.Type = Value.self,
        using decoder: some DataDecoder = JSONDecoder()
    ) async throws(DecodingError) -> Value? {
        try await receive(using: DecodableWebSocketMessageDecoder<Value, _>(decoder: decoder))
    }

    /// Receives the next message, decoded using `serializer`. See `receive()` for details.
    ///
    /// - Parameter serializer: `WebSocketMessageDecoder` used to decode the message.
    ///
    /// - Returns:              The decoded value, or `nil` if the instance completes, or the calling `Task` is
    ///                         cancelled, before a message is received.
    /// - Throws:               `Serializer.Failure` if the message can't be decoded. The message is consumed either way.
    public func receive<Serializer: WebSocketMessageDecoder>(
        using serializer: Serializer
    ) async throws(Serializer.Failure) -> Serializer.Output? {
        typealias Received = Result<Serializer.Output, Serializer.Failure>?

        let handlerID = UUID()
        let pendingContinuation = Protected<CheckedContinuation<Received, Never>?>(nil)
        let complete: @Sendable (Received) -> Void = { received in
            pendingContinuation.write { continuation in
                defer { continuation = nil }
                return continuation
            }?.resume(returning: received)
        }

        let received = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pendingContinuation.write { $0 = continuation }
                streamSerializer(serializer,
                                 on: .streamCompletionQueue(forRequestID: id),
                                 handlerID: handlerID,
                                 receivingOneMessage: true) { event, receipt in
                    switch event.kind {
                    case let .receivedMessage(output): complete(.success(output))
                    case let .decoderFailed(error): complete(.failure(error))
                    case .completed: complete(nil)
                    case .connected, .disconnected: break
                    }
                    receipt?()
                }

                // Cancellation may have occurred before the handler was added, so the cancellation handler did nothing.
                if Task.isCancelled, removeHandler(handlerID) {
                    complete(nil)
                }
            }
        } onCancel: {
            // A handler which was already delivered a message has been removed, and returns that message instead.
            if removeHandler(handlerID) {
                complete(nil)
            }
        }

        return try received?.get()
    }

    private func createStream<Success, Value: Sendable, Failure: Error>(
        closing closingBehavior: StreamClosingBehavior,
        bufferingPolicy: StreamOf<Value>.BufferingPolicy,
        transform: @escaping @Sendable (_ event: WebSocketRequest.Event<Success, Failure>) -> Value?,
        forResponse onResponse: @Sendable @escaping (
            _ handlerID: UUID,
            _ handler: @escaping @Sendable (_ event: WebSocketRequest.Event<Success, Failure>,
                                            _ receipt: DeliveryReceipt?) -> Void
        ) -> Void
    ) -> StreamOf<Value> {
        let handlerID = UUID()
        // Abandoned streams stop receiving events, so their unconsumed messages can't pause receiving.
        let removeHandler: @Sendable () -> Void = { [weak self] in self?.removeHandler(handlerID) }
        return StreamOf(bufferingPolicy: bufferingPolicy) { [weak self] in
            guard let self else { return }

            let shouldClose = switch closingBehavior.kind {
            case .immediately: true
            // The stream's handler is removed before this is called, so only other handlers remain.
            case .afterLastObserver: socketMutableState.read(\.handlers.isEmpty)
            case .never: false
            }

            if shouldClose { close(sending: .goingAway) }
        } onConsumed: { [weak self] weight in
            self?.didConsumeMessage(handlerID: handlerID, weight: weight)
        } builder: { continuation in
            continuation.onTermination(removeHandler)

            onResponse(handlerID) { event, receipt in
                let value = transform(event)
                // Messages are consumed when the iterator returns them, reporting their weight through `onConsumed`.
                // Other events, like `.completed`, are consumed once yielded, as are messages dropped by `transform`.
                if let value, let receipt, event.kind.isMessage {
                    continuation.yield(value, weight: receipt.weight)
                } else {
                    if let value {
                        continuation.yield(value)
                    }

                    if case .completed = event.kind {
                        continuation.finish()
                    }

                    receipt?()
                }
            }
        }
    }
}

/// Type which decodes received `URLSessionWebSocketTask.Message`s into `Output` values.
@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
public protocol WebSocketMessageDecoder<Output, Failure>: Sendable {
    /// Type produced by decoding a message.
    associatedtype Output: Sendable
    /// Error produced when decoding a message fails.
    associatedtype Failure: Error

    /// Decodes `message` into an `Output`.
    ///
    /// - Parameter message: `URLSessionWebSocketTask.Message` to decode.
    ///
    /// - Returns:           The decoded `Output`.
    /// - Throws:            `Failure` if decoding fails.
    func decode(_ message: URLSessionWebSocketTask.Message) throws(Failure) -> Output
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension WebSocketMessageDecoder {
    /// Creates a `JSONWebSocketMessageDecoder` which decodes messages as `Value` using `decoder`.
    ///
    /// - Parameters:
    ///   - decoding: `Decodable` type to decode from messages. Inferred by default.
    ///   - decoder:  `JSONDecoder` used to decode messages. `JSONDecoder()` by default.
    ///
    /// - Returns:    The `JSONWebSocketMessageDecoder`.
    public static func json<Value>(
        decoding _: Value.Type = Value.self,
        using decoder: JSONDecoder = JSONDecoder()
    ) -> JSONWebSocketMessageDecoder<Value> where Self == JSONWebSocketMessageDecoder<Value> {
        Self(decoder: decoder)
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension WebSocketMessageDecoder where Self == PassthroughWebSocketMessageDecoder {
    /// A `PassthroughWebSocketMessageDecoder`, which returns messages without decoding them.
    public static var passthrough: PassthroughWebSocketMessageDecoder {
        PassthroughWebSocketMessageDecoder()
    }
}

/// `WebSocketMessageDecoder` which returns messages without decoding them.
@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
public struct PassthroughWebSocketMessageDecoder: WebSocketMessageDecoder {
    /// Never fails, as messages aren't decoded.
    public typealias Failure = Never

    /// Creates an instance.
    public init() {}

    /// Returns `message` unchanged.
    ///
    /// - Parameter message: `URLSessionWebSocketTask.Message` to return.
    ///
    /// - Returns:           `message`.
    public func decode(_ message: URLSessionWebSocketTask.Message) -> URLSessionWebSocketTask.Message {
        message
    }
}

/// `WebSocketMessageDecoder` which decodes `Decodable` values from messages using a `DataDecoder`.
@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
public struct DecodableWebSocketMessageDecoder<Value: Decodable & Sendable, Decoder: DataDecoder>: WebSocketMessageDecoder {
    /// Error produced when decoding fails.
    public typealias Error = WebSocketRequest.DecodingError

    /// `DataDecoder` used to decode values.
    public let decoder: Decoder

    /// Creates an instance.
    ///
    /// - Parameter decoder: `DataDecoder` used to decode values.
    public init(decoder: Decoder) {
        self.decoder = decoder
    }

    /// Decodes a `Value` from `message`. `.data` messages are decoded directly, and `.string` messages from their UTF-8
    /// data.
    ///
    /// - Parameter message: `URLSessionWebSocketTask.Message` to decode.
    ///
    /// - Returns:           The decoded `Value`.
    /// - Throws:            `.decoding` if `decoder` fails, or `.unknownMessage` for any other type of message.
    public func decode(_ message: URLSessionWebSocketTask.Message) throws(Error) -> Value {
        let data: Data
        switch message {
        case let .data(messageData):
            data = messageData
        case let .string(string):
            data = Data(string.utf8)
        @unknown default:
            throw .unknownMessage(description: String(describing: message))
        }

        do {
            return try decoder.decode(Value.self, from: data)
        } catch {
            throw .decoding(error)
        }
    }
}

/// `DecodableWebSocketMessageDecoder` which decodes messages using a `JSONDecoder`.
@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
public typealias JSONWebSocketMessageDecoder<Value: Decodable & Sendable> = DecodableWebSocketMessageDecoder<Value, JSONDecoder>

/// Type which encodes `Input` values into `URLSessionWebSocketTask.Message`s to be sent.
@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
public protocol WebSocketMessageEncoder<Input, Failure>: Sendable {
    /// Type encoded into a message.
    associatedtype Input: Sendable
    /// Error produced when encoding a value fails.
    associatedtype Failure: Error

    /// Encodes `input` into a `URLSessionWebSocketTask.Message`.
    ///
    /// - Parameter input: `Input` to encode.
    ///
    /// - Returns:         The encoded `URLSessionWebSocketTask.Message`.
    /// - Throws:          `Failure` if encoding fails.
    func encode(_ input: Input) throws(Failure) -> URLSessionWebSocketTask.Message
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension WebSocketMessageEncoder {
    /// Creates a `JSONWebSocketMessageEncoder` which encodes `Value`s using `encoder`.
    ///
    /// - Parameters:
    ///   - encoding:    `Encodable` type to encode into messages. Inferred by default.
    ///   - encoder:     `JSONEncoder` used to encode values. `JSONEncoder()` by default.
    ///   - messageType: `WebSocketMessageType` to send encoded values as. `.data` by default.
    ///
    /// - Returns:       The `JSONWebSocketMessageEncoder`.
    public static func json<Value>(
        encoding _: Value.Type = Value.self,
        using encoder: JSONEncoder = JSONEncoder(),
        messageType: WebSocketMessageType = .data
    ) -> JSONWebSocketMessageEncoder<Value> where Self == JSONWebSocketMessageEncoder<Value> {
        Self(encoder: encoder, messageType: messageType)
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension WebSocketMessageEncoder where Self == PassthroughWebSocketMessageEncoder {
    /// A `PassthroughWebSocketMessageEncoder`, which sends messages without encoding them.
    public static var passthrough: PassthroughWebSocketMessageEncoder {
        PassthroughWebSocketMessageEncoder()
    }
}

/// Type of `URLSessionWebSocketTask.Message` to send encoded values as.
public enum WebSocketMessageType: Sendable {
    /// Send encoded values as `.data` messages, which are sent as binary frames.
    case data
    /// Send encoded values as `.string` messages, which are sent as text frames. Encoded values must be valid UTF-8.
    case string
}

/// `WebSocketMessageEncoder` which encodes `Encodable` values into messages using a `DataEncoder`.
@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
public struct EncodableWebSocketMessageEncoder<Value: Encodable & Sendable, Encoder: DataEncoder>: WebSocketMessageEncoder {
    /// Error produced when encoding fails.
    public typealias Error = WebSocketRequest.EncodingError
    /// Type of message to send encoded values as.
    public typealias MessageType = WebSocketMessageType

    /// `DataEncoder` used to encode values.
    public let encoder: Encoder
    /// `MessageType` encoded values are sent as.
    public let messageType: MessageType

    /// Creates an instance.
    ///
    /// - Parameters:
    ///   - encoder:     `DataEncoder` used to encode values.
    ///   - messageType: `MessageType` to send encoded values as. `.data` by default.
    public init(encoder: Encoder, messageType: MessageType = .data) {
        self.encoder = encoder
        self.messageType = messageType
    }

    /// Encodes `input` using `encoder`, producing a message of `messageType`.
    ///
    /// - Parameter input: Value to encode.
    ///
    /// - Returns:         The encoded `URLSessionWebSocketTask.Message`.
    /// - Throws:          `.encoding` if `encoder` fails, or `.invalidUTF8` if `messageType` is `.string` and the
    ///                    encoded data isn't valid UTF-8.
    public func encode(_ input: Value) throws(Error) -> URLSessionWebSocketTask.Message {
        let data: Data
        do {
            data = try encoder.encode(input)
        } catch {
            throw .encoding(error)
        }

        switch messageType {
        case .data:
            return .data(data)
        case .string:
            guard let string = String(validUTF8: data) else { throw .invalidUTF8(data) }

            return .string(string)
        }
    }
}

/// `EncodableWebSocketMessageEncoder` which encodes values using a `JSONEncoder`.
@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
public typealias JSONWebSocketMessageEncoder<Value: Encodable & Sendable> = EncodableWebSocketMessageEncoder<Value, JSONEncoder>

extension String {
    /// Creates a `String` from `data` if it's valid UTF-8, without repairing invalid sequences.
    fileprivate init?(validUTF8 data: Data) {
        if #available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *) {
            self.init(validating: data, as: UTF8.self)
        } else {
            self.init(data: data, encoding: .utf8)
        }
    }
}

/// `WebSocketMessageEncoder` which sends messages without encoding them.
@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
public struct PassthroughWebSocketMessageEncoder: WebSocketMessageEncoder {
    /// Creates an instance.
    public init() {}

    /// Returns `input` unchanged.
    ///
    /// - Parameter input: `URLSessionWebSocketTask.Message` to return.
    ///
    /// - Returns:         `input`.
    public func encode(_ input: URLSessionWebSocketTask.Message) -> URLSessionWebSocketTask.Message {
        input
    }
}

/// Any type which can encode `Encodable` values into `Data`.
public protocol DataEncoder: Sendable {
    /// Encodes `value` into `Data`.
    ///
    /// - Parameter value: `Encodable` value to encode.
    ///
    /// - Returns:         The encoded `Data`.
    /// - Throws:          Any error that occurs during encoding.
    func encode<Value>(_ value: Value) throws -> Data where Value: Encodable
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension JSONEncoder: DataEncoder {}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension WebSocketRequest.SocketMutableState {
    mutating func nextMessageID() -> WebSocketRequest.MessageID {
        lastMessageID += 1
        return lastMessageID
    }

    mutating func cancelAutomaticPing() {
        automaticPingTimerItem?.cancel()
        automaticPingTimerItem = nil
        automaticPingChainID = nil
    }

    /// Marks all pings waiting for a connection as sent, returning them so they can be sent outside the lock.
    mutating func markUnsentPingsSent() -> [(id: UUID, timeout: Duration?)] {
        var pingsToSend: [(id: UUID, timeout: Duration?)] = []
        for (id, ping) in pings where !ping.isSent {
            pings[id]?.isSent = true
            pingsToSend.append((id, ping.timeout))
        }

        return pingsToSend
    }

    /// Removes and returns all pings and any messages not yet handed to the socket. Messages handed to the socket are
    /// completed by its callback.
    mutating func removeUnsentWork() -> (messages: [WebSocketRequest.PendingMessage],
                                         pings: [WebSocketRequest.PendingPing]) {
        let unsentMessages = messages.removeAll()
        defer { pings.removeAll() }

        return (unsentMessages, Array(pings.values))
    }

    /// Resets the state, returning all pings and any messages not yet handed to the socket. Messages handed to the
    /// socket are completed by its callback.
    mutating func resetReturningPendingWork() -> (messages: [WebSocketRequest.PendingMessage],
                                                  pings: [WebSocketRequest.PendingPing]) {
        cancelAutomaticPing()
        let pendingWork = removeUnsentWork()
        self = .init(lastMessageID: lastMessageID, isClosed: isClosed, hasFinished: hasFinished)
        return pendingWork
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension WebSocketRequest {
    // Replace with `Deque` when we can use `swift-collections`.
    /// FIFO queue of `PendingMessage`s with constant time lookup and removal by ID, so bursts of messages don't cost
    /// quadratic time.
    struct MessageQueue {
        /// Message IDs in send order, starting at `head`. IDs of messages removed by `remove(_:)` are skipped.
        private var order: [MessageID] = []
        private var head = 0
        private var messages: [MessageID: PendingMessage] = [:]

        var isEmpty: Bool {
            messages.isEmpty
        }

        mutating func append(_ message: PendingMessage) {
            order.append(message.id)
            messages[message.id] = message
        }

        /// Capacity of the send order storage, which is released once a large backlog has been sent.
        var orderCapacity: Int {
            order.capacity
        }

        func contains(_ id: MessageID) -> Bool {
            messages[id] != nil
        }

        /// Sets the encoded message for `id`, returning `false` if the message has already been removed.
        mutating func setEncoded(_ id: MessageID, _ message: URLSessionWebSocketTask.Message) -> Bool {
            guard messages[id] != nil else { return false }

            messages[id]?.state = .encoded(message)
            return true
        }

        mutating func remove(_ id: MessageID) -> PendingMessage? {
            messages.removeValue(forKey: id)
        }

        /// Removes encoded messages from the front of the queue, in order, passing each to `body`. Stops at the first
        /// message still being encoded.
        mutating func removeEncodedPrefix(_ body: (_ pendingMessage: PendingMessage,
                                                   _ message: URLSessionWebSocketTask.Message) -> Void) {
            while head < order.count {
                let id = order[head]
                if let pendingMessage = messages[id] {
                    guard case let .encoded(message) = pendingMessage.state else { break }

                    messages[id] = nil
                    body(pendingMessage, message)
                }
                head += 1
            }

            // Compact once at least half of `order` has been consumed, so compaction is amortized constant time. Neither
            // `order` nor `messages` shrinks as messages are removed, so storage grown by a large backlog is released once
            // it's sent, rather than kept for the life of the instance.
            if head == order.count {
                if order.capacity > .maximumRetainedMessageQueueCapacity {
                    self = .init()
                } else {
                    order.removeAll(keepingCapacity: true)
                    head = 0
                }
            } else if head * 2 > order.count {
                order.removeFirst(head)
                head = 0
            }
        }

        /// Removes and returns all messages, in send order.
        mutating func removeAll() -> [PendingMessage] {
            defer { self = .init() }

            return order[head...].compactMap { messages[$0] }
        }
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension WebSocketRequest.MutableState {
    var socket: URLSessionWebSocketTask? {
        tasks.last as? URLSessionWebSocketTask
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension URLSessionWebSocketTask.CloseCode {
    /// Whether the code may be sent in a close frame. Codes reserved for reporting a close locally, or for future use,
    /// may not be.
    fileprivate var isSendable: Bool {
        switch rawValue {
        case 1000...1003, 1007...1014, 3000...4999: true
        default: false
        }
    }
}

extension AFError? {
    /// Whether the instance is a `URLError.cancelled` session task failure, as produced by closing a socket.
    fileprivate var isCancellation: Bool {
        if case let .sessionTaskFailed(error) = self, (error as? URLError)?.code == .cancelled { true } else { false }
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension WebSocketRequest.Event: Equatable where Success: Equatable, Failure: Equatable {}
@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension WebSocketRequest.Event.Kind: Equatable where Success: Equatable, Failure: Equatable {}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension Duration {
    var timeInterval: TimeInterval {
        TimeInterval(components.seconds) + (TimeInterval(components.attoseconds) / .attosecondsPerSecond)
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension Duration {
    /// Minimum `Duration` between automatic pings, so a zero or negative interval can't send pings continuously.
    fileprivate static let minimumAutomaticPingInterval: Duration = .milliseconds(1)
}

extension Int {
    /// Capacity above which an emptied `MessageQueue` releases its storage. Smaller queues keep theirs, so steady
    /// traffic doesn't reallocate for every message.
    fileprivate static let maximumRetainedMessageQueueCapacity = 1024

    /// Maximum length of a close reason, as a close frame's payload is limited to 125 bytes, including the 2 byte code.
    fileprivate static let maximumCloseReasonLength = 123
}

extension TimeInterval {
    fileprivate static let attosecondsPerSecond: TimeInterval = 1e18
}

#endif
