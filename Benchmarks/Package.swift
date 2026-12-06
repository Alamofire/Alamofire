// swift-tools-version: 6.4
//
//  Package.swift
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

// Alamofire's benchmarks, a separate package so the library doesn't depend on package-benchmark. From this directory:
//
//     swift package --disable-sandbox benchmark

import PackageDescription

let package = Package(name: "AlamofireBenchmarks",
                      platforms: [.macOS(.v13)],
                      dependencies: [.package(path: ".."),
                                     .package(url: "https://github.com/ordo-one/package-benchmark", from: "1.40.0")],
                      targets: [.executableTarget(name: "AlamofireBenchmarks",
                                                  dependencies: [.product(name: "Alamofire", package: "Alamofire"),
                                                                 .product(name: "Benchmark", package: "package-benchmark")],
                                                  path: "Benchmarks/AlamofireBenchmarks",
                                                  plugins: [.plugin(name: "BenchmarkPlugin", package: "package-benchmark")])],
                      swiftLanguageModes: [.v6])
