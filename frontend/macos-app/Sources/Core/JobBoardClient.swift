import Foundation

// MARK: - Models

/// A normalized public job listing. IDs are namespaced by board so `get_job`
/// can resolve a listing back to the right provider.
struct JobListing: Codable, Equatable, Sendable {
    let id: String
    let source: String
    let title: String
    let company: String
    let location: String
    let remote: Bool
    let url: String
    let tags: [String]
    let jobType: String
    let salary: String
    let publishedAt: String
    let descriptionPreview: String
    let description: String

    var sourceKey: String { source.lowercased() }

    func encoded(includeDescription: Bool) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(id),
            "source": .string(source),
            "title": .string(title),
            "company": .string(company),
            "location": .string(location),
            "remote": .bool(remote),
            "url": .string(url),
            "tags": .array(tags.map { .string($0) }),
            "job_type": .string(jobType),
            "salary": .string(salary),
            "published_at": .string(publishedAt),
            "description_preview": .string(descriptionPreview)
        ]
        if includeDescription {
            object["description"] = .string(description)
        }
        return .object(object)
    }
}

struct JobSearchResponse: Equatable, Sendable {
    let jobs: [JobListing]
    let totalMatched: Int
    let sourcesSucceeded: [String]
    let sourceFailures: [String]
    let note: String
    let relaxed: Bool
}

enum JobBoardSource: String, CaseIterable, Sendable {
    case remotive
    case arbeitnow

    var displayName: String {
        switch self {
        case .remotive: return "Remotive"
        case .arbeitnow: return "Arbeitnow"
        }
    }

    var legalNote: String {
        switch self {
        case .remotive:
            return "Listings from Remotive's public API. Link candidates to the original posting; do not repost or redistribute."
        case .arbeitnow:
            return "Listings from Arbeitnow's public job board API. Link candidates to the original posting."
        }
    }
}

enum JobBoardError: LocalizedError, Equatable {
    case http(source: String, status: Int)
    case unreadable(source: String)
    case allSourcesFailed(String)
    case notFound(String)
    case invalidJobID(String)

    var errorDescription: String? {
        switch self {
        case .http(let source, let status):
            return "\(source) returned HTTP \(status)."
        case .unreadable(let source):
            return "Couldn't read the response from \(source)."
        case .allSourcesFailed(let detail):
            return "Couldn't reach any public job board. \(detail)"
        case .notFound(let id):
            return "No job found for id “\(id)”. Run search_jobs first and pass one of the returned job ids."
        case .invalidJobID(let id):
            return "“\(id)” isn't a valid job id. Use an id returned by search_jobs (for example remotive:123 or arbeitnow:some-slug)."
        }
    }
}

// MARK: - Client

/// Reads public job feeds from Remotive and Arbeitnow, normalizes them into
/// `JobListing` values and caches each feed briefly in memory.
///
/// Both APIs are public and keyless. If one board is down or rate-limits, the
/// other still answers; only when every requested board fails does `search`
/// throw. Filtering happens locally because neither API guarantees a reliable
/// server-side keyword filter.
actor JobBoardClient {
    static let userAgent = "JobPilot/0.3 (macOS)"
    static let remotiveURL = URL(string: "https://remotive.com/api/remote-jobs?limit=200")!
    static let arbeitnowURL = URL(string: "https://www.arbeitnow.com/api/job-board-api")!

    private let session: URLSession
    private let cacheTTL: TimeInterval
    private var cache: [JobBoardSource: (fetchedAt: Date, jobs: [JobListing])] = [:]
    private var inFlight: [JobBoardSource: Task<[JobListing], Error>] = [:]

    init(session: URLSession? = nil, cacheTTL: TimeInterval = 600) {
        self.session = session ?? Self.makeSession()
        self.cacheTTL = cacheTTL
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 45
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    // MARK: Search

    func search(
        query: String,
        location: String? = nil,
        remoteOnly: Bool = false,
        limit: Int = 5,
        sources: [JobBoardSource] = JobBoardSource.allCases
    ) async throws -> JobSearchResponse {
        let requested = sources.isEmpty ? JobBoardSource.allCases : sources
        let clampLimit = max(1, min(limit, 20))

        let fetched = await fetchAll(requested)
        var jobs: [JobListing] = []
        var succeeded: [String] = []
        var failures: [String] = []
        for source in requested {
            switch fetched[source] {
            case .success(let list):
                succeeded.append(source.displayName)
                jobs.append(contentsOf: list)
            case .failure(let error):
                failures.append("\(source.displayName): \(Self.shortError(error))")
            case .none:
                failures.append("\(source.displayName): no response")
            }
        }
        guard !succeeded.isEmpty else {
            throw JobBoardError.allSourcesFailed(failures.joined(separator: "; "))
        }

        let tokens = Self.keywordTokens(query)
        let locationTokens = Self.keywordTokens(location ?? "")
        let scoped = jobs.filter { job in
            if remoteOnly && !job.remote { return false }
            if !locationTokens.isEmpty {
                let haystack = (job.location + " " + job.description).lowercased()
                if !locationTokens.allSatisfy({ haystack.contains($0) }) { return false }
            }
            return true
        }

        let ranked = Self.rank(scoped, tokens: tokens)
        let limited = Array(ranked.jobs.prefix(clampLimit))
        let notes = requested.compactMap { source -> String? in
            guard succeeded.contains(source.displayName) else { return nil }
            return source.legalNote
        }
        var note = notes.joined(separator: " ")
        if ranked.relaxed {
            note += " No listing matched every keyword, so partial matches are shown."
        }
        if !failures.isEmpty {
            note += " Some boards were unavailable: \(failures.joined(separator: "; "))."
        }
        return JobSearchResponse(
            jobs: limited,
            totalMatched: ranked.jobs.count,
            sourcesSucceeded: succeeded,
            sourceFailures: failures,
            note: note,
            relaxed: ranked.relaxed
        )
    }

    // MARK: Detail

    func getJob(id rawID: String) async throws -> JobListing {
        let trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw JobBoardError.invalidJobID(rawID) }

        if let colon = trimmed.firstIndex(of: ":") {
            let prefix = String(trimmed[..<colon]).lowercased()
            let identifier = String(trimmed[trimmed.index(after: colon)...])
            guard let source = JobBoardSource(rawValue: prefix), !identifier.isEmpty else {
                throw JobBoardError.invalidJobID(rawID)
            }
            let jobs = try await feed(for: source)
            guard let match = jobs.first(where: { $0.id.lowercased() == trimmed.lowercased() }) else {
                throw JobBoardError.notFound(trimmed)
            }
            return match
        }

        // Tolerate a bare provider id (for example a Remotive number or an
        // Arbeitnow slug) by checking every board's cached feed.
        let fetched = await fetchAll(JobBoardSource.allCases)
        for source in JobBoardSource.allCases {
            guard let jobs = try? fetched[source]?.get() else { continue }
            if let match = jobs.first(where: {
                $0.id.lowercased() == trimmed.lowercased()
                    || $0.id.lowercased().hasSuffix(":\(trimmed.lowercased())")
            }) {
                return match
            }
        }
        throw JobBoardError.notFound(trimmed)
    }

    // MARK: Feeds

    private func fetchAll(_ sources: [JobBoardSource]) async -> [JobBoardSource: Result<[JobListing], Error>] {
        await withTaskGroup(of: (JobBoardSource, Result<[JobListing], Error>).self) { group in
            for source in sources {
                group.addTask {
                    do {
                        let jobs = try await self.feed(for: source)
                        return (source, .success(jobs))
                    } catch {
                        return (source, .failure(error))
                    }
                }
            }
            var results: [JobBoardSource: Result<[JobListing], Error>] = [:]
            for await (source, result) in group {
                results[source] = result
            }
            return results
        }
    }

    private func feed(for source: JobBoardSource) async throws -> [JobListing] {
        if let cached = cache[source], Date().timeIntervalSince(cached.fetchedAt) < cacheTTL {
            return cached.jobs
        }
        if let task = inFlight[source] {
            return try await task.value
        }
        let session = self.session
        let task = Task<[JobListing], Error> {
            switch source {
            case .remotive:
                return try await Self.fetchRemotive(session: session)
            case .arbeitnow:
                return try await Self.fetchArbeitnow(session: session)
            }
        }
        inFlight[source] = task
        defer { inFlight.removeValue(forKey: source) }
        do {
            let jobs = try await task.value
            cache[source] = (Date(), jobs)
            return jobs
        } catch {
            throw error
        }
    }

    // MARK: Remotive

    private struct RemotiveEnvelope: Decodable {
        let jobs: [RemotiveJob]?
    }

    private struct RemotiveJob: Decodable {
        let id: Int?
        let url: String?
        let title: String?
        let companyName: String?
        let category: String?
        let tags: [String]?
        let jobType: String?
        let publicationDate: String?
        let candidateRequiredLocation: String?
        let salary: String?
        let description: String?

        enum CodingKeys: String, CodingKey {
            case id, url, title, category, tags, salary, description
            case companyName = "company_name"
            case jobType = "job_type"
            case publicationDate = "publication_date"
            case candidateRequiredLocation = "candidate_required_location"
        }
    }

    private static func fetchRemotive(session: URLSession) async throws -> [JobListing] {
        let data = try await fetchData(url: remotiveURL, source: "Remotive", session: session)
        guard let envelope = try? JSONDecoder().decode(RemotiveEnvelope.self, from: data) else {
            throw JobBoardError.unreadable(source: "Remotive")
        }
        let jobs = envelope.jobs ?? []
        return jobs.compactMap { job in
            guard let id = job.id, let title = job.title, !title.isEmpty else { return nil }
            let clean = HTMLText.plain(job.description ?? "", limit: 8_000)
            let location = job.candidateRequiredLocation ?? "Remote"
            var url = job.url ?? ""
            if url.isEmpty { url = "https://remotive.com/remote-jobs" }
            return JobListing(
                id: "remotive:\(id)",
                source: "Remotive",
                title: title,
                company: job.companyName ?? "Unknown company",
                location: location,
                remote: true,
                url: url,
                tags: Array((job.tags ?? []).prefix(12)),
                jobType: (job.jobType ?? "").replacingOccurrences(of: "_", with: " "),
                salary: job.salary ?? "",
                publishedAt: job.publicationDate ?? "",
                descriptionPreview: HTMLText.preview(clean, limit: 240),
                description: clean.isEmpty ? HTMLText.plain(job.category ?? "", limit: 500) : clean
            )
        }
    }

    // MARK: Arbeitnow

    private struct ArbeitnowEnvelope: Decodable {
        let data: [ArbeitnowJob]?
    }

    private struct ArbeitnowJob: Decodable {
        let slug: String?
        let companyName: String?
        let title: String?
        let description: String?
        let remote: Bool?
        let url: String?
        let tags: [String]?
        let jobTypes: [String]?
        let location: String?
        let createdAt: Int?

        enum CodingKeys: String, CodingKey {
            case slug, title, description, remote, url, tags, location
            case companyName = "company_name"
            case jobTypes = "job_types"
            case createdAt = "created_at"
        }
    }

    private static func fetchArbeitnow(session: URLSession) async throws -> [JobListing] {
        let data = try await fetchData(url: arbeitnowURL, source: "Arbeitnow", session: session)
        guard let envelope = try? JSONDecoder().decode(ArbeitnowEnvelope.self, from: data) else {
            throw JobBoardError.unreadable(source: "Arbeitnow")
        }
        let jobs = envelope.data ?? []
        let formatter = ISO8601DateFormatter()
        return jobs.compactMap { job in
            guard let title = job.title, !title.isEmpty else { return nil }
            let slug = job.slug ?? ""
            let clean = HTMLText.plain(job.description ?? "", limit: 8_000)
            var url = job.url ?? ""
            if url.isEmpty, !slug.isEmpty {
                url = "https://www.arbeitnow.com/jobs/companies/\(slug)"
            }
            let published: String
            if let created = job.createdAt {
                published = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(created)))
            } else {
                published = ""
            }
            return JobListing(
                id: "arbeitnow:\(slug)",
                source: "Arbeitnow",
                title: title,
                company: job.companyName ?? "Unknown company",
                location: job.location ?? (job.remote == true ? "Remote" : "Not specified"),
                remote: job.remote ?? false,
                url: url,
                tags: Array((job.tags ?? []).prefix(12)),
                jobType: (job.jobTypes ?? []).joined(separator: ", ").replacingOccurrences(of: "_", with: " "),
                salary: "",
                publishedAt: published,
                descriptionPreview: HTMLText.preview(clean, limit: 240),
                description: clean
            )
        }
    }

    // MARK: HTTP

    private static func fetchData(url: URL, source: String, session: URLSession) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw JobBoardError.unreadable(source: source)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw JobBoardError.http(source: source, status: http.statusCode)
        }
        guard !data.isEmpty else {
            throw JobBoardError.unreadable(source: source)
        }
        return data
    }

    // MARK: Ranking

    static func keywordTokens(_ raw: String) -> [String] {
        let stopWords: Set<String> = [
            "job", "jobs", "role", "roles", "position", "positions", "opening", "openings",
            "remote", "work", "the", "a", "an", "and", "or", "for", "in", "of", "with", "at", "to",
            "me", "find", "search", "looking", "show"
        ]
        let tokens = raw.lowercased()
            .split { !$0.isLetter && !$0.isNumber && $0 != "+" && $0 != "#" }
            .map(String.init)
            .filter { $0.count >= 2 && !stopWords.contains($0) }
        var seen: Set<String> = []
        var unique: [String] = []
        for token in tokens where !seen.contains(token) {
            seen.insert(token)
            unique.append(token)
        }
        return unique
    }

    private static func rank(
        _ jobs: [JobListing],
        tokens: [String]
    ) -> (jobs: [JobListing], relaxed: Bool) {
        let prepared = jobs.map { job -> (job: JobListing, title: String, meta: String, body: String) in
            let title = job.title.lowercased()
            let meta = ([job.company, job.location, job.source, job.tags.joined(separator: " "), job.jobType]
                + (job.remote ? ["remote"] : []))
                .joined(separator: " ")
                .lowercased()
            let body = job.descriptionPreview.lowercased() + " " + job.description.lowercased()
            return (job, title, meta, body)
        }

        func score(_ item: (job: JobListing, title: String, meta: String, body: String), tokens: [String]) -> (Int, Double) {
            var matched = 0
            var total = 0.0
            for token in tokens {
                var hit = false
                if containsWholeToken(item.title, token) {
                    total += 3.0
                    hit = true
                }
                if containsWholeToken(item.meta, token) {
                    total += 1.5
                    hit = true
                }
                if containsWholeToken(item.body, token) {
                    total += 0.5
                    hit = true
                }
                if hit {
                    matched += 1
                    total += 1.0
                }
            }
            return (matched, total)
        }

        func sortKey(_ item: (job: JobListing, matched: Int, score: Double)) -> (Double, String, String) {
            (item.score, item.job.publishedAt, item.job.title)
        }

        func ordered(_ items: [(job: JobListing, matched: Int, score: Double)]) -> [JobListing] {
            items.sorted { lhs, rhs in
                let l = sortKey(lhs)
                let r = sortKey(rhs)
                if l.0 != r.0 { return l.0 > r.0 }
                if l.1 != r.1 { return l.1 > r.1 }
                return l.2 < r.2
            }.map(\.job)
        }

        guard !tokens.isEmpty else {
            let all = prepared.map { (job: $0.job, matched: 0, score: 0.0) }
            return (ordered(all), false)
        }

        var strict: [(job: JobListing, matched: Int, score: Double)] = []
        var partial: [(job: JobListing, matched: Int, score: Double)] = []
        for item in prepared {
            let (matched, total) = score(item, tokens: tokens)
            guard matched > 0 else { continue }
            partial.append((item.job, matched, total))
            if matched == tokens.count {
                strict.append((item.job, matched, total))
            }
        }
        if !strict.isEmpty {
            return (ordered(strict), false)
        }
        return (ordered(partial), !partial.isEmpty)
    }

    /// Matches a keyword at word boundaries so “rust” does not match “trust”
    /// and “go” does not match “google”. Tokens containing `+` or `#` (c++,
    /// c#) still match because the boundaries only reject letters/digits.
    static func containsWholeToken(_ haystack: String, _ token: String) -> Bool {
        guard haystack.contains(token) else { return false }
        let escaped = NSRegularExpression.escapedPattern(for: token)
        let pattern = "(?<![a-z0-9])\(escaped)(?![a-z0-9])"
        return haystack.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: Errors

    private static func shortError(_ error: Error) -> String {
        if let boardError = error as? JobBoardError {
            return boardError.errorDescription ?? "request failed"
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return "timed out"
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost:
                return "network unavailable"
            default: return urlError.localizedDescription
            }
        }
        return error.localizedDescription
    }
}

// MARK: - HTML cleanup

enum HTMLText {
    private static let entities: [(String, String)] = [
        ("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
        ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&rsquo;", "’"),
        ("&lsquo;", "‘"), ("&ldquo;", "“"), ("&rdquo;", "”"), ("&mdash;", "—"),
        ("&ndash;", "–"), ("&hellip;", "…"), ("&bull;", "•"), ("&euro;", "€"),
        ("&pound;", "£"), ("&copy;", "©")
    ]

    /// Converts an HTML job description into readable plain text.
    static func plain(_ raw: String, limit: Int = 8_000) -> String {
        guard !raw.isEmpty else { return "" }
        var text = raw
        // Preserve block boundaries before stripping tags.
        text = text.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)</(p|div|li|h[1-6]|tr|ul|ol)>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)<li[^>]*>", with: "• ", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)<(script|style)[^>]*>.*?</(script|style)>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        // Numeric entities (&#8211; etc.).
        if text.contains("&#") {
            text = decodeNumericEntities(text)
        }
        // Collapse spaces/tabs per line, drop excessive blank lines.
        let lines = text.components(separatedBy: .newlines).map { line -> String in
            line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" })
                .joined(separator: " ")
        }
        var collapsed: [String] = []
        var previousBlank = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if !previousBlank && !collapsed.isEmpty { collapsed.append("") }
                previousBlank = true
            } else {
                collapsed.append(trimmed)
                previousBlank = false
            }
        }
        let joined = collapsed.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard joined.count > limit else { return joined }
        return String(joined.prefix(limit)) + "…"
    }

    static func preview(_ clean: String, limit: Int) -> String {
        let collapsed = clean.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func decodeNumericEntities(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "&#(x?[0-9A-Fa-f]+);") else { return text }
        var result = text
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed()
        for match in matches {
            guard let fullRange = Range(match.range, in: result),
                  let codeRange = Range(match.range(at: 1), in: result) else { continue }
            let raw = String(result[codeRange])
            let value: UInt32?
            if raw.lowercased().hasPrefix("x") {
                value = UInt32(raw.dropFirst(), radix: 16)
            } else {
                value = UInt32(raw)
            }
            if let value = value, let scalar = UnicodeScalar(value) {
                result.replaceSubrange(fullRange, with: String(Character(scalar)))
            }
        }
        return result
    }
}
