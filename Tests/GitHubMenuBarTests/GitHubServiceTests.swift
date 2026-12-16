import XCTest
@testable import GitHubMenuBar

/// Tests for fetching review requests: the searches a set of filters produces, the single
/// request the app sends, and how a response from GitHub becomes the list in the menu.
///
/// No test here reaches the network or runs `gh`. The service gets a stand-in transport that
/// returns a canned response and a stand-in for the credentials `gh` would provide.
final class GitHubServiceTests: XCTestCase {

    // MARK: - Searches

    func testDefaultProfileSearchesForOpenAndDraftAndExcludesBots() {
        let filters = PRFilters(
            statuses: [.open, .draft],
            reviewDecisions: Set(ReviewDecision.allCases),
            repositories: nil,
            authors: .init(mode: .blacklist, names: ["dependabot[bot]", "dependabot"])
        )

        XCTAssertEqual(GitHubService.searchQueries(for: filters), [
            "type:pr review-requested:@me is:draft is:open -author:dependabot -author:dependabot[bot] sort:created-desc",
            "type:pr review-requested:@me is:open draft:false -author:dependabot -author:dependabot[bot] sort:created-desc"
        ])
    }

    func testEveryStatusGetsItsOwnSearch() {
        XCTAssertEqual(GitHubService.searchQueries(for: filters(statuses: [.open, .draft, .merged, .closed])), [
            "type:pr review-requested:@me is:draft is:open sort:created-desc",
            "type:pr review-requested:@me is:draft is:merged sort:created-desc",
            "type:pr review-requested:@me is:draft is:closed is:unmerged sort:created-desc",
            "type:pr review-requested:@me is:open draft:false sort:created-desc",
            "type:pr review-requested:@me is:merged sort:created-desc",
            "type:pr review-requested:@me is:closed is:unmerged sort:created-desc"
        ])
    }

    func testDraftSearchesCoverOnlyTheOtherEnabledStatuses() {
        // Closed drafts must not appear unless Closed is enabled, and open drafts must not
        // appear here because Open is disabled.
        XCTAssertEqual(GitHubService.searchQueries(for: filters(statuses: [.draft, .closed])), [
            "type:pr review-requested:@me is:draft is:closed is:unmerged sort:created-desc",
            "type:pr review-requested:@me is:closed is:unmerged sort:created-desc"
        ])

        // Draft alone means open drafts.
        XCTAssertEqual(GitHubService.searchQueries(for: filters(statuses: [.draft])), [
            "type:pr review-requested:@me is:draft is:open sort:created-desc"
        ])
    }

    func testWhitelistsBecomePositiveTerms() {
        let filters = PRFilters(
            statuses: [.open],
            reviewDecisions: Set(ReviewDecision.allCases),
            repositories: .init(mode: .whitelist, names: ["b/two", "a/one"]),
            authors: .init(mode: .whitelist, names: ["zed"])
        )

        XCTAssertEqual(GitHubService.searchQueries(for: filters), [
            "type:pr review-requested:@me is:open draft:false repo:a/one repo:b/two author:zed sort:created-desc"
        ])
    }

    // MARK: - Fetching

    func testRefreshIsOneRequestCarryingEverySearch() async throws {
        let log = RequestLog()
        let service = GitHubService(
            transport: { request in
                log.record(request)
                return (Data(Self.twoSearchResponse.utf8), Self.response(200, to: request))
            },
            credentials: { _ in GitHubCredentials(host: "github.com", token: "test-token") }
        )

        _ = try await service.fetchReviewRequests(filters: filters(statuses: [.open, .draft]))

        XCTAssertEqual(log.requests.count, 1)
        let request = try XCTUnwrap(log.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://api.github.com/graphql")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "bearer test-token")

        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["variables"] as? [String: String], [
            "q0": "type:pr review-requested:@me is:draft is:open sort:created-desc",
            "q1": "type:pr review-requested:@me is:open draft:false sort:created-desc"
        ])
        let document = try XCTUnwrap(body["query"] as? String)
        XCTAssertTrue(document.contains("s0: search(query: $q0"))
        XCTAssertTrue(document.contains("s1: search(query: $q1"))
    }

    func testResponseBecomesOneListNewestFirstWithoutDuplicates() async throws {
        let service = self.service(answering: Self.twoSearchResponse)

        let result = try await service.fetchReviewRequests(filters: filters(statuses: [.open, .draft]))

        // #15233 is in both searches and must appear once. The null and empty results are skipped.
        XCTAssertEqual(result.pullRequests.map(\.number), [15372, 15301, 15233, 15120])
        XCTAssertTrue(result.hasMore, "the second search reported another page")

        let bump = try XCTUnwrap(result.pullRequests.first { $0.number == 15233 })
        XCTAssertEqual(bump.repository.nameWithOwner, "cli/cli")
        XCTAssertEqual(bump.author.login, "dependabot")
        XCTAssertEqual(bump.assignees.map(\.login), ["babakks", "BagToad"])
        XCTAssertEqual(bump.commentsCount, 4)
        XCTAssertEqual(bump.state, "OPEN")
        XCTAssertEqual(bump.reviewDecision, "REVIEW_REQUIRED")
        XCTAssertEqual(bump.createdAt, ISO8601DateFormatter().date(from: "2026-12-04T14:02:14Z"))
    }

    func testPullRequestFromDeletedAccountIsKept() async throws {
        let service = self.service(answering: Self.twoSearchResponse)

        let result = try await service.fetchReviewRequests(filters: filters(statuses: [.open, .draft]))

        let orphan = try XCTUnwrap(result.pullRequests.first { $0.number == 15301 })
        XCTAssertEqual(orphan.author.login, "ghost")
        XCTAssertTrue(orphan.isDraft)
    }

    func testExcludedReviewDecisionsAreLeftOut() async throws {
        let service = self.service(answering: Self.twoSearchResponse)
        var filters = filters(statuses: [.open, .draft])
        // #15372 is approved and #15301 has no review decision.
        filters.reviewDecisions = [.reviewRequired, .changesRequested]

        let result = try await service.fetchReviewRequests(filters: filters)

        XCTAssertEqual(result.pullRequests.map(\.number), [15233, 15120])
    }

    func testNoReviewRequests() async throws {
        let service = self.service(answering: Self.emptyResponse)

        let result = try await service.fetchReviewRequests(filters: filters(statuses: [.open, .draft, .merged, .closed]))

        XCTAssertTrue(result.pullRequests.isEmpty)
        XCTAssertFalse(result.hasMore)
    }

    func testNoEnabledStatusesAsksNothing() async throws {
        let log = RequestLog()
        let service = GitHubService(
            transport: { request in
                log.record(request)
                return (Data(Self.emptyResponse.utf8), Self.response(200, to: request))
            },
            credentials: { _ in
                XCTFail("gh should not be asked for a token when there is nothing to fetch")
                return GitHubCredentials(host: "github.com", token: "unused")
            }
        )

        let result = try await service.fetchReviewRequests(filters: filters(statuses: []))

        XCTAssertTrue(result.pullRequests.isEmpty)
        XCTAssertTrue(log.requests.isEmpty)
    }

    // MARK: - Credentials

    func testRejectedTokenIsReadFromGhAgainAndTheRequestRetried() async throws {
        let log = RequestLog()
        let service = GitHubService(
            transport: { request in
                log.record(request)
                let accepted = request.value(forHTTPHeaderField: "Authorization") == "bearer new-token"
                return accepted
                    ? (Data(Self.twoSearchResponse.utf8), Self.response(200, to: request))
                    : (Data(Self.badCredentialsResponse.utf8), Self.response(401, to: request))
            },
            credentials: { forceRefresh in
                GitHubCredentials(host: "github.com", token: forceRefresh ? "new-token" : "old-token")
            }
        )

        let result = try await service.fetchReviewRequests(filters: filters(statuses: [.open]))

        XCTAssertEqual(result.pullRequests.count, 4)
        XCTAssertEqual(
            log.requests.map { $0.value(forHTTPHeaderField: "Authorization") },
            ["bearer old-token", "bearer new-token"]
        )
    }

    func testTokenRejectedTwiceReportsNotAuthenticated() async {
        let log = RequestLog()
        let service = GitHubService(
            transport: { request in
                log.record(request)
                return (Data(Self.badCredentialsResponse.utf8), Self.response(401, to: request))
            },
            credentials: { _ in GitHubCredentials(host: "github.com", token: "revoked") }
        )

        await assertFetchThrows(service) { error in
            guard case AppError.ghNotAuthenticated = error else {
                return XCTFail("expected ghNotAuthenticated, got \(error)")
            }
        }
        XCTAssertEqual(log.requests.count, 2, "one retry, not a loop")
    }

    func testHostIsChosenByGhsRule() {
        let githubOnly = """
        github.com:
            users:
                octocat:
            git_protocol: https
            user: octocat
        """
        let enterpriseOnly = githubOnly.replacingOccurrences(of: "github.com:", with: "github.example.com:")
        let both = githubOnly + "\n" + enterpriseOnly

        XCTAssertEqual(GitHubCLI.defaultHost(environment: [:], loginFile: nil), "github.com")
        XCTAssertEqual(GitHubCLI.defaultHost(environment: [:], loginFile: githubOnly), "github.com")
        XCTAssertEqual(GitHubCLI.defaultHost(environment: [:], loginFile: enterpriseOnly), "github.example.com")
        XCTAssertEqual(GitHubCLI.defaultHost(environment: [:], loginFile: both), "github.com")
        XCTAssertEqual(
            GitHubCLI.defaultHost(environment: ["GH_HOST": "acme.ghe.com"], loginFile: githubOnly),
            "acme.ghe.com"
        )
    }

    func testEnterpriseHostsUseTheirOwnEndpoint() {
        XCTAssertEqual(
            GitHubCredentials(host: "github.com", token: "t").graphQLEndpoint?.absoluteString,
            "https://api.github.com/graphql"
        )
        XCTAssertEqual(
            GitHubCredentials(host: "acme.ghe.com", token: "t").graphQLEndpoint?.absoluteString,
            "https://api.acme.ghe.com/graphql"
        )
        XCTAssertEqual(
            GitHubCredentials(host: "github.example.com", token: "t").graphQLEndpoint?.absoluteString,
            "https://github.example.com/api/graphql"
        )
    }

    // MARK: - Failures

    func testBeingOfflineIsANetworkErrorNotAnAuthenticationError() async {
        let service = GitHubService(
            transport: { _ in throw URLError(.notConnectedToInternet) },
            credentials: { _ in GitHubCredentials(host: "github.com", token: "test-token") }
        )

        await assertFetchThrows(service) { error in
            guard case AppError.network = error else {
                return XCTFail("expected a network error, got \(error)")
            }
        }
    }

    func testCancelledRequestIsCancellationNotAnError() async {
        let service = GitHubService(
            transport: { _ in throw URLError(.cancelled) },
            credentials: { _ in GitHubCredentials(host: "github.com", token: "test-token") }
        )

        await assertFetchThrows(service) { error in
            XCTAssertTrue(error is CancellationError, "got \(error)")
        }
    }

    func testGraphQLErrorIsReportedWithGitHubsMessage() async {
        let service = self.service(answering: Self.graphQLErrorResponse)

        await assertFetchThrows(service) { error in
            guard case AppError.apiError(let message) = error else {
                return XCTFail("expected an API error, got \(error)")
            }
            XCTAssertEqual(message, "Field 'nope' doesn't exist on type 'SearchResultItemConnection'")
        }
    }

    func testHTTPFailureIsReportedWithStatusAndGitHubsMessage() async {
        let service = self.service(
            answering: #"{"message": "API rate limit exceeded for user ID 1.", "documentation_url": "https://docs.github.com"}"#,
            status: 403
        )

        await assertFetchThrows(service) { error in
            guard case AppError.apiError(let message) = error else {
                return XCTFail("expected an API error, got \(error)")
            }
            XCTAssertEqual(message, "HTTP 403: API rate limit exceeded for user ID 1.")
        }
    }

    func testUnreadableResponseIsADecodingError() async {
        let service = self.service(answering: "<html>Bad gateway</html>")

        await assertFetchThrows(service) { error in
            guard case AppError.decodingError = error else {
                return XCTFail("expected a decoding error, got \(error)")
            }
        }
    }

    // MARK: - Helpers

    private func filters(statuses: Set<PRStatus>) -> PRFilters {
        PRFilters(
            statuses: statuses,
            reviewDecisions: Set(ReviewDecision.allCases),
            repositories: nil,
            authors: nil
        )
    }

    private func service(answering body: String, status: Int = 200) -> GitHubService {
        GitHubService(
            transport: { request in (Data(body.utf8), Self.response(status, to: request)) },
            credentials: { _ in GitHubCredentials(host: "github.com", token: "test-token") }
        )
    }

    private func assertFetchThrows(
        _ service: GitHubService,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ check: (Error) -> Void
    ) async {
        do {
            _ = try await service.fetchReviewRequests(filters: filters(statuses: [.open]))
            XCTFail("expected the fetch to throw", file: file, line: line)
        } catch {
            check(error)
        }
    }

    private static func response(_ status: Int, to request: URLRequest) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
    }

    /// Collects the requests a service sends.
    private final class RequestLog: @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [URLRequest] = []

        func record(_ request: URLRequest) {
            lock.withLock { recorded.append(request) }
        }

        var requests: [URLRequest] {
            lock.withLock { recorded }
        }
    }

    // MARK: - Responses

    /// A response with two searches, in the shape GitHub returned for this app's query on
    /// 2026-12-16 against cli/cli. Edited by hand so that it holds the cases that matter:
    /// #15233 appears in both searches, #15301 has no author (GitHub's schema allows that for
    /// a deleted account), and the first search includes a null result and an empty object
    /// (what GitHub returns for a result that is not a pull request).
    private static let twoSearchResponse = """
    {
      "data": {
        "s0": {
          "pageInfo": { "hasNextPage": false },
          "nodes": [
            {
              "id": "PR_kwDODKw3uc8AAAABUKPk8A",
              "number": 15233,
              "title": "chore(deps): Bump charm.land/glamour/v2 from 2.0.2 to 2.1.0",
              "url": "https://github.com/cli/cli/pull/15233",
              "state": "OPEN",
              "isDraft": false,
              "reviewDecision": "REVIEW_REQUIRED",
              "createdAt": "2026-12-04T14:02:14Z",
              "repository": { "nameWithOwner": "cli/cli" },
              "author": { "login": "dependabot" },
              "assignees": { "nodes": [ { "login": "babakks" }, { "login": "BagToad" } ] },
              "comments": { "totalCount": 4 }
            },
            null,
            {},
            {
              "id": "PR_kwDODKw3uc8AAAABVExample1",
              "number": 15301,
              "title": "Draft: rework pager handling",
              "url": "https://github.com/cli/cli/pull/15301",
              "state": "OPEN",
              "isDraft": true,
              "reviewDecision": null,
              "createdAt": "2026-12-10T09:30:00Z",
              "repository": { "nameWithOwner": "cli/cli" },
              "author": null,
              "assignees": { "nodes": [] },
              "comments": { "totalCount": 0 }
            }
          ]
        },
        "s1": {
          "pageInfo": { "hasNextPage": true },
          "nodes": [
            {
              "id": "PR_kwDODKw3uc8AAAABXeBFHA",
              "number": 15372,
              "title": "chore(deps): Bump semver from 7.8.5 to 7.8.6 in /evals",
              "url": "https://github.com/cli/cli/pull/15372",
              "state": "OPEN",
              "isDraft": false,
              "reviewDecision": "APPROVED",
              "createdAt": "2026-12-16T16:59:25Z",
              "repository": { "nameWithOwner": "cli/cli" },
              "author": { "login": "dependabot" },
              "assignees": { "nodes": [] },
              "comments": { "totalCount": 0 }
            },
            {
              "id": "PR_kwDODKw3uc8AAAABUKPk8A",
              "number": 15233,
              "title": "chore(deps): Bump charm.land/glamour/v2 from 2.0.2 to 2.1.0",
              "url": "https://github.com/cli/cli/pull/15233",
              "state": "OPEN",
              "isDraft": false,
              "reviewDecision": "REVIEW_REQUIRED",
              "createdAt": "2026-12-04T14:02:14Z",
              "repository": { "nameWithOwner": "cli/cli" },
              "author": { "login": "dependabot" },
              "assignees": { "nodes": [ { "login": "babakks" }, { "login": "BagToad" } ] },
              "comments": { "totalCount": 4 }
            },
            {
              "id": "PR_kwDODKw3uc8AAAABVExample2",
              "number": 15120,
              "title": "Fix panic when listing an empty project",
              "url": "https://github.com/cli/cli/pull/15120",
              "state": "OPEN",
              "isDraft": false,
              "reviewDecision": "CHANGES_REQUESTED",
              "createdAt": "2026-12-01T08:15:00Z",
              "repository": { "nameWithOwner": "cli/cli" },
              "author": { "login": "babakks" },
              "assignees": { "nodes": [] },
              "comments": { "totalCount": 12 }
            }
          ]
        }
      }
    }
    """

    /// GitHub's response on 2026-12-16 to the six searches for an account with no review
    /// requests, as received.
    private static let emptyResponse = """
    {"data":{"s0":{"pageInfo":{"hasNextPage":false},"nodes":[]},"s1":{"pageInfo":{"hasNextPage":false},"nodes":[]},"s2":{"pageInfo":{"hasNextPage":false},"nodes":[]},"s3":{"pageInfo":{"hasNextPage":false},"nodes":[]},"s4":{"pageInfo":{"hasNextPage":false},"nodes":[]},"s5":{"pageInfo":{"hasNextPage":false},"nodes":[]}}}
    """

    /// GitHub's response to a query that names a field that does not exist, as received.
    private static let graphQLErrorResponse = """
    {"errors":[{"path":["query","search","nope"],"extensions":{"code":"undefinedField","typeName":"SearchResultItemConnection","fieldName":"nope"},"locations":[{"line":1,"column":47}],"message":"Field 'nope' doesn't exist on type 'SearchResultItemConnection'"}]}
    """

    /// GitHub's response to a request with an invalid token (HTTP 401), as received.
    private static let badCredentialsResponse = """
    {"message": "Bad credentials", "documentation_url": "https://docs.github.com/rest", "status": "401"}
    """
}
