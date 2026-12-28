import Foundation

struct HTTPRequest {
    let method: String
    let rawTarget: String
    let path: String
    let queryItems: [String: String]
    let headers: [String: String]
    let body: Data

    func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    var cookies: [String: String] {
        guard let cookieHeader = header("cookie") else { return [:] }
        var result: [String: String] = [:]
        for pair in cookieHeader.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            if parts.count == 2 {
                let key = parts[0].trimmingCharacters(in: .whitespaces)
                let value = parts[1].trimmingCharacters(in: .whitespaces)
                result[key] = value
            }
        }
        return result
    }

    static func parse(headerData: Data, bodyData: Data) -> HTTPRequest? {
        guard let headerString = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let tokens = requestLine.split(separator: " ")
        guard tokens.count >= 2 else { return nil }

        let method = String(tokens[0]).uppercased()
        let rawTarget = String(tokens[1])

        let components = URLComponents(string: "http://localhost" + rawTarget)
        let path = components?.path ?? rawTarget
        var queryItems: [String: String] = [:]
        for item in components?.queryItems ?? [] {
            queryItems[item.name] = item.value ?? ""
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colonIndex = line.firstIndex(of: ":") {
                let name = String(line[..<colonIndex]).trimmingCharacters(in: .whitespaces).lowercased()
                let value = String(line[line.index(after: colonIndex)...]).trimmingCharacters(in: .whitespaces)
                headers[name] = value
            }
        }

        return HTTPRequest(
            method: method,
            rawTarget: rawTarget,
            path: path,
            queryItems: queryItems,
            headers: headers,
            body: bodyData
        )
    }
}

struct HTTPResponse {
    let statusCode: Int
    let reason: String
    var headers: [String: String]
    let body: Data

    static func json<T: Encodable>(_ value: T, status: Int = 200, reason: String = "OK", extraHeaders: [String: String] = [:]) -> HTTPResponse {
        let encoder = JSONEncoder()
        let data = (try? encoder.encode(value)) ?? Data("{}".utf8)
        var headers: [String: String] = [
            "Content-Type": "application/json; charset=utf-8",
            "Cache-Control": "no-store"
        ]
        for (k, v) in extraHeaders { headers[k] = v }
        return HTTPResponse(statusCode: status, reason: reason, headers: headers, body: data)
    }

    static func error(_ message: String, status: Int = 400, reason: String = "Bad Request") -> HTTPResponse {
        json(["error": message], status: status, reason: reason)
    }

    static func text(_ value: String, status: Int = 200, reason: String = "OK", contentType: String = "text/plain; charset=utf-8") -> HTTPResponse {
        HTTPResponse(
            statusCode: status,
            reason: reason,
            headers: ["Content-Type": contentType],
            body: Data(value.utf8)
        )
    }

    func serializeHeaders(contentLength: Int64) -> Data {
        var response = "HTTP/1.1 \(statusCode) \(reason)\r\n"
        var allHeaders = headers
        allHeaders["Content-Length"] = "\(contentLength)"
        allHeaders["Connection"] = "close"
        allHeaders["X-Content-Type-Options"] = "nosniff"
        for (k, v) in allHeaders {
            response += "\(k): \(v)\r\n"
        }
        response += "\r\n"
        return Data(response.utf8)
    }
}
