import Foundation

public struct HTTPResponse: Sendable {
    public let data: Data
    public let statusCode: Int
    public let headers: [String: String]
    public let finalURL: URL

    public init(data: Data, statusCode: Int, headers: [String: String], finalURL: URL) {
        self.data = data
        self.statusCode = statusCode
        self.headers = headers
        self.finalURL = finalURL
    }
}

public enum HTTPClientError: Error, Sendable {
    case invalidResponse
    case statusCode(Int)
    case statusResponse(HTTPResponse)
}

public protocol HTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> HTTPResponse
}

public final class URLSessionHTTPTransport: HTTPTransport, Sendable {
    public static let strictTLS = URLSessionHTTPTransport(session: .shared)

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func data(for request: URLRequest) async throws -> HTTPResponse {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HTTPClientError.invalidResponse
        }
        return makeResponse(data: data, http: http, fallbackURL: request.url)
    }

    public func downloadToFile(for request: URLRequest, destinationURL: URL) async throws -> HTTPResponse {
        let (tempURL, response) = try await session.download(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HTTPClientError.invalidResponse
        }
        if (200...299).contains(http.statusCode) {
            try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try? FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: tempURL, to: destinationURL)
            return makeResponse(data: Data(), http: http, fallbackURL: request.url)
        } else {
            let errData = (try? Data(contentsOf: tempURL)) ?? Data()
            try? FileManager.default.removeItem(at: tempURL)
            return makeResponse(data: errData, http: http, fallbackURL: request.url)
        }
    }

    public func uploadFile(for request: URLRequest, fromFile fileURL: URL) async throws -> HTTPResponse {
        let (data, response) = try await session.upload(for: request, fromFile: fileURL)
        guard let http = response as? HTTPURLResponse else {
            throw HTTPClientError.invalidResponse
        }
        return makeResponse(data: data, http: http, fallbackURL: request.url)
    }

    private func makeResponse(data: Data, http: HTTPURLResponse, fallbackURL: URL?) -> HTTPResponse {
        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            headers[String(describing: k)] = String(describing: v)
        }
        let finalURL = http.url ?? fallbackURL ?? URL(string: "https://invalid.local")!
        return HTTPResponse(data: data, statusCode: http.statusCode, headers: headers, finalURL: finalURL)
    }
}
