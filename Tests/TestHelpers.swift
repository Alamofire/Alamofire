//
//  TestHelpers.swift
//
//  Copyright (c) 2014-2018 Alamofire Software Foundation (http://alamofire.org/)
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

@testable import Alamofire
import Foundation

extension String {
    static let invalidURL = "invalid"
    static let nonexistentDomain = "https://nonexistent-domain.org"
}

extension URL {
    static let nonexistentDomain = URL(string: .nonexistentDomain)!
}

struct Endpoint {
    enum Scheme: String {
        case http, https

        var port: Int {
            switch self {
            case .http: 80
            case .https: 443
            }
        }
    }

    enum Host: String {
        case localhost = "127.0.0.1"
        case httpBin = "httpbin.org"

        func port(for scheme: Scheme) -> Int {
            switch self {
            case .localhost: 8080
            case .httpBin: scheme.port
            }
        }
    }

    enum Path {
        case basicAuth(username: String, password: String)
        case bytes(count: Int)
        case cache
        case chunked(count: Int, delay: Int = 40)
        case compression(Compression)
        case delay(interval: Int)
        case digestAuth(qop: String = "auth", username: String, password: String)
        case download(count: Int)
        case hiddenBasicAuth(username: String, password: String)
        case image(Image)
        case infinite
        case ip
        case method(HTTPMethod)
        case payloads(count: Int, delay: Int = 40)
        case redirect(count: Int)
        case redirectTo
        case responseHeaders
        case status(Int)
        case stream(count: Int)
        case upload
        case websocket
        case websocketCount(Int)
        case websocketEcho
        case websocketPingCount(Int)
        case xml

        var string: String {
            switch self {
            case let .basicAuth(username: username, password: password):
                "/basic-auth/\(username)/\(password)"
            case let .bytes(count):
                "/bytes/\(count)"
            case .cache:
                "/cache"
            case let .chunked(count, delay):
                "/chunked/\(count)/\(delay)"
            case let .compression(compression):
                "/\(compression.rawValue)"
            case let .delay(interval):
                "/delay/\(interval)"
            case let .digestAuth(qop, username, password):
                "/digest-auth/\(qop)/\(username)/\(password)"
            case let .download(count):
                "/download/\(count)"
            case let .hiddenBasicAuth(username, password):
                "/hidden-basic-auth/\(username)/\(password)"
            case let .image(type):
                "/image/\(type.rawValue)"
            case .infinite:
                "/infinite"
            case .ip:
                "/ip"
            case let .method(method):
                "/\(method.rawValue.lowercased())"
            case let .payloads(count, delay):
                "/payloads/\(count)/\(delay)"
            case let .redirect(count):
                "/redirect/\(count)"
            case .redirectTo:
                "/redirect-to"
            case .responseHeaders:
                "/response-headers"
            case let .status(code):
                "/status/\(code)"
            case let .stream(count):
                "/stream/\(count)"
            case .upload:
                "/upload"
            case .websocket:
                "/websocket"
            case let .websocketCount(count):
                "/websocket/payloads/\(count)"
            case .websocketEcho:
                "/websocket/echo"
            case let .websocketPingCount(count):
                "/websocket/ping/\(count)"
            case .xml:
                "/xml"
            }
        }
    }

    enum Image: String {
        case jpeg
    }

    enum Compression: String {
        case brotli, gzip, deflate
    }

    static var get: Endpoint { method(.get) }

    static func basicAuth(forUser user: String = "user", password: String = "password") -> Endpoint {
        Endpoint(path: .basicAuth(username: user, password: password))
    }

    static func bytes(_ count: Int) -> Endpoint {
        Endpoint(path: .bytes(count: count))
    }

    static let cache: Endpoint = .init(path: .cache)

    // 250 ms between chunks keeps a stream running long enough for tests to act on it mid-stream. URLSession can still
    // deliver several chunks in one callback when a test run is under load, so tests check the content received rather
    // than the number of callbacks.
    static func chunked(_ count: Int, delay: Int = 250) -> Endpoint {
        Endpoint(path: .chunked(count: count, delay: delay))
    }

    static func compression(_ compression: Compression) -> Endpoint {
        Endpoint(path: .compression(compression))
    }

    static var `default`: Endpoint { .get }

    static func delay(_ interval: Int) -> Endpoint {
        Endpoint(path: .delay(interval: interval))
    }

    static func digestAuth(forUser user: String = "user", password: String = "password") -> Endpoint {
        Endpoint(path: .digestAuth(username: user, password: password))
    }

    static func download(_ count: Int = 10_000, produceError: Bool = false) -> Endpoint {
        Endpoint(path: .download(count: count), queryItems: [.init(name: "shouldProduceError",
                                                                   value: "\(produceError)")])
    }

    static func hiddenBasicAuth(forUser user: String = "user", password: String = "password") -> Endpoint {
        Endpoint(path: .hiddenBasicAuth(username: user, password: password),
                 headers: [.authorization(username: user, password: password)])
    }

    static func image(_ type: Image) -> Endpoint {
        Endpoint(path: .image(type))
    }

    static var infinite: Endpoint {
        Endpoint(path: .infinite)
    }

    static var ip: Endpoint {
        Endpoint(path: .ip)
    }

    static func method(_ method: HTTPMethod) -> Endpoint {
        Endpoint(path: .method(method), method: method)
    }

    // 250 ms between chunks keeps a stream running long enough for tests to act on it mid-stream. URLSession can still
    // deliver several chunks in one callback when a test run is under load, so tests check the content received rather
    // than the number of callbacks.
    static func payloads(_ count: Int, delay: Int = 250) -> Endpoint {
        Endpoint(path: .payloads(count: count, delay: delay))
    }

    static func redirect(_ count: Int) -> Endpoint {
        Endpoint(path: .redirect(count: count))
    }

    static func redirectTo(_ url: String, code: Int? = nil) -> Endpoint {
        var items = [URLQueryItem(name: "url", value: url)]
        items = code.map { items + [.init(name: "statusCode", value: "\($0)")] } ?? items

        return Endpoint(path: .redirectTo, queryItems: items)
    }

    static func redirectTo(_ endpoint: Endpoint, code: Int? = nil) -> Endpoint {
        var items = [URLQueryItem(name: "url", value: endpoint.url.absoluteString)]
        items = code.map { items + [.init(name: "statusCode", value: "\($0)")] } ?? items

        return Endpoint(path: .redirectTo, queryItems: items)
    }

    static var responseHeaders: Endpoint {
        Endpoint(path: .responseHeaders)
    }

    static func status(_ code: Int) -> Endpoint {
        Endpoint(path: .status(code))
    }

    static func stream(_ count: Int) -> Endpoint {
        Endpoint(path: .stream(count: count))
    }

    static let upload: Endpoint = .init(path: .upload, method: .post, headers: [.contentType("application/octet-stream")])

    #if canImport(Darwin) && !canImport(FoundationNetworking)
    @available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
    static func websocket(closeCode: URLSessionWebSocketTask.CloseCode = .normalClosure) -> Endpoint {
        Endpoint(path: .websocket, queryItems: [.init(name: "closeCode", value: "\(closeCode.rawValue)")])
    }

    @available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
    static func websocketCount(_ count: Int = 2,
                               closeCode: URLSessionWebSocketTask.CloseCode = .normalClosure) -> Endpoint {
        Endpoint(path: .websocketCount(count), queryItems: [.init(name: "closeCode", value: "\(closeCode.rawValue)")])
    }

    @available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
    static let websocketEcho = Endpoint(path: .websocketEcho)

    @available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
    static func websocketEcho(openDelay: Int) -> Endpoint {
        Endpoint(path: .websocketEcho, queryItems: [.init(name: "openDelay", value: "\(openDelay)")])
    }

    /// - Parameter drop: Whether the server drops the connection, without a close frame, after `count` pings.
    static func websocketPings(count: Int = 5, openDelay: Int? = nil, pongDelay: Int? = nil, drop: Bool = false) -> Endpoint {
        var queryItems: [URLQueryItem] = []
        if let openDelay { queryItems.append(.init(name: "openDelay", value: "\(openDelay)")) }
        if let pongDelay { queryItems.append(.init(name: "pongDelay", value: "\(pongDelay)")) }
        if drop { queryItems.append(.init(name: "drop", value: "true")) }

        return Endpoint(path: .websocketPingCount(count), queryItems: queryItems)
    }
    #endif

    static var xml: Endpoint {
        Endpoint(path: .xml, headers: [.contentType("application/xml")])
    }

    var scheme = Scheme.http
    var port: Int { host.port(for: scheme) }
    var host = Host.localhost
    var path = Path.method(.get)
    var method: HTTPMethod = .get
    var headers: HTTPHeaders = .init()
    var timeout: TimeInterval = 60
    var queryItems: [URLQueryItem] = []
    var cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy

    func modifying<T>(_ keyPath: WritableKeyPath<Endpoint, T>, to value: T) -> Endpoint {
        var copy = self
        copy[keyPath: keyPath] = value

        return copy
    }
}

extension Endpoint: URLRequestConvertible {
    var urlRequest: URLRequest { try! asURLRequest() }

    func asURLRequest() throws -> URLRequest {
        var request = try URLRequest(url: asURL())
        request.method = method
        request.headers = headers
        request.timeoutInterval = timeout
        request.cachePolicy = cachePolicy

        return request
    }
}

extension Endpoint: URLConvertible {
    var url: URL { try! asURL() }

    func asURL() throws -> URL {
        var components = URLComponents()
        components.scheme = scheme.rawValue
        components.port = port
        components.host = host.rawValue
        components.path = path.string

        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }

        return try components.asURL()
    }
}

final class EndpointSequence: URLRequestConvertible {
    enum Error: Swift.Error { case noRemainingEndpoints }

    private let remainingEndpoints: Protected<[Endpoint]>

    init(endpoints: [Endpoint]) {
        remainingEndpoints = .init(endpoints)
    }

    func asURLRequest() throws -> URLRequest {
        guard !remainingEndpoints.value.isEmpty else { throw Error.noRemainingEndpoints }

        return try remainingEndpoints.write { $0.removeFirst() }.asURLRequest()
    }
}

extension URLRequestConvertible where Self == EndpointSequence {
    static func endpoints(_ endpoints: Endpoint...) -> Self {
        EndpointSequence(endpoints: endpoints)
    }
}

extension Session {
    func request(_ endpoint: Endpoint,
                 parameters: Parameters? = nil,
                 encoding: any ParameterEncoding = URLEncoding.default,
                 headers: HTTPHeaders? = nil,
                 interceptor: (any RequestInterceptor)? = nil,
                 shouldAutomaticallyResume: Bool? = nil,
                 requestModifier: RequestModifier? = nil) -> DataRequest {
        request(endpoint as (any URLConvertible),
                method: endpoint.method,
                parameters: parameters,
                encoding: encoding,
                headers: headers,
                interceptor: interceptor,
                shouldAutomaticallyResume: shouldAutomaticallyResume,
                requestModifier: requestModifier)
    }

    func request<Parameters: Encodable & Sendable>(_ endpoint: Endpoint,
                                                   parameters: Parameters? = nil,
                                                   encoder: any ParameterEncoder = URLEncodedFormParameterEncoder.default,
                                                   headers: HTTPHeaders? = nil,
                                                   interceptor: (any RequestInterceptor)? = nil,
                                                   shouldAutomaticallyResume: Bool? = nil,
                                                   requestModifier: RequestModifier? = nil) -> DataRequest {
        request(endpoint as (any URLConvertible),
                method: endpoint.method,
                parameters: parameters,
                encoder: encoder,
                headers: headers,
                interceptor: interceptor,
                shouldAutomaticallyResume: shouldAutomaticallyResume,
                requestModifier: requestModifier)
    }

    func request(_ endpoint: Endpoint, interceptor: (any RequestInterceptor)? = nil) -> DataRequest {
        request(endpoint as (any URLRequestConvertible), interceptor: interceptor)
    }

    func streamRequest(_ endpoint: Endpoint,
                       headers: HTTPHeaders? = nil,
                       automaticallyCancelOnStreamError: Bool = false,
                       interceptor: (any RequestInterceptor)? = nil,
                       shouldAutomaticallyResume: Bool? = nil,
                       requestModifier: RequestModifier? = nil) -> DataStreamRequest {
        streamRequest(endpoint as (any URLConvertible),
                      method: endpoint.method,
                      headers: headers,
                      automaticallyCancelOnStreamError: automaticallyCancelOnStreamError,
                      interceptor: interceptor,
                      shouldAutomaticallyResume: shouldAutomaticallyResume,
                      requestModifier: requestModifier)
    }

    func streamRequest(_ endpoint: Endpoint,
                       automaticallyCancelOnStreamError: Bool = false,
                       interceptor: (any RequestInterceptor)? = nil,
                       shouldAutomaticallyResume: Bool? = nil) -> DataStreamRequest {
        streamRequest(endpoint as (any URLRequestConvertible),
                      automaticallyCancelOnStreamError: automaticallyCancelOnStreamError,
                      interceptor: interceptor,
                      shouldAutomaticallyResume: shouldAutomaticallyResume)
    }

    func download<Parameters: Encodable & Sendable>(_ endpoint: Endpoint,
                                                    parameters: Parameters? = nil,
                                                    encoder: any ParameterEncoder = URLEncodedFormParameterEncoder.default,
                                                    headers: HTTPHeaders? = nil,
                                                    interceptor: (any RequestInterceptor)? = nil,
                                                    shouldAutomaticallyResume: Bool? = nil,
                                                    requestModifier: RequestModifier? = nil,
                                                    to destination: DownloadRequest.Destination? = nil) -> DownloadRequest {
        download(endpoint as (any URLConvertible),
                 method: endpoint.method,
                 parameters: parameters,
                 encoder: encoder,
                 headers: headers,
                 interceptor: interceptor,
                 shouldAutomaticallyResume: shouldAutomaticallyResume,
                 requestModifier: requestModifier,
                 to: destination)
    }

    func download(_ endpoint: Endpoint,
                  parameters: Parameters? = nil,
                  encoding: any ParameterEncoding = URLEncoding.default,
                  headers: HTTPHeaders? = nil,
                  interceptor: (any RequestInterceptor)? = nil,
                  shouldAutomaticallyResume: Bool? = nil,
                  requestModifier: RequestModifier? = nil,
                  to destination: DownloadRequest.Destination? = nil) -> DownloadRequest {
        download(endpoint as (any URLConvertible),
                 method: endpoint.method,
                 parameters: parameters,
                 encoding: encoding,
                 headers: headers,
                 interceptor: interceptor,
                 shouldAutomaticallyResume: shouldAutomaticallyResume,
                 requestModifier: requestModifier,
                 to: destination)
    }

    func download(_ endpoint: Endpoint,
                  interceptor: (any RequestInterceptor)? = nil,
                  shouldAutomaticallyResume: Bool? = nil,
                  to destination: DownloadRequest.Destination? = nil) -> DownloadRequest {
        download(endpoint as (any URLRequestConvertible),
                 interceptor: interceptor,
                 shouldAutomaticallyResume: shouldAutomaticallyResume,
                 to: destination)
    }

    func upload(_ data: Data,
                to endpoint: Endpoint,
                headers: HTTPHeaders? = nil,
                interceptor: (any RequestInterceptor)? = nil,
                shouldAutomaticallyResume: Bool? = nil,
                fileManager: FileManager = .default,
                requestModifier: RequestModifier? = nil) -> UploadRequest {
        upload(data, to: endpoint as (any URLConvertible),
               method: endpoint.method,
               headers: headers,
               interceptor: interceptor,
               shouldAutomaticallyResume: shouldAutomaticallyResume,
               fileManager: fileManager,
               requestModifier: requestModifier)
    }

    #if canImport(Darwin) && !canImport(FoundationNetworking) // Only Apple platforms support URLSessionWebSocketTask.
    @available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
    func webSocketRequest(_ endpoint: Endpoint,
                          configuration: WebSocketRequest.Configuration = .default,
                          interceptor: (any RequestInterceptor)? = nil) -> WebSocketRequest {
        webSocketRequest(performing: endpoint as (any URLRequestConvertible),
                         configuration: configuration,
                         interceptor: interceptor)
    }
    #endif
}

/// Hands control of retry decisions, and optionally of adapting retried requests, to the test.
final class HeldInterceptor: RequestInterceptor, Sendable {
    typealias RetryCompletion = @Sendable (RetryResult) -> Void

    /// Each retry's completion, to be called by the test with the `RetryResult`.
    let retries: AsyncStream<RetryCompletion>
    /// For each adapt of a retried request, a closure continuing the adapt. Empty unless `holdsRetriedAdapts`.
    let retriedAdapts: AsyncStream<@Sendable () -> Void>

    private let holdsRetriedAdapts: Bool
    private let adaptCount = Protected(0)
    private let retriesContinuation: AsyncStream<RetryCompletion>.Continuation
    private let retriedAdaptsContinuation: AsyncStream<@Sendable () -> Void>.Continuation

    init(holdsRetriedAdapts: Bool = false) {
        self.holdsRetriedAdapts = holdsRetriedAdapts
        (retries, retriesContinuation) = AsyncStream.makeStream()
        (retriedAdapts, retriedAdaptsContinuation) = AsyncStream.makeStream()
    }

    func adapt(_ urlRequest: URLRequest,
               for session: Session,
               completion: @escaping @Sendable (Result<URLRequest, any Error>) -> Void) {
        let isRetry = adaptCount.write { count in
            defer { count += 1 }
            return count > 0
        }

        if holdsRetriedAdapts, isRetry {
            retriedAdaptsContinuation.yield { completion(.success(urlRequest)) }
        } else {
            completion(.success(urlRequest))
        }
    }

    func retry(_ request: Request,
               for session: Session,
               dueTo error: any Error,
               completion: @escaping @Sendable (RetryResult) -> Void) {
        retriesContinuation.yield(completion)
    }
}

/// Returns the result of `operation`, or `nil` if it doesn't complete within `seconds`. Only used to bound waits for
/// work which hangs when a bug is present, so the bound is never reached by a passing test.
func withTimeout<T: Sendable>(seconds: Double = 5,
                              _ operation: @escaping @Sendable () async -> T) async -> T? {
    let hasResumed = Protected(false)
    let timeout = Protected<Task<Void, Never>?>(nil)
    return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
        let resume: @Sendable (T?) -> Void = { value in
            guard hasResumed.write({ hasResumed in defer { hasResumed = true }; return !hasResumed }) else { return }

            timeout.read { $0 }?.cancel()
            continuation.resume(returning: value)
        }
        timeout.write { $0 = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            resume(nil)
        } }
        Task { await resume(operation()) }
    }
}

#if canImport(Darwin) && !canImport(FoundationNetworking) // Only Apple platforms support URLSessionWebSocketTask.
@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension WebSocketRequest {
    /// Cancel the request and await `onFinish`, ensuring the socket closes before continuing.
    func cancelAndWaitForFinish() async {
        await withCheckedContinuation { continuation in
            onFinish { continuation.resume() }
            cancel()
        }
    }
}
#endif

extension Data {
    var asString: String {
        String(decoding: self, as: UTF8.self)
    }

    func asJSONObject() throws -> Any {
        try JSONSerialization.jsonObject(with: self, options: .allowFragments)
    }
}

struct TestResponse: Decodable, Equatable, Sendable {
    let headers: HTTPHeaders
    let origin: String
    let url: String
    let data: String?
    let form: [String: String]?
    let args: [String: String]
}

extension Alamofire.HTTPHeaders: Swift.Decodable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()

        let headers = try container.decode([HTTPHeader].self)

        self = .init(headers)
    }
}

extension Alamofire.HTTPHeader: Swift.Decodable {
    enum CodingKeys: String, CodingKey {
        case name, value
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        let name = try container.decode(String.self, forKey: .name)
        let value = try container.decode(String.self, forKey: .value)

        self = .init(name: name, value: value)
    }
}

struct TestParameters: Encodable {
    static let `default` = TestParameters(property: "property")

    let property: String
}

struct UploadResponse: Decodable {
    let bytes: Int
}
