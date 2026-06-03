//
//  OrcaDesktopClientTests.swift
//  leanring-buddyTests
//
//  Verifies the desktop Orca auth path mirrors the PWA PIN session flow.
//

import Foundation
import Testing
@testable import leanring_buddy

@MainActor
struct OrcaDesktopClientTests {

    @Test func realtimeSessionSignsInWithSharedPINAndUsesReturnedBearerToken() async throws {
        let userDefaultsSuiteName = "OrcaDesktopClientTests.\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: userDefaultsSuiteName))
        userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        userDefaults.set("6301", forKey: "OrcaSharedPIN")

        final class RequestLog {
            var sawLogin = false
            var realtimeAuthorizationHeader: String?
        }

        let requestLog = RequestLog()
        OrcaDesktopClientMockURLProtocol.requestHandler = { request in
            switch request.url?.path {
            case "/api/auth/login":
                requestLog.sawLogin = true
                #expect(request.httpMethod == "POST")
                #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
                let body = try #require(request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
                #expect(body.contains("\"pin\":\"6301\""))
                return OrcaDesktopClientMockURLProtocol.jsonResponse(
                    statusCode: 200,
                    body: [
                        "ok": true,
                        "email": "greg@revopsglobal.com",
                        "sessionToken": "desktop-session-token",
                    ]
                )

            case "/api/realtime-session":
                requestLog.realtimeAuthorizationHeader = request.value(forHTTPHeaderField: "Authorization")
                return OrcaDesktopClientMockURLProtocol.jsonResponse(
                    statusCode: 200,
                    body: [
                        "client_secret": "realtime-client-secret",
                        "openai_session_id": "openai-session-id",
                        "model": "gpt-realtime",
                        "session_update": ["voice": "alloy"],
                    ]
                )

            default:
                return OrcaDesktopClientMockURLProtocol.jsonResponse(
                    statusCode: 404,
                    body: ["error": "unexpected route"]
                )
            }
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OrcaDesktopClientMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = OrcaDesktopClient(
            baseURLString: "https://orca.test",
            session: session,
            userDefaults: userDefaults
        )

        let realtimeSession = try await client.fetchRealtimeSession()

        #expect(requestLog.sawLogin)
        #expect(requestLog.realtimeAuthorizationHeader == "Bearer desktop-session-token")
        #expect(userDefaults.string(forKey: "OrcaSessionBearerToken") == "desktop-session-token")
        #expect(realtimeSession.clientSecret == "realtime-client-secret")
    }
}

private final class OrcaDesktopClientMockURLProtocol: URLProtocol {
    typealias Response = (HTTPURLResponse, Data)
    static var requestHandler: ((URLRequest) throws -> Response)?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let requestHandler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: NSError(
                domain: "OrcaDesktopClientMockURLProtocol",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "No request handler configured."]
            ))
            return
        }

        do {
            let (response, data) = try requestHandler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    static func jsonResponse(statusCode: Int, body: [String: Any]) throws -> Response {
        let data = try JSONSerialization.data(withJSONObject: body)
        let response = HTTPURLResponse(
            url: URL(string: "https://orca.test")!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        return (response, data)
    }
}
