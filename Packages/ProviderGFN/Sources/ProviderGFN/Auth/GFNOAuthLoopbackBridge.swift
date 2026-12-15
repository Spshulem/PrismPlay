import Darwin
import Foundation
import os.log
import Synchronization

private nonisolated let loopbackLog = Logger(subsystem: "org.prismplay", category: "GFNLoopback")

/// POSIX `127.0.0.1` loopback HTTP listener on NVIDIA's allowlisted ports (`[2259, 6460, 7119, 8870, 9096]`).
/// When NVIDIA redirects back to `http://localhost:<port>?code=...&state=...`, this listener responds with a `302`
/// to `prismplay://gfn-oauth-callback?<query>` so `ASWebAuthenticationSession` catches it cleanly across iOS, macOS, and visionOS.
public final nonisolated class GFNOAuthLoopbackBridge: @unchecked Sendable {
    public static let allowlistedPorts: [Int] = [2259, 6460, 7119, 8870, 9096]
    public static let customScheme = "prismplay"
    public static let customRedirectPrefix = "prismplay://gfn-oauth-callback"

    private let stateLock = Mutex<BridgeState>(BridgeState())
    private let queue = DispatchQueue(label: "org.prismplay.gfn.oauthloopback", qos: .userInitiated)

    private struct BridgeState: Sendable {
        var listenFD: Int32 = -1
        var isRunning = false
    }

    public init() {}

    deinit {
        stop()
    }

    public func start(expectedState: String) throws -> (port: Int, redirectURI: String) {
        stop()

        for port in Self.allowlistedPorts {
            if let fd = Self.bindDualStackSocket(port: port) ?? Self.bindIPv4Socket(port: port) {
                stateLock.withLock { state in
                    state.listenFD = fd
                    state.isRunning = true
                }

                let capturedFD = fd
                queue.async { [weak self] in
                    self?.acceptLoop(listenFD: capturedFD, expectedState: expectedState)
                }
                loopbackLog.info("GFN OAuth loopback listening on http://localhost:\(port)")
                return (port, "http://localhost:\(port)")
            }
        }

        throw NSError(
            domain: "GFNOAuthLoopbackBridge",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: "Unable to bind any allowlisted NVIDIA OAuth loopback port (2259, 6460, 7119, 8870, 9096)."]
        )
    }

    public func stop() {
        let fd = stateLock.withLock { state -> Int32 in
            state.isRunning = false
            let current = state.listenFD
            state.listenFD = -1
            return current
        }
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
    }

    private func acceptLoop(listenFD: Int32, expectedState: String) {
        let deadline = Date().addingTimeInterval(300)
        while Date() < deadline {
            let stillActive = stateLock.withLock { $0.isRunning && $0.listenFD == listenFD }
            guard stillActive else { return }

            var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
            let pollRes = poll(&pfd, 1, 500)
            if pollRes < 0 {
                if errno == EINTR { continue }
                return
            }
            guard pollRes > 0, (pfd.revents & Int16(POLLIN)) != 0 else { continue }

            let clientFD = accept(listenFD, nil, nil)
            guard clientFD >= 0 else { continue }
            var noSigPipe: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

            guard let query = Self.readQuery(from: clientFD),
                  Self.isMatchingOAuthCallback(query: query, expectedState: expectedState)
            else {
                Self.sendHTTP(clientFD, status: "404 Not Found", extraHeaders: [], body: "")
                close(clientFD)
                continue
            }

            let redirectLocation = "\(Self.customRedirectPrefix)?\(query)"
            Self.sendHTTP(
                clientFD,
                status: "302 Found",
                extraHeaders: [("Location", redirectLocation)],
                body: "<html><body>Sign-in complete. Returning to PrismPlay…</body></html>"
            )
            close(clientFD)
            stop()
            return
        }
        stop()
    }

    public static func isMatchingOAuthCallback(query: String, expectedState: String) -> Bool {
        let params = parseQuery(query)
        if !expectedState.isEmpty, params["state"] != expectedState {
            return false
        }
        let hasCode = !(params["code"] ?? "").isEmpty
        let hasError = !(params["error"] ?? "").isEmpty
        return hasCode || hasError
    }

    public static func parseQuery(_ query: String) -> [String: String] {
        var result: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            result[decodeFormComponent(parts[0])] = decodeFormComponent(parts[1])
        }
        return result
    }

    public static func decodeFormComponent(_ value: String) -> String {
        let spaced = value.replacingOccurrences(of: "+", with: " ")
        return spaced.removingPercentEncoding ?? spaced
    }

    private static func readQuery(from clientFD: Int32) -> String? {
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var buffer = [UInt8](repeating: 0, count: 8192)
        let bytesRead = recv(clientFD, &buffer, buffer.count - 1, 0)
        guard bytesRead > 0 else { return nil }
        let request = String(decoding: buffer.prefix(bytesRead), as: UTF8.self)
        guard let getRange = request.range(of: "GET "),
              let endRange = request[getRange.upperBound...].firstIndex(of: " ")
        else { return nil }
        let rawPath = String(request[getRange.upperBound ..< endRange])
        guard let qIndex = rawPath.firstIndex(of: "?") else { return nil }
        return String(rawPath[rawPath.index(after: qIndex)...])
    }

    private static func sendHTTP(
        _ clientFD: Int32,
        status: String,
        extraHeaders: [(String, String)],
        body: String
    ) {
        var lines = [
            "HTTP/1.1 \(status)",
            "Content-Type: text/html; charset=utf-8",
            "Content-Length: \(body.utf8.count)",
            "Connection: close",
        ]
        for (k, v) in extraHeaders {
            lines.append("\(k): \(v)")
        }
        let headerBlock = lines.joined(separator: "\r\n") + "\r\n\r\n" + body
        headerBlock.withCString { ptr in
            _ = send(clientFD, ptr, strlen(ptr), 0)
        }
    }

    private static func bindDualStackSocket(port: Int) -> Int32? {
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }

        var reuse: Int32 = 1
        var v6Only: Int32 = 0
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &reuse, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &v6Only, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in6()
        addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_port = UInt16(port).bigEndian
        addr.sin6_addr = in6addr_any

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
        guard bindResult == 0, listen(fd, 8) == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    private static func bindIPv4Socket(port: Int) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr = in_addr(s_addr: in_addr_t(INADDR_LOOPBACK).bigEndian)

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0, listen(fd, 8) == 0 else {
            close(fd)
            return nil
        }
        return fd
    }
}
