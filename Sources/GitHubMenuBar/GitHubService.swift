import Foundation

/// The filters one refresh applies.
///
/// `AppSettings` builds this on the main actor and `GitHubService` receives it as a value,
/// so a fetch never reads shared settings while it runs.
struct PRFilters: Equatable, Sendable {
    /// A list of names to include only (whitelist) or to exclude (blacklist).
    struct NameFilter: Equatable, Sendable {
        let mode: FilterMode
        let names: Set<String>
    }

    var statuses: Set<PRStatus>
    var reviewDecisions: Set<ReviewDecision>
    var repositories: NameFilter?
    var authors: NameFilter?
}

/// Fetches the pull requests that are waiting on the user's review.
///
/// A refresh is one GraphQL request to GitHub, made by the app itself. The request carries one
/// search per enabled status, so each status still gets its own 50 results. The token comes from
/// the GitHub CLI (see `GitHubCLI`); the app does not launch `gh` on a normal refresh.
///
/// Thread safety: the service holds no mutable state, so it is safe to use from any task.
final class GitHubService: Sendable {
    /// Shared singleton instance
    static let shared = GitHubService()

    /// Sends one HTTP request. Replaced in tests.
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    /// Returns the credentials to use. Called with `forceRefresh: true` after GitHub rejects a token.
    typealias CredentialsProvider = @Sendable (_ forceRefresh: Bool) async throws -> GitHubCredentials

    /// The most pull requests one search returns and the most the menu shows.
    private static let resultLimit = 50

    private let transport: Transport
    private let credentials: CredentialsProvider

    init(
        transport: @escaping Transport = GitHubService.urlSessionTransport,
        credentials: @escaping CredentialsProvider = { try await GitHubCLI.shared.credentials(forceRefresh: $0) }
    ) {
        self.transport = transport
        self.credentials = credentials
    }

    // MARK: - Fetching

    /// Fetches the pull requests where the current user has been requested as a reviewer.
    ///
    /// - Returns: Up to 50 pull requests, newest first, and whether GitHub has more than are shown
    /// - Throws: `AppError` if gh is missing or logged out, GitHub cannot be reached, or GitHub
    ///   returns an error or a response the app cannot read
    /// - Throws: `CancellationError` if the task is cancelled
    func fetchReviewRequests(filters: PRFilters) async throws -> (pullRequests: [PullRequest], hasMore: Bool) {
        let searches = Self.searchQueries(for: filters)
        if searches.isEmpty {
            return (pullRequests: [], hasMore: false)
        }

        var (data, response) = try await send(searches, with: try await credentials(false))
        if response.statusCode == 401 {
            // The cached token was revoked or replaced. Ask gh for the current one and try once more.
            (data, response) = try await send(searches, with: try await credentials(true))
            if response.statusCode == 401 {
                throw AppError.ghNotAuthenticated
            }
        }

        guard response.statusCode == 200 else {
            throw AppError.apiError(Self.failureMessage(status: response.statusCode, body: data))
        }
        return try Self.reviewRequests(fromResponse: data, including: filters.reviewDecisions)
    }

    private func send(_ searches: [String], with credentials: GitHubCredentials) async throws -> (Data, HTTPURLResponse) {
        guard let endpoint = credentials.graphQLEndpoint else {
            throw AppError.commandFailed("'\(credentials.host)' is not a valid GitHub host")
        }

        var variables: [String: String] = [:]
        for (index, search) in searches.enumerated() {
            variables["q\(index)"] = search
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("GitHubMenuBar", forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "query": Self.graphQLDocument(searchCount: searches.count),
            "variables": variables
        ])

        do {
            return try await transport(request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw AppError.network(error.localizedDescription)
        }
    }

    /// The default transport. The session keeps nothing on disk, and a request made while the
    /// network is down (such as just after waking from sleep) waits for it to come back.
    static let urlSessionTransport: Transport = { request in
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, httpResponse)
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 45
        return URLSession(configuration: configuration)
    }()

    // MARK: - Building the request

    /// The GitHub search strings for a set of filters, one per status combination.
    ///
    /// Each status gets its own search so that every status can return up to 50 pull requests
    /// instead of 50 mixed ones. A draft can be open, closed, or merged, so the draft searches
    /// cover only the states that are also enabled, or open drafts when none are.
    static func searchQueries(for filters: PRFilters) -> [String] {
        let hasOpen = filters.statuses.contains(.open)
        let hasDraft = filters.statuses.contains(.draft)
        let hasMerged = filters.statuses.contains(.merged)
        let hasClosed = filters.statuses.contains(.closed)

        var stateFilters: [String] = []
        if hasDraft {
            var draftStates: [String] = []
            if hasOpen { draftStates.append("is:open") }
            if hasMerged { draftStates.append("is:merged") }
            if hasClosed { draftStates.append("is:closed is:unmerged") }
            if draftStates.isEmpty { draftStates.append("is:open") }
            stateFilters += draftStates.map { "is:draft \($0)" }
        }
        if hasOpen { stateFilters.append("is:open draft:false") }
        if hasMerged { stateFilters.append("is:merged") }
        if hasClosed { stateFilters.append("is:closed is:unmerged") }

        let nameTerms = searchTerms("repo", filters.repositories) + searchTerms("author", filters.authors)

        // Newest first, so that when a search has more than 50 matches the 50 returned are the
        // same ones the menu would show.
        return stateFilters.map { stateFilter in
            (["type:pr", "review-requested:@me", stateFilter] + nameTerms + ["sort:created-desc"])
                .joined(separator: " ")
        }
    }

    /// Several `repo:` or `author:` terms match any of them; negated terms exclude each of them.
    private static func searchTerms(_ qualifier: String, _ filter: PRFilters.NameFilter?) -> [String] {
        guard let filter else { return [] }
        let prefix = filter.mode == .whitelist ? "" : "-"
        return filter.names.sorted().map { "\(prefix)\(qualifier):\($0)" }
    }

    /// One GraphQL document that runs `searchCount` searches, named `s0`, `s1`, and so on.
    /// The search strings are passed as variables `$q0`, `$q1`, so they need no escaping.
    static func graphQLDocument(searchCount: Int) -> String {
        let indices = 0..<searchCount
        let variables = indices.map { "$q\($0): String!" }.joined(separator: ", ")
        let searches = indices
            .map { "s\($0): search(query: $q\($0), type: ISSUE, first: \(resultLimit)) { ...Results }" }
            .joined(separator: "\n  ")

        return """
        query(\(variables)) {
          \(searches)
        }

        fragment Results on SearchResultItemConnection {
          pageInfo { hasNextPage }
          nodes {
            ... on PullRequest {
              id
              number
              title
              url
              state
              isDraft
              reviewDecision
              createdAt
              repository { nameWithOwner }
              author { login }
              assignees(first: 10) { nodes { login } }
              comments { totalCount }
            }
          }
        }
        """
    }

    // MARK: - Reading the response

    /// Combines the searches in a GraphQL response into the list the menu shows: without
    /// duplicates, limited to the included review decisions, newest first, at most 50.
    static func reviewRequests(
        fromResponse data: Data,
        including reviewDecisions: Set<ReviewDecision>
    ) throws -> (pullRequests: [PullRequest], hasMore: Bool) {
        let response: SearchResponse
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            response = try decoder.decode(SearchResponse.self, from: data)
        } catch {
            throw AppError.decodingError(error.localizedDescription)
        }

        if let message = response.errors?.first?.message {
            throw AppError.apiError(message)
        }
        guard let searches = response.data else {
            throw AppError.decodingError("The response from GitHub has no data.")
        }

        // A pull request can match more than one search, so keep the first copy of each.
        var seenIDs = Set<String>()
        var pullRequests: [PullRequest] = []
        var anySearchHasMore = false
        for name in searches.keys.sorted() {
            guard let search = searches[name] else { continue }
            anySearchHasMore = anySearchHasMore || search.pageInfo.hasNextPage
            for pullRequest in search.nodes.compactMap({ $0?.pullRequest }) where seenIDs.insert(pullRequest.id).inserted {
                pullRequests.append(pullRequest)
            }
        }

        let included = pullRequests.filter { pullRequest in
            guard let decision = ReviewDecision(apiValue: pullRequest.reviewDecision) else {
                return true  // Include PRs with a review decision the app does not know
            }
            return reviewDecisions.contains(decision)
        }
        let sorted = included.sorted { $0.createdAt > $1.createdAt }

        return (
            pullRequests: Array(sorted.prefix(resultLimit)),
            hasMore: anySearchHasMore || sorted.count > resultLimit
        )
    }

    /// Describes a response that is not HTTP 200, using GitHub's own message when it sent one.
    private static func failureMessage(status: Int, body: Data) -> String {
        struct Failure: Decodable { let message: String }
        if let failure = try? JSONDecoder().decode(Failure.self, from: body) {
            return "HTTP \(status): \(failure.message)"
        }
        return "HTTP \(status)"
    }

    private struct SearchResponse: Decodable {
        let data: [String: Search]?
        let errors: [APIError]?

        struct APIError: Decodable {
            let message: String
        }

        struct Search: Decodable {
            let pageInfo: PageInfo
            let nodes: [Node?]
        }

        struct PageInfo: Decodable {
            let hasNextPage: Bool
        }

        /// One search result. GitHub returns an empty object for a result that is not a pull request.
        struct Node: Decodable {
            let pullRequest: PullRequest?

            private enum CodingKeys: String, CodingKey {
                case id, number, title, url, state, isDraft, reviewDecision, createdAt
                case repository, author, assignees, comments
            }

            private struct Assignees: Decodable {
                let nodes: [PullRequest.Assignee]
            }

            private struct Comments: Decodable {
                let totalCount: Int
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                guard container.contains(.id) else {
                    pullRequest = nil
                    return
                }

                pullRequest = PullRequest(
                    id: try container.decode(String.self, forKey: .id),
                    title: try container.decode(String.self, forKey: .title),
                    url: try container.decode(String.self, forKey: .url),
                    number: try container.decode(Int.self, forKey: .number),
                    repository: try container.decode(PullRequest.Repository.self, forKey: .repository),
                    // GitHub's schema allows a missing author, which is how it represents a deleted
                    // account. GitHub's own pages show such a user as "ghost".
                    author: try container.decodeIfPresent(PullRequest.Author.self, forKey: .author)
                        ?? PullRequest.Author(login: "ghost"),
                    createdAt: try container.decode(Date.self, forKey: .createdAt),
                    assignees: try container.decode(Assignees.self, forKey: .assignees).nodes,
                    commentsCount: try container.decode(Comments.self, forKey: .comments).totalCount,
                    isDraft: try container.decode(Bool.self, forKey: .isDraft),
                    state: try container.decode(String.self, forKey: .state),
                    reviewDecision: try container.decodeIfPresent(String.self, forKey: .reviewDecision)
                )
            }
        }
    }
}
