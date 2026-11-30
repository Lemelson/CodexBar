import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct CodexResetRedemptionTests {
    @Test(arguments: [
        ("https://chatgpt.com/backend-api/", "/backend-api/wham/rate-limit-reset-credits"),
        ("https://codex.example.test", "/api/codex/rate-limit-reset-credits"),
    ])
    func `uses the raw handle from a fresh scoped inventory and accepts any success body`(
        base: String, path: String) async throws
    {
        let transport = Self.transport { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-access")
            #expect(request.value(forHTTPHeaderField: "ChatGPT-Account-Id") == "workspace-a")
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
            #expect(request.value(forHTTPHeaderField: "User-Agent") == "CodexBar")
            if request.httpMethod == "POST" {
                #expect(request.url?.path == path + "/consume")
                #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
                let data = try #require(request.httpBody)
                let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
                #expect(json["credit_id"] == "synthetic-sooner")
                #expect(json.count == 2)
                let requestID = try #require(json["redeem_request_id"])
                #expect(UUID(uuidString: requestID) != nil)
                return (204, "unexpected schema")
            }
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path == path)
            return (200, Self.inventory)
        }
        try await CodexOAuthUsageFetcher.redeemRateLimitResetCredit(
            accessToken: "synthetic-access",
            accountId: "workspace-a",
            env: ["CODEX_HOME": "/synthetic"],
            configContents: "chatgpt_base_url = \"\(base)\"",
            session: transport)
        #expect(await transport.requests().map(\.httpMethod) == ["GET", "POST"])
    }

    @Test
    func `empty inventory makes no POST`() async {
        let transport = Self.transport { _ in (200, #"{"credits":[],"available_count":0}"#) }
        await #expect(throws: CodexResetRedemptionError.noCredit) {
            try await CodexOAuthUsageFetcher.redeemRateLimitResetCredit(
                accessToken: "synthetic-access", accountId: nil, env: ["CODEX_HOME": "/synthetic"],
                session: transport)
        }
        #expect(await transport.requests().map(\.httpMethod) == ["GET"])
    }

    @Test(arguments: [401, 429, 409, 503])
    func `POST errors keep only HTTP status and do not retry`(code: Int) async {
        let transport = Self.transport { request in
            request.httpMethod == "GET" ? (200, Self.inventory) : (code, "synthetic-secret")
        }
        let expected: CodexResetRedemptionError = code >= 500 ? .unconfirmed : .rejected(code)
        await #expect(throws: expected) {
            try await CodexOAuthUsageFetcher.redeemRateLimitResetCredit(
                accessToken: "synthetic-access", accountId: nil, env: ["CODEX_HOME": "/synthetic"],
                session: transport)
        }
        #expect(await transport.requests().map(\.httpMethod) == ["GET", "POST"])
    }

    private static let inventory = """
    {"available_count":2,"credits":[
      {"id":"synthetic-later","status":"available","reset_type":"codex_rate_limits",
       "granted_at":"2026-01-01T00:00:00Z","expires_at":null},
      {"id":"synthetic-expired","status":"available","reset_type":"codex_rate_limits",
       "granted_at":"2020-01-01T00:00:00Z","expires_at":"2020-01-02T00:00:00Z"},
      {"id":"synthetic-sooner","status":"available","reset_type":"codex_rate_limits",
       "granted_at":"2026-01-01T00:00:00Z","expires_at":"2099-01-01T00:00:00Z"}
    ]}
    """

    private static func transport(
        _ respond: @escaping @Sendable (URLRequest) throws -> (Int, String)) -> ProviderHTTPTransportStub
    {
        ProviderHTTPTransportStub { request in
            let (status, body) = try respond(request)
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            return (Data(body.utf8), response)
        }
    }
}
