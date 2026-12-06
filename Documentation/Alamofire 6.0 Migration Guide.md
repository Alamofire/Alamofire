# Alamofire 6.0 Migration Guide
Alamofire 6.0 is the latest major release of Alamofire, an HTTP networking library for iOS, tvOS, macOS, watchOS and visionOS written in Swift. As a major release, following Semantic Versioning conventions, 6.0 introduces API-breaking changes.

This guide is provided in order to ease the transition of existing applications using Alamofire 5.x to the latest APIs. It lists every public API removed or changed in 6.0, along with replacements where they exist.

## Requirements
- iOS 16.0+ / macOS 13.0+ / tvOS 16.0+ / watchOS 9.0+ / visionOS 1.0+
- Swift 6.4+ / Xcode 27.0+

Alamofire is now built in the Swift 6 language mode.

## Installation
Alamofire is now distributed only through the Swift Package Manager.

- CocoaPods and Carthage support has been removed, as has the `Alamofire.xcodeproj` project. Add Alamofire as a package dependency instead.
- The `AlamofireDynamic` product has been removed. Use the `Alamofire` product, setting the product type in your own package or project if you need dynamic linking.

```swift
dependencies: [
    .package(url: "https://github.com/Alamofire/Alamofire.git", from: "6.0.0")
]
```

## Documentation
The jazzy-generated API reference has been replaced by DocC documentation, hosted by the [Swift Package Index](https://swiftpackageindex.com/Alamofire/Alamofire/documentation/alamofire). Xcode's documentation viewer can also build it locally using Product > Build Documentation.

## Breaking API Changes

### `ParameterEncoding` Removed
The `[String: Any]`-based `ParameterEncoding` APIs have been removed in favor of the `Encodable`-based `ParameterEncoder` APIs introduced in Alamofire 5. The following have been removed:

- The `Parameters` typealias.
- The `ParameterEncoding` protocol.
- `URLEncoding`, including its `Destination`, `ArrayEncoding` and `BoolEncoding` types. `URLEncodedFormParameterEncoder` replaces it, with `URLEncodedFormEncoder` providing the same array, bool and other encoding options.
- `JSONEncoding`, including `JSONEncoding.Error`. `JSONParameterEncoder` replaces it.
- The `Session.request` and `Session.download` overloads with `parameters: Parameters?` and `encoding: any ParameterEncoding` parameters.

Requests made without parameters are unchanged:

```swift
AF.request("https://httpbin.org/get")
```

Requests with parameters should use an `Encodable` type, either a dictionary of `Encodable` values or a custom type, and a `ParameterEncoder`.

```swift
// Alamofire 5
let parameters: Parameters = ["foo": "bar", "baz": ["a", "b"]]
AF.request("https://httpbin.org/get", parameters: parameters)
AF.request("https://httpbin.org/post", method: .post, parameters: parameters, encoding: URLEncoding.httpBody)
AF.request("https://httpbin.org/post", method: .post, parameters: parameters, encoding: JSONEncoding.default)

// Alamofire 6
let parameters = ["foo": ["bar"], "baz": ["a", "b"]]
AF.request("https://httpbin.org/get", parameters: parameters)
AF.request("https://httpbin.org/post", method: .post, parameters: parameters, encoder: URLEncodedFormParameterEncoder(destination: .httpBody))
AF.request("https://httpbin.org/post", method: .post, parameters: parameters, encoder: JSONParameterEncoder.default)
```

`URLEncoding`'s options have equivalents in `URLEncodedFormEncoder`:

```swift
// Alamofire 5
let encoding = URLEncoding(destination: .queryString, arrayEncoding: .noBrackets, boolEncoding: .literal)

// Alamofire 6
let encoder = URLEncodedFormParameterEncoder(encoder: URLEncodedFormEncoder(arrayEncoding: .noBrackets, boolEncoding: .literal),
                                             destination: .queryString)
```

Parameters with mixed value types are best represented by a custom `Encodable` type:

```swift
struct Login: Encodable {
    let email: String
    let password: String
    let rememberMe: Bool
}

AF.request("https://httpbin.org/post", method: .post, parameters: Login(email: "test@test.test", password: "testPassword", rememberMe: true), encoder: JSONParameterEncoder.default)
```

Custom `ParameterEncoding` types should be rewritten as `ParameterEncoder` types, or as a `RequestAdapter` or `requestModifier` when they don't encode parameters.

### `responseJSON` and `JSONResponseSerializer` Removed
`DataRequest.responseJSON`, `DownloadRequest.responseJSON` and `JSONResponseSerializer` have been removed. Use `responseDecodable` and `DecodableResponseSerializer` with a `Decodable` type instead.

```swift
// Alamofire 5
AF.request("https://httpbin.org/get").responseJSON { response in
    if let json = response.value as? [String: Any] {
        print(json["url"] as? String)
    }
}

// Alamofire 6
struct HTTPBinResponse: Decodable {
    let url: String
}

AF.request("https://httpbin.org/get").responseDecodable(of: HTTPBinResponse.self) { response in
    print(response.value?.url)
}
```

When the response structure isn't known ahead of time, use `responseData` and decode the `Data` yourself, for instance with `JSONSerialization`.

### `NetworkReachabilityManager` Removed
`NetworkReachabilityManager`, deprecated by Apple's deprecation of the `SCNetworkReachability` APIs it used, has been removed. Use `NWPathMonitor` from the Network framework to observe network status.

```swift
// Alamofire 5
let manager = NetworkReachabilityManager()
manager?.startListening { status in
    print("Network status: \(status)")
}

// Alamofire 6
import Network

let monitor = NWPathMonitor()
monitor.pathUpdateHandler = { path in
    print("Network status: \(path.status)")
}
monitor.start(queue: .main)
```

To retry requests that failed because the device was offline, use the `OfflineRetrier` interceptor.

```swift
let session = Session(interceptor: .offlineRetrier(maximumWait: .seconds(10)))
```

### `InputStream` APIs Removed
`InputStream` and `OutputStream` aren't `Sendable`, so APIs using them have been removed as part of the move to the Swift 6 language mode.

- `Session.upload(_: InputStream, to:method:headers:interceptor:fileManager:requestModifier:)` and `Session.upload(_: InputStream, with:interceptor:shouldAutomaticallyResume:fileManager:)` have been removed. Upload the data from memory, or write it to a file and upload the file.
- The `UploadRequest.Uploadable.stream` case has been removed. `Uploadable` is now `Sendable` without `@unchecked`.
- `DataStreamRequest.asInputStream(bufferSize:)` has been removed. Use `DataStreamTask`'s `streamingData()` and other `AsyncSequence` APIs, or a `responseStream` handler.
- `EventMonitor`'s `urlSession(_:taskNeedsNewBodyStream:)` and `request(_:didProvideInputStream:)` events have been removed, along with `ClosureEventMonitor`'s `taskNeedNewBodyStream` and `requestDidProvideInputStream` closures.
- `SessionDelegate` no longer implements `urlSession(_:task:needNewBodyStream:)`.

`MultipartFormData`'s `append` APIs that take an `InputStream` remain.

```swift
// Alamofire 5
AF.upload(InputStream(url: fileURL)!, to: "https://httpbin.org/post")

// Alamofire 6
AF.upload(fileURL, to: "https://httpbin.org/post")
```

```swift
// Alamofire 5
let stream = AF.streamRequest("https://httpbin.org/stream/10").asInputStream()

// Alamofire 6
for await stream in AF.streamRequest("https://httpbin.org/stream/10").streamTask().streamingData() {
    if let data = stream.value {
        print(data)
    }
}
```

### `EventMonitor` Events Are Synchronous
`EventMonitor` no longer requires a `queue`. Instead of dispatching each event asynchronously to each monitor's queue, which was `.main` by default, Alamofire now calls events synchronously, in order, on whichever of its internal queues produced them. This removes a dispatch per event per monitor, and monitors receive events before any handlers Alamofire enqueues after them.

- The `queue` requirement has been removed from `EventMonitor`, along with its default `.main` implementation.
- `ClosureEventMonitor`'s `init(queue:)` has been replaced by `init()`.
- `CompositeEventMonitor` no longer has a `queue`.
- `AlamofireNotifications` now posts its notifications on Alamofire's internal queues rather than the main queue.

Monitors must be thread safe and should return quickly. Work that must happen on a particular queue, like updating UI, should be dispatched there by the monitor.

```swift
// Alamofire 5
final class Logger: EventMonitor {
    let queue = DispatchQueue(label: "com.example.logger")

    func requestDidResume(_ request: Request) {
        print("Resuming: \(request)")
    }
}

let monitor = ClosureEventMonitor(queue: .main)
monitor.requestDidFinish = { request in
    statusLabel.text = "Finished"
}

// Alamofire 6
final class Logger: EventMonitor {
    func requestDidResume(_ request: Request) {
        print("Resuming: \(request)")
    }
}

let monitor = ClosureEventMonitor()
monitor.requestDidFinish = { request in
    DispatchQueue.main.async {
        statusLabel.text = "Finished"
    }
}
```

### Foundation's `Progress` Replaced by `Request.Progress`
Alamofire no longer uses Foundation's `Progress`. Progress is now reported as a `Sendable` `Request.Progress` value containing the `completedBytes` and `totalBytes` of the transfer, with `totalBytes` set to `-1` when the size is unknown. It also provides `fractionCompleted`, `isIndeterminate`, and `isFinished`, so code using only those properties is unchanged.

- `ProgressHandler` now receives a `Request.Progress`.
- `Request.uploadProgress` and `Request.downloadProgress` are now `Request.Progress` values rather than Foundation `Progress` instances.
- The `uploadProgress(bufferingPolicy:)` and `downloadProgress(bufferingPolicy:)` streams now produce `Request.Progress` values.

To keep using a Foundation `Progress`, for instance to compose it with other work or bind it to UI, create your own and update it from the reported values. Inside a `Request` subclass or extension, `Progress` now refers to `Request.Progress`, so spell Foundation's type `Foundation.Progress` there.

```swift
// Alamofire 5
AF.download(url)
    .downloadProgress { progress in
        print(progress.completedUnitCount, progress.totalUnitCount)
        progressView.observedProgress = progress
    }

// Alamofire 6
let progress = Progress(totalUnitCount: 0)
progressView.observedProgress = progress

AF.download(url)
    .downloadProgress { transfer in
        print(transfer.completedBytes, transfer.totalBytes)
        progress.totalUnitCount = transfer.totalBytes
        progress.completedUnitCount = transfer.completedBytes
    }
```

### Other Deprecated APIs Removed
- `Session.defaultEventMonitors` has been removed. Use `[AlamofireNotifications()]` directly.
- The `DisabledEvaluator` typealias has been removed. Use `DisabledTrustEvaluator`.
- `SecTrust`'s `af.validate(policy:errorProducer:)` and `af.validate(errorProducer:)` have been removed. Use `af.evaluate(afterApplying:)` and `af.evaluate()`, which throw `AFError`s.
- The Combine `publishDecodable` overloads with an `emptyResponseMethods` parameter have been removed. Use the overloads with the `emptyRequestMethods` parameter.

```swift
// Alamofire 5
try trust.af.validate(policy: policy) { status, result in
    AFError.serverTrustEvaluationFailed(reason: .defaultEvaluationFailed(output: .init(host, trust, status, result)))
}

// Alamofire 6
try trust.af.evaluate(afterApplying: policy)
```

### `Sendable` Changes
- `@preconcurrency` has been removed from all of Alamofire's APIs, so their `@Sendable` closure parameters, such as the handlers passed to `response`, `validate`, `downloadProgress`, and `Adapter`, are now checked strictly. Code compiled in the Swift 6 language mode that passes a closure capturing non-`Sendable` state now gets an error rather than a warning. Capture `Sendable` values instead, or isolate the work to an actor.
- `OfflineRetrier`'s initializers and `offlineRetrier(monitor:maximumWait:isOfflineError:)` now take a `@Sendable` `monitor` autoclosure, since it's called each time a request needs to wait for connectivity.
- `Request.State` and `AuthenticationInterceptor.RefreshWindow` are now `Sendable`.
