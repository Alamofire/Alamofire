# ``Alamofire``

Elegant HTTP networking in Swift.

## Overview

Alamofire wraps `URLSession` in a ``Session`` that creates ``Request``s, which you configure with headers, parameters,
interceptors, and validation, then serialize into typed responses.

```swift
struct Item: Decodable, Sendable {
    let name: String
}

let items = try await AF.request("https://example.com/items")
    .validate()
    .serializingDecodable([Item].self)
    .value
```

## Topics

### Sessions

- ``Session``
- ``AF``
- ``SessionDelegate``
- ``AFInfo``

### Requests

- ``Request``
- ``DataRequest``
- ``DataStreamRequest``
- ``DownloadRequest``
- ``UploadRequest``
- ``HTTPMethod``
- ``HTTPHeaders``
- ``HTTPHeader``
- ``URLConvertible``
- ``URLRequestConvertible``
- ``UploadConvertible``
- ``UploadableConvertible``
- ``MultipartFormData``

### Parameters

- ``ParameterEncoder``
- ``JSONParameterEncoder``
- ``URLEncodedFormParameterEncoder``
- ``URLEncodedFormEncoder``

### Responses

- ``DataResponse``
- ``DownloadResponse``
- ``AFDataResponse``
- ``AFDownloadResponse``
- ``AFResult``
- ``Empty``
- ``EmptyResponse``

### Response Serialization

- ``ResponseSerializer``
- ``DataResponseSerializerProtocol``
- ``DownloadResponseSerializerProtocol``
- ``DataResponseSerializer``
- ``DecodableResponseSerializer``
- ``StringResponseSerializer``
- ``URLResponseSerializer``
- ``DataDecoder``
- ``DataPreprocessor``
- ``PassthroughPreprocessor``
- ``GoogleXSSIPreprocessor``

### Streaming

- ``DataStreamSerializer``
- ``DecodableStreamSerializer``
- ``PassthroughStreamSerializer``
- ``StringStreamSerializer``
- ``StreamOf``

### Concurrency

- ``DataTask``
- ``DataStreamTask``
- ``DownloadTask``

### Combine

- ``DataResponsePublisher``
- ``DataStreamPublisher``
- ``DownloadResponsePublisher``

### Adapting and Retrying Requests

- ``RequestInterceptor``
- ``RequestAdapter``
- ``RequestRetrier``
- ``RequestAdapterState``
- ``Interceptor``
- ``Adapter``
- ``Retrier``
- ``AdaptHandler``
- ``RetryHandler``
- ``RetryResult``
- ``RetryPolicy``
- ``ConnectionLostRetryPolicy``
- ``OfflineRetrier``
- ``DeflateRequestCompressor``

### Authentication

- ``AuthenticationInterceptor``
- ``Authenticator``
- ``AuthenticationCredential``
- ``AuthenticationError``

### Redirects and Caching

- ``RedirectHandler``
- ``Redirector``
- ``CachedResponseHandler``
- ``ResponseCacher``

### Server Trust

- ``ServerTrustManager``
- ``ServerTrustEvaluating``
- ``DefaultTrustEvaluator``
- ``RevocationTrustEvaluator``
- ``PinnedCertificatesTrustEvaluator``
- ``PublicKeysTrustEvaluator``
- ``CompositeTrustEvaluator``
- ``DisabledTrustEvaluator``

### Monitoring Events

- ``EventMonitor``
- ``CompositeEventMonitor``
- ``ClosureEventMonitor``
- ``AlamofireNotifications``

### Errors

- ``AFError``

### Extensions

- ``AlamofireExtended``
- ``AlamofireExtension``
