import Foundation
import Testing
@testable import PrismCore

@Suite("BuildBetter Feedback Client Tests")
struct FeedbackClientTests {
    private func makeTestClient(
        suite: String = "prismplay.test.\(UUID().uuidString)",
        handler: @escaping BuildBetterFeedbackClient.HTTPTransport
    ) -> BuildBetterFeedbackClient {
        BuildBetterFeedbackClient(
            endpoint: URL(string: "https://www.contextlimit.llc/api/prismplay/feedback")!,
            defaultsSuiteName: suite,
            transport: handler
        )
    }

    private func httpResponse(status: Int, url: URL) -> HTTPURLResponse {
        HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
    }

    @Test("Payload encoder trims whitespace, includes diagnostics when present, and omits blanks")
    func payloadEncoding() throws {
        let diag = FeedbackDiagnostics(
            appVersion: "Version 1.0.0 (4)",
            platform: "macOS",
            osVersion: "macOS 26.0.0",
            qualitySummary: "Auto (3840×2160) · 120 Hz · Auto (HEVC Main10 / AV1)"
        )
        let submission = FeedbackSubmission(
            category: .streamingIssue,
            message: "  Frame drops on 120Hz stream  ",
            reporterName: "   ",
            contactEmail: "player@example.com",
            relatedService: "GeForce NOW",
            diagnostics: diag
        )

        let data = try submission.encodePayload()
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: String])

        #expect(json["category"] == "streaming_issue")
        #expect(json["message"] == "Frame drops on 120Hz stream")
        #expect(json["email"] == "player@example.com")
        #expect(json["name"] == nil)
        #expect(json["relatedService"] == "GeForce NOW")
        #expect(json["platform"] == "macOS")
        #expect(json["appVersion"] == "Version 1.0.0 (4)")
        #expect(json["osVersion"] == "macOS 26.0.0")
        #expect(json["qualitySummary"] == "Auto (3840×2160) · 120 Hz · Auto (HEVC Main10 / AV1)")
        #expect(json["subject"] == "[PrismPlay Feedback] Streaming Quality")

        let noDiag = FeedbackSubmission(
            category: .general,
            message: "Great app!"
        )
        let noDiagJson = try #require(try JSONSerialization.jsonObject(with: try noDiag.encodePayload()) as? [String: String])
        #expect(noDiagJson["platform"] == nil)
        #expect(noDiagJson["email"] == nil)
    }

    @Test("HTTP 200 returns sent with recordId and keeps pending queue empty")
    func successfulSubmit() async {
        let suite = "prismplay.test.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let client = makeTestClient(suite: suite) { request in
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let body = Data(#"{"ok":true,"recordId":"9001"}"#.utf8)
            return (body, self.httpResponse(status: 200, url: request.url!))
        }

        let result = await client.submit(
            FeedbackSubmission(category: .featureRequest, message: "Add picture-in-picture mode!")
        )

        #expect(result == .sent(recordId: "9001"))
        #expect(await client.pendingCount() == 0)
    }

    @Test("Validation rejects short message and malformed email without calling transport")
    func localValidation() async {
        let suite = "prismplay.test.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let client = makeTestClient(suite: suite) { _ in
            Issue.record("Transport should not be called when local validation fails")
            throw URLError(.cancelled)
        }

        let shortResult = await client.submit(
            FeedbackSubmission(category: .general, message: "hi")
        )
        if case .validationError = shortResult {
            // Expected
        } else {
            Issue.record("Expected validationError for short message, got \(shortResult)")
        }

        let emailResult = await client.submit(
            FeedbackSubmission(category: .bugReport, message: "Valid feedback body", contactEmail: "not-an-email")
        )
        if case .validationError = emailResult {
            // Expected
        } else {
            Issue.record("Expected validationError for malformed email, got \(emailResult)")
        }
    }

    @Test("HTTP 400 and 429 return server validationError and do not queue offline")
    func clientErrorsDoNotQueue() async {
        let suite = "prismplay.test.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let badClient = makeTestClient(suite: suite) { request in
            let body = Data(#"{"error":"Invalid email"}"#.utf8)
            return (body, self.httpResponse(status: 400, url: request.url!))
        }
        let res400 = await badClient.submit(
            FeedbackSubmission(category: .bugReport, message: "Feedback message here")
        )
        #expect(res400 == .validationError("Invalid email"))
        #expect(await badClient.pendingCount() == 0)

        let throttledClient = makeTestClient(suite: suite) { request in
            let body = Data(#"{"error":"Too many messages, try again later"}"#.utf8)
            return (body, self.httpResponse(status: 429, url: request.url!))
        }
        let res429 = await throttledClient.submit(
            FeedbackSubmission(category: .bugReport, message: "Feedback message here")
        )
        #expect(res429 == .validationError("Too many messages, try again later"))
        #expect(await throttledClient.pendingCount() == 0)
    }

    @Test("Network failures queue submission offline and flushPendingQueue delivers on reconnect")
    func offlineQueueAndFlush() async {
        let suite = "prismplay.test.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let offlineClient = makeTestClient(suite: suite) { _ in
            throw URLError(.notConnectedToInternet)
        }
        let queuedResult = await offlineClient.submit(
            FeedbackSubmission(category: .controllerInput, message: "DualSense triggers felt light in Portal")
        )
        #expect(queuedResult == .queuedOffline)
        #expect(await offlineClient.pendingCount() == 1)

        let onlineClient = makeTestClient(suite: suite) { request in
            let body = Data(#"{"ok":true,"recordId":"42"}"#.utf8)
            return (body, self.httpResponse(status: 200, url: request.url!))
        }
        let flushed = await onlineClient.flushPendingQueue()
        #expect(flushed == 1)
        #expect(await onlineClient.pendingCount() == 0)
    }
}
