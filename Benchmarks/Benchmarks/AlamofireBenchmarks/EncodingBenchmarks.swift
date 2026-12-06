//
//  EncodingBenchmarks.swift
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

import Alamofire
import Benchmark
import Foundation

struct Order: Encodable, Sendable {
    struct Item: Encodable, Sendable {
        let id: Int
        let name: String
        let tags: [String]
        let price: Double
    }

    let id: UUID
    let customer: String
    let isGift: Bool
    let placedAt: Date
    let items: [Item]
    let notes: String?

    static func make(itemCount: Int) -> Order {
        Order(id: UUID(uuidString: "D2E9E261-0428-48C6-A483-07B3473E499C")!,
              customer: "Jane Appleseed",
              isGift: true,
              placedAt: Date(timeIntervalSince1970: 1_800_000_000),
              items: (0..<itemCount).map { Item(id: $0, name: "Item \($0) & more", tags: ["a", "b c"], price: 9.99) },
              notes: "Leave at the door, please.")
    }
}

func registerFormEncoderBenchmarks() {
    for (name, order) in [("Small", Order.make(itemCount: 1)), ("Large", Order.make(itemCount: 100))] {
        let encoder = URLEncodedFormEncoder()
        Benchmark("URLEncodedFormEncoder/\(name)") { benchmark in
            for _ in benchmark.scaledIterations {
                try blackHole(encoder.encode(order) as String)
            }
        }
    }
}

func registerParameterEncoderBenchmarks() {
    let request = URLRequest(url: URL(string: "https://example.com/orders")!)
    var post = request
    post.method = .post
    let order = Order.make(itemCount: 10)

    Benchmark("ParameterEncoder/URLEncodedFormQuery") { benchmark in
        for _ in benchmark.scaledIterations {
            try blackHole(URLEncodedFormParameterEncoder.default.encode(order, into: request))
        }
    }
    Benchmark("ParameterEncoder/URLEncodedFormBody") { benchmark in
        for _ in benchmark.scaledIterations {
            try blackHole(URLEncodedFormParameterEncoder.default.encode(order, into: post))
        }
    }
    Benchmark("ParameterEncoder/JSON") { benchmark in
        for _ in benchmark.scaledIterations {
            try blackHole(JSONParameterEncoder.default.encode(order, into: post))
        }
    }
}

func registerHTTPHeadersBenchmarks() {
    let pairs = (0..<20).map { ("X-Header-\($0)", "Value \($0)") }

    Benchmark("HTTPHeaders/Build") { benchmark in
        for _ in benchmark.scaledIterations {
            var headers = HTTPHeaders()
            for (name, value) in pairs {
                headers.add(name: name, value: value)
            }
            blackHole(headers)
        }
    }

    let headers = HTTPHeaders(pairs.map { HTTPHeader(name: $0.0, value: $0.1) })
    Benchmark("HTTPHeaders/CaseInsensitiveLookup") { benchmark in
        for _ in benchmark.scaledIterations {
            blackHole(headers["x-header-19"])
        }
    }
    Benchmark("HTTPHeaders/Dictionary") { benchmark in
        for _ in benchmark.scaledIterations {
            blackHole(headers.dictionary)
        }
    }
}

func registerMultipartFormDataBenchmarks() {
    let fields = (0..<10).map { ("field\($0)", Data("value \($0)".utf8)) }
    let file = Data(repeating: 0xA5, count: 1_000_000)

    Benchmark("MultipartFormData/Fields") { benchmark in
        for _ in benchmark.scaledIterations {
            let form = MultipartFormData(boundary: "alamofire.boundary.benchmark")
            for (name, value) in fields {
                form.append(value, withName: name)
            }
            try blackHole(form.encode())
        }
    }
    Benchmark("MultipartFormData/1MBFile") { benchmark in
        for _ in benchmark.scaledIterations {
            let form = MultipartFormData(boundary: "alamofire.boundary.benchmark")
            form.append(file, withName: "file", fileName: "file.bin", mimeType: "application/octet-stream")
            try blackHole(form.encode())
        }
    }
}
