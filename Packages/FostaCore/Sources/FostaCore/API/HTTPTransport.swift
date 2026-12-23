import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPStreamResponse: Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let stream: AsyncThrowingStream<Data, Error>

    public init(statusCode: Int, headers: [String: String], stream: AsyncThrowingStream<Data, Error>) {
        self.statusCode = statusCode
        self.headers = headers
        self.stream = stream
    }
}

public struct HTTPDataResponse: Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let data: Data

    public init(statusCode: Int, headers: [String: String], data: Data) {
        self.statusCode = statusCode
        self.headers = headers
        self.data = data
    }
}

public protocol HTTPTransporting: Sendable {
    func data(for request: URLRequest) async throws -> HTTPDataResponse
    func stream(for request: URLRequest) async throws -> HTTPStreamResponse
}

/// Real `URLSession` transport supporting true incremental streaming on both iOS/macOS (`URLSession.bytes`)
/// and Linux (`URLSessionDataDelegate`).
public final class URLSessionHTTPTransport: HTTPTransporting, @unchecked Sendable {
    private let session: URLSession

    public init(configuration: URLSessionConfiguration = .default) {
        let config = configuration
        #if canImport(Darwin)
        config.waitsForConnectivity = false
        #endif
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    private static func stringifyHeaders(_ raw: [AnyHashable: Any]) -> [String: String] {
        var map: [String: String] = [:]
        for (k, v) in raw {
            map[String(describing: k)] = String(describing: v)
        }
        return map
    }

    public func data(for request: URLRequest) async throws -> HTTPDataResponse {
        let (data, response) = try await performDataTask(request)
        guard let http = response as? HTTPURLResponse else {
            throw FostaAPIError.networkUnavailable(message: "Phản hồi không phải HTTP hợp lệ.")
        }
        return HTTPDataResponse(statusCode: http.statusCode, headers: Self.stringifyHeaders(http.allHeaderFields), data: data)
    }

    public func stream(for request: URLRequest) async throws -> HTTPStreamResponse {
        #if canImport(Darwin)
        let (asyncBytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw FostaAPIError.networkUnavailable(message: "Phản hồi không phải HTTP hợp lệ.")
        }

        let dataStream = AsyncThrowingStream<Data, Error> { continuation in
            let task = Task {
                do {
                    var chunk = Data()
                    chunk.reserveCapacity(4096)
                    for try await byte in asyncBytes {
                        chunk.append(byte)
                        // Flush on newline for ultra-low-latency SSE delivery or when buffer hits 2KB
                        if byte == 0x0A || chunk.count >= 2048 {
                            continuation.yield(chunk)
                            chunk.removeAll(keepingCapacity: true)
                        }
                    }
                    if !chunk.isEmpty {
                        continuation.yield(chunk)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
        return HTTPStreamResponse(statusCode: http.statusCode, headers: Self.stringifyHeaders(http.allHeaderFields), stream: dataStream)
        #else
        return try await linuxStream(for: request)
        #endif
    }

    private func performDataTask(_ request: URLRequest) async throws -> (Data, URLResponse) {
        #if canImport(Darwin)
        return try await session.data(for: request)
        #else
        return try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, let response {
                    continuation.resume(returning: (data, response))
                } else {
                    continuation.resume(throwing: FostaAPIError.networkUnavailable(message: "Không nhận được dữ liệu phản hồi."))
                }
            }
            task.resume()
        }
        #endif
    }

    #if !canImport(Darwin)
    private func linuxStream(for request: URLRequest) async throws -> HTTPStreamResponse {
        final class Delegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
            var responseContinuation: CheckedContinuation<HTTPStreamResponse, Error>?
            var streamContinuation: AsyncThrowingStream<Data, Error>.Continuation?
            var didResumeResponse = false
            weak var dataTask: URLSessionDataTask?
            let lock = NSLock()

            func urlSession(
                _ session: URLSession,
                dataTask: URLSessionDataTask,
                didReceive response: URLResponse,
                completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
            ) {
                lock.lock()
                defer { lock.unlock() }
                guard let http = response as? HTTPURLResponse else {
                    if !didResumeResponse {
                        didResumeResponse = true
                        responseContinuation?.resume(throwing: FostaAPIError.networkUnavailable(message: "Invalid HTTP response"))
                    }
                    completionHandler(.cancel)
                    return
                }

                let stream = AsyncThrowingStream<Data, Error> { continuation in
                    self.streamContinuation = continuation
                    continuation.onTermination = { [weak dataTask] _ in
                        dataTask?.cancel()
                    }
                }
                if !didResumeResponse {
                    didResumeResponse = true
                    responseContinuation?.resume(returning: HTTPStreamResponse(
                        statusCode: http.statusCode,
                        headers: URLSessionHTTPTransport.stringifyHeaders(http.allHeaderFields),
                        stream: stream
                    ))
                }
                completionHandler(.allow)
            }

            func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
                lock.lock()
                let cont = streamContinuation
                lock.unlock()
                cont?.yield(data)
            }

            func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
                lock.lock()
                let respCont = responseContinuation
                let sCont = streamContinuation
                let resumed = didResumeResponse
                didResumeResponse = true
                lock.unlock()

                if let error {
                    if !resumed {
                        respCont?.resume(throwing: error)
                    } else {
                        sCont?.finish(throwing: error)
                    }
                } else {
                    sCont?.finish()
                }
            }
        }

        let delegate = Delegate()
        let streamSession = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        return try await withCheckedThrowingContinuation { continuation in
            delegate.responseContinuation = continuation
            let task = streamSession.dataTask(with: request)
            delegate.dataTask = task
            task.resume()
        }
    }
    #endif
}
