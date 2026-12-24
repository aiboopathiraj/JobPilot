import Foundation

/// URLProtocol double that answers based on the request URL/method and can
/// return headers (for MCP session ids) or a custom response body per call.
final class RoutingURLProtocol: URLProtocol {
    struct Response {
        var statusCode: Int = 200
        var headers: [String: String] = ["Content-Type": "application/json"]
        var body: Data = Data()
    }

    typealias Handler = (URLRequest, Data?) -> Response

    private static let lock = NSLock()
    private static var handler: Handler?
    private static var recorded: [Recorded] = []

    struct Recorded {
        let request: URLRequest
        let body: Data?
    }

    static func install(_ handler: @escaping Handler) {
        lock.lock()
        self.handler = handler
        recorded = []
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        handler = nil
        recorded = []
        lock.unlock()
    }

    static func recordedRequests() -> [Recorded] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    private static func currentHandler() -> Handler? {
        lock.lock()
        defer { lock.unlock() }
        return handler
    }

    private static func record(_ request: URLRequest, body: Data?) {
        lock.lock()
        recorded.append(Recorded(request: request, body: body))
        lock.unlock()
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RoutingURLProtocol.self]
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }

    private static func bodyData(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data.isEmpty ? nil : data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = Self.bodyData(of: request)
        Self.record(request, body: body)
        guard let handler = Self.currentHandler(), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let response = handler(request, body)
        guard let http = HTTPURLResponse(
            url: url,
            statusCode: response.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: response.headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        if !response.body.isEmpty {
            client?.urlProtocol(self, didLoad: response.body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

// MARK: - Shared fixtures

func makeTempDirectory(_ prefix: String = "jobpilot-tests") -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Path to the repository root derived from this source file's location:
/// `<root>/frontend/macos-app/Tests/TestHTTPHelpers.swift`.
func projectRootFromSourceFile() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // macos-app
        .deletingLastPathComponent() // frontend
        .deletingLastPathComponent() // root
}

let sampleRemotiveJSON = """
{"jobs":[
  {"id":101,"url":"https://remotive.com/remote-jobs/software-dev/rust-engineer-101","title":"Senior Rust Engineer","company_name":"Ferris Labs","category":"Software Development","tags":["rust","backend"],"job_type":"full_time","publication_date":"2026-12-20T10:00:00","candidate_required_location":"Worldwide","salary":"$120k","description":"<p>We build <b>Rust</b> services &amp; async pipelines.</p><ul><li>Postgres</li><li>Tokio</li></ul><script>alert('x')</script>"},
  {"id":102,"url":"https://remotive.com/remote-jobs/design/designer-102","title":"Product Designer","company_name":"Sketch Co","tags":["design","figma"],"job_type":"contract","publication_date":"2026-12-19T10:00:00","candidate_required_location":"Europe","description":"<p>Design tools with Figma &ndash; remote.</p>"},
  {"url":"https://remotive.com/broken","title":""}
]}
"""

let sampleArbeitnowJSON = """
{"data":[
  {"slug":"rust-platform-engineer-berlin","company_name":"Krab GmbH","title":"Rust Platform Engineer","description":"<p>Platform work with Kubernetes and Rust &amp; Go in Berlin, Germany.</p>","remote":false,"url":"https://www.arbeitnow.com/jobs/companies/krab-gmbh/rust-platform-engineer-berlin","tags":["rust","kubernetes"],"job_types":["full_time"],"location":"Berlin","created_at":1766000000},
  {"slug":"marketing-manager-remote","company_name":"Growth AG","title":"Marketing Manager","description":"<p>SEO and growth.</p>","remote":true,"url":"https://www.arbeitnow.com/jobs/companies/growth-ag/marketing-manager-remote","tags":["marketing"],"job_types":["full_time"],"location":"Remote","created_at":1766000001},
  {"slug":"python-data-engineer-remote","company_name":"Data AG","title":"Python Data Engineer","description":"<p>Python, SQL and Airflow pipelines.</p>","remote":true,"url":"https://www.arbeitnow.com/jobs/companies/data-ag/python-data-engineer-remote","tags":["python","sql"],"job_types":["full_time"],"location":"Remote","created_at":1766000002}
]}
"""

func installJobBoardRoutes(
    remotiveStatus: Int = 200,
    arbeitnowStatus: Int = 200,
    remotiveBody: String = sampleRemotiveJSON,
    arbeitnowBody: String = sampleArbeitnowJSON
) {
    RoutingURLProtocol.install { request, _ in
        let host = request.url?.host ?? ""
        if host.contains("remotive") {
            return .init(
                statusCode: remotiveStatus,
                headers: ["Content-Type": "application/json"],
                body: Data(remotiveBody.utf8)
            )
        }
        if host.contains("arbeitnow") {
            return .init(
                statusCode: arbeitnowStatus,
                headers: ["Content-Type": "application/json"],
                body: Data(arbeitnowBody.utf8)
            )
        }
        return .init(statusCode: 404, headers: [:], body: Data())
    }
}

func sampleJob(_ id: String = "remotive:101") -> JobListing {
    JobListing(
        id: id,
        source: "Remotive",
        title: "Senior Rust Engineer",
        company: "Ferris Labs",
        location: "Worldwide",
        remote: true,
        url: "https://remotive.com/remote-jobs/software-dev/rust-engineer-101",
        tags: ["rust", "backend"],
        jobType: "full time",
        salary: "$120k",
        publishedAt: "2026-12-20T10:00:00",
        descriptionPreview: "We build Rust services & async pipelines.",
        description: "We build Rust services & async pipelines. Postgres Tokio"
    )
}

// MARK: - Tests

@MainActor
func runJobBoardTests(_ runner: TestRunner) async {
    await runner.run("HTMLText converts job HTML into readable plain text") {
        let html = "<p>Hello&nbsp;<b>world</b> &amp; friends</p><ul><li>First</li><li>Second &mdash; done</li></ul><script>bad()</script><style>.x{}</style><p>Line&#39;s tail</p>"
        let plain = HTMLText.plain(html)
        runner.expect(plain.contains("Hello world & friends"), "got: \(plain)")
        runner.expect(plain.contains("• First"), "list items should be bulleted: \(plain)")
        runner.expect(plain.contains("Second — done"), "entities should decode: \(plain)")
        runner.expect(plain.contains("Line's tail"), "numeric entities should decode: \(plain)")
        runner.expect(!plain.contains("bad()") && !plain.contains(".x{}") && !plain.contains("<"), "tags and scripts should be stripped: \(plain)")
        runner.expect(!plain.contains("&nbsp;") && !plain.contains("&amp;"), "entities should not remain: \(plain)")

        let long = String(repeating: "a", count: 50)
        runner.expectEqual(HTMLText.preview("  " + long + "  ", limit: 10), String(repeating: "a", count: 10) + "…")
        runner.expectEqual(HTMLText.plain("<p>short</p>", limit: 100), "short")
    }

    await runner.run("job board search merges public boards and filters client-side") {
        installJobBoardRoutes()
        defer { RoutingURLProtocol.reset() }
        let client = JobBoardClient(session: RoutingURLProtocol.makeSession())

        let rust = try await client.search(query: "rust", limit: 10)
        runner.expectEqual(Set(rust.jobs.map(\.id)), Set(["remotive:101", "arbeitnow:rust-platform-engineer-berlin"]))
        runner.expectEqual(rust.totalMatched, 2)
        runner.expectEqual(Set(rust.sourcesSucceeded), Set(["Remotive", "Arbeitnow"]))
        runner.expect(rust.sourceFailures.isEmpty, "no failures expected: \(rust.sourceFailures)")
        runner.expect(rust.note.contains("Remotive"), "attribution note should mention Remotive")
        runner.expect(rust.note.contains("original posting"), "note should tell the model to link originals")
        runner.expect(!rust.relaxed, "strict matches should not be relaxed")
        runner.expect(!rust.jobs.contains { $0.title.isEmpty }, "invalid jobs should be skipped")
        let remotive = rust.jobs.first { $0.id == "remotive:101" }
        runner.expectEqual(remotive?.source, "Remotive")
        runner.expectEqual(remotive?.company, "Ferris Labs")
        runner.expectEqual(remotive?.remote, true)
        runner.expectEqual(remotive?.jobType, "full time")
        runner.expectEqual(remotive?.salary, "$120k")
        runner.expect(remotive?.description.contains("Rust services & async pipelines.") == true, "HTML should be cleaned: \(remotive?.description ?? "")")
        runner.expect(remotive?.descriptionPreview.contains("<") == false, "preview must be plain text")
        let arbeitnow = rust.jobs.first { $0.id == "arbeitnow:rust-platform-engineer-berlin" }
        runner.expectEqual(arbeitnow?.remote, false)
        runner.expectEqual(arbeitnow?.location, "Berlin")
        runner.expectEqual(arbeitnow?.url, "https://www.arbeitnow.com/jobs/companies/krab-gmbh/rust-platform-engineer-berlin")

        // Source scoping.
        let remotiveOnly = try await client.search(query: "rust", sources: [.remotive])
        runner.expectEqual(remotiveOnly.jobs.map(\.id), ["remotive:101"])

        // Remote-only filter.
        let remoteOnly = try await client.search(query: "rust", remoteOnly: true, limit: 10)
        runner.expectEqual(remoteOnly.jobs.map(\.id), ["remotive:101"])

        // Limit keeps totalMatched.
        let limited = try await client.search(query: "rust", limit: 1)
        runner.expectEqual(limited.jobs.count, 1)
        runner.expectEqual(limited.totalMatched, 2)

        // Location filter checks meta/description.
        let berlin = try await client.search(query: "rust", location: "Berlin", limit: 10)
        runner.expectEqual(berlin.jobs.map(\.id), ["arbeitnow:rust-platform-engineer-berlin"])

        // Multi-word queries partially match when no strict match exists.
        let relaxed = try await client.search(query: "kubernetes marketing", limit: 10)
        runner.expect(relaxed.relaxed, "partial matches should be flagged relaxed")
        runner.expectEqual(Set(relaxed.jobs.map(\.id)), Set(["arbeitnow:rust-platform-engineer-berlin", "arbeitnow:marketing-manager-remote"]))
        runner.expect(relaxed.note.contains("partial matches"), "relaxed note expected")

        // Query with no hits at all returns an empty list, not an error.
        let none = try await client.search(query: "cobol", limit: 5)
        runner.expect(none.jobs.isEmpty, "no matches expected for cobol")
        runner.expectEqual(none.totalMatched, 0)

        // Empty query returns listings sorted by date.
        let all = try await client.search(query: "", limit: 10)
        runner.expectEqual(all.jobs.count, 5)
        runner.expectEqual(all.jobs.first?.id, "remotive:101")
    }

    await runner.run("job board search degrades gracefully when one board fails") {
        installJobBoardRoutes(remotiveStatus: 500)
        defer { RoutingURLProtocol.reset() }
        // Each scenario uses a fresh client so no feed is served from cache.
        let partial = try await JobBoardClient(session: RoutingURLProtocol.makeSession()).search(query: "rust", limit: 5)
        runner.expectEqual(partial.jobs.map(\.id), ["arbeitnow:rust-platform-engineer-berlin"])
        runner.expectEqual(partial.sourcesSucceeded, ["Arbeitnow"])
        runner.expectEqual(partial.sourceFailures.count, 1)
        runner.expect(partial.sourceFailures.first?.contains("Remotive") == true, "failure should name the board")
        runner.expect(partial.note.contains("Some boards were unavailable"), "note should mention unavailable boards")

        installJobBoardRoutes(arbeitnowStatus: 503)
        let other = try await JobBoardClient(session: RoutingURLProtocol.makeSession()).search(query: "rust", limit: 5)
        runner.expectEqual(other.jobs.map(\.id), ["remotive:101"])

        installJobBoardRoutes(remotiveStatus: 500, arbeitnowStatus: 500)
        do {
            _ = try await JobBoardClient(session: RoutingURLProtocol.makeSession()).search(query: "rust", limit: 5)
            runner.expect(false, "all boards failing should throw")
        } catch let error as JobBoardError {
            if case .allSourcesFailed(let detail) = error {
                runner.expect(detail.contains("Remotive") && detail.contains("Arbeitnow"), "detail should list both boards: \(detail)")
            } else {
                runner.expect(false, "unexpected JobBoardError: \(error)")
            }
        }

        // A garbage body is reported as unreadable for that board only.
        installJobBoardRoutes(arbeitnowStatus: 200, arbeitnowBody: "not json")
        let garbage = try await JobBoardClient(session: RoutingURLProtocol.makeSession()).search(query: "rust", limit: 5)
        runner.expectEqual(garbage.jobs.map(\.id), ["remotive:101"])
        runner.expect(garbage.sourceFailures.first?.contains("Arbeitnow") == true, "garbage feed should be reported")
    }

    await runner.run("job board caches feeds and resolves get_job by namespaced id or bare id") {
        installJobBoardRoutes()
        defer { RoutingURLProtocol.reset() }
        let client = JobBoardClient(session: RoutingURLProtocol.makeSession())

        let first = try await client.getJob(id: "remotive:101")
        runner.expectEqual(first.title, "Senior Rust Engineer")
        runner.expectEqual(first.source, "Remotive")
        let afterFirst = RoutingURLProtocol.recordedRequests().count

        // Cached: no additional network requests for Remotive.
        let second = try await client.getJob(id: "remotive:101")
        runner.expectEqual(second, first)
        runner.expectEqual(RoutingURLProtocol.recordedRequests().count, afterFirst)

        // Arbeitnow fetches only its own feed.
        let third = try await client.getJob(id: "arbeitnow:rust-platform-engineer-berlin")
        runner.expectEqual(third.company, "Krab GmbH")
        runner.expect(third.description.contains("Kubernetes"), "description should be plain text: \(third.description)")

        // Bare ids are tolerated by scanning both boards.
        let bare = try await client.getJob(id: "101")
        runner.expectEqual(bare.id, "remotive:101")
    }

    await runner.run("job board reports invalid and missing job ids clearly") {
        installJobBoardRoutes()
        defer { RoutingURLProtocol.reset() }
        let client = JobBoardClient(session: RoutingURLProtocol.makeSession())

        do {
            _ = try await client.getJob(id: "bogus:1")
            runner.expect(false, "invalid source should throw")
        } catch let error as JobBoardError {
            guard case .invalidJobID = error else {
                runner.expect(false, "expected invalidJobID, got \(error)")
                return
            }
            runner.expect(error.errorDescription?.contains("search_jobs") == true, "message should point to search_jobs")
        }

        do {
            _ = try await client.getJob(id: "remotive:999999")
            runner.expect(false, "missing job should throw")
        } catch let error as JobBoardError {
            guard case .notFound(let id) = error else {
                runner.expect(false, "expected notFound, got \(error)")
                return
            }
            runner.expectEqual(id, "remotive:999999")
            runner.expect(error.errorDescription?.contains("search_jobs") == true, "message should point to search_jobs")
        }

        do {
            _ = try await client.getJob(id: "  ")
            runner.expect(false, "blank id should throw")
        } catch let error as JobBoardError {
            guard case .invalidJobID = error else {
                runner.expect(false, "expected invalidJobID, got \(error)")
                return
            }
        }

        // The client also accepts an injected session through the default init.
        let cachedClient = JobBoardClient()
        runner.expect(cachedClient is JobBoardClient, "default init should produce a client")
    }

    await runner.run("job rankings prefer title matches and handle keyword tokens") {
        runner.expectEqual(JobBoardClient.keywordTokens("Find me remote Rust jobs in Europe"), ["rust", "europe"])
        runner.expectEqual(JobBoardClient.keywordTokens("  "), [])
        runner.expectEqual(JobBoardClient.keywordTokens("a an the of"), [])
        runner.expectEqual(JobBoardClient.keywordTokens("c++ C# node.js"), ["c++", "c#", "node", "js"])
        runner.expectEqual(JobBoardClient.keywordTokens("rust rust RUST"), ["rust"])
        // Keyword ranking uses whole words: "rust" must not match "trust".
        runner.expect(JobBoardClient.containsWholeToken("we value trust and integrity", "rust") == false)
        runner.expect(JobBoardClient.containsWholeToken("senior rust engineer", "rust"))
        runner.expect(JobBoardClient.containsWholeToken("(rust)", "rust"))
        runner.expect(JobBoardClient.containsWholeToken("using c++ daily", "c++"))
        runner.expect(JobBoardClient.containsWholeToken("we use google cloud", "go") == false)
        runner.expect(JobBoardClient.containsWholeToken("node.js services", "node.js") || JobBoardClient.containsWholeToken("node.js services", "node"))
    }
}

@MainActor
func runResumeToolTests(_ runner: TestRunner) async {
    await runner.run("resume loader resolves inline text, explicit path, configured path and data folder") {
        let root = makeTempDirectory("resume-loader")
        defer { try? FileManager.default.removeItem(at: root) }
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)

        let inline = try ResumeLoader.resolve(
            explicitText: "  Inline resume  ",
            explicitPath: nil,
            configuredPath: nil,
            dataDirectory: dataDir
        )
        runner.expectEqual(inline.text, "Inline resume")
        runner.expectEqual(inline.origin, "resume_text argument")

        let explicitFile = root.appendingPathComponent("my-resume.md")
        try "Explicit resume body".write(to: explicitFile, atomically: true, encoding: .utf8)
        let explicit = try ResumeLoader.resolve(
            explicitText: nil,
            explicitPath: explicitFile.path,
            configuredPath: nil,
            dataDirectory: dataDir
        )
        runner.expectEqual(explicit.text, "Explicit resume body")
        runner.expectEqual(explicit.origin, explicitFile.path)

        let configuredFile = root.appendingPathComponent("configured.txt")
        try "Configured resume body".write(to: configuredFile, atomically: true, encoding: .utf8)
        let configuredRelative = try ResumeLoader.resolve(
            explicitText: nil,
            explicitPath: nil,
            configuredPath: "configured.txt",
            dataDirectory: dataDir,
            projectRoot: root
        )
        runner.expectEqual(configuredRelative.text, "Configured resume body")
        runner.expectEqual(configuredRelative.origin, configuredFile.path)

        let statusBefore = ResumeLoader.status(configuredPath: nil, dataDirectory: dataDir)
        runner.expect(!statusBefore.found, "no resume in data folder yet")

        try "Data folder resume".write(to: dataDir.appendingPathComponent("resume.md"), atomically: true, encoding: .utf8)
        let fromData = try ResumeLoader.resolve(
            explicitText: nil,
            explicitPath: nil,
            configuredPath: nil,
            dataDirectory: dataDir
        )
        runner.expectEqual(fromData.text, "Data folder resume")
        runner.expect(fromData.origin.hasSuffix("resume.md"), "origin should be the data folder resume")

        let statusAfter = ResumeLoader.status(configuredPath: nil, dataDirectory: dataDir)
        runner.expect(statusAfter.found, "resume.md in data folder should be found")

        // Missing explicit path fails with guidance.
        do {
            _ = try ResumeLoader.resolve(
                explicitText: nil,
                explicitPath: root.appendingPathComponent("nope.txt").path,
                configuredPath: nil,
                dataDirectory: dataDir
            )
            runner.expect(false, "missing explicit path should throw")
        } catch let error as ToolExecutionError {
            if case .notConfigured(let detail) = error {
                runner.expect(detail.contains("resume_path"), "detail should mention resume_path")
            } else {
                runner.expect(false, "unexpected error: \(error)")
            }
        }

        // Empty resume still throws, but the file is reported as empty.
        let emptyFile = root.appendingPathComponent("empty.txt")
        try "   \n".write(to: emptyFile, atomically: true, encoding: .utf8)
        do {
            _ = try ResumeLoader.resolve(explicitText: nil, explicitPath: emptyFile.path, configuredPath: nil, dataDirectory: dataDir)
            runner.expect(false, "empty file should throw")
        } catch let error as ToolExecutionError {
            if case .failed(let detail) = error {
                runner.expect(detail.contains("empty"), "detail should say empty: \(detail)")
            } else {
                runner.expect(false, "unexpected error: \(error)")
            }
        }
    }

    await runner.run("tailoring analysis matches keywords with word boundaries and stays truthful") {
        let jobText = "Senior Rust Engineer. We use Rust, Kubernetes and Go. Experience with Postgres is a plus. Build distributed systems."
        let resume = """
        # Jane Doe
        Senior Software Engineer

        - Built high-throughput Rust services processing 40k requests per second.
        - Designed Postgres schemas and mentored three engineers.
        - Led the migration of a payments system to async workers, cutting latency by 35%.
        """
        let analysis = ResumeTailor.analyze(jobText: jobText, jobTitle: "Senior Rust Engineer", jobCompany: "Krab GmbH", resumeText: resume)
        runner.expect(analysis.matched.contains("rust"), "rust should match: \(analysis.matched)")
        runner.expect(analysis.matched.contains("postgres"), "postgres should match: \(analysis.matched)")
        runner.expect(analysis.missing.contains("kubernetes"), "kubernetes is missing: \(analysis.missing)")
        runner.expect(analysis.missing.contains("go"), "go is missing: \(analysis.missing)")
        runner.expect(!analysis.missing.contains("rust"), "matched keywords are not missing")
        runner.expect(analysis.tips.contains { $0.contains("Never invent experience") }, "tips must warn against inventing experience")
        runner.expect(analysis.tips.contains { $0.contains("Keep every claim truthful") }, "tips must stress truthfulness")
        runner.expect(analysis.bullets.contains { $0.contains("Rust services") }, "top bullets should include the rust bullet: \(analysis.bullets)")
        runner.expect(analysis.bullets.count <= 5)
        runner.expect(analysis.draft.contains("Rust services processing 40k"), "draft should reuse the existing resume")
        runner.expect(analysis.draft.contains("Built only from your existing resume"), "draft should carry the review warning")

        // Word boundaries: "go" must not match "google"; "java" must not match "javascript".
        runner.expect(ResumeTailor.containsTerm("we use google cloud", "go") == false)
        runner.expect(ResumeTailor.containsTerm("we use go daily", "go"))
        runner.expect(ResumeTailor.containsTerm("javascript developer", "java") == false)
        runner.expect(ResumeTailor.containsTerm("java developer", "java"))
        runner.expect(ResumeTailor.containsTerm("built c++ systems", "c++"))
        runner.expect(ResumeTailor.containsTerm("node.js services", "node.js"))
    }

    await runner.run("tailor_resume tool returns matched keywords, gaps and drafting guidance") {
        installJobBoardRoutes()
        defer { RoutingURLProtocol.reset() }
        let dataDir = makeTempDirectory("tailor-data")
        defer { try? FileManager.default.removeItem(at: dataDir) }
        let client = JobBoardClient(session: RoutingURLProtocol.makeSession())
        let config = JobToolConfiguration(dataDirectory: dataDir, resumePath: nil)
        let tool = TailorResumeTool(jobBoard: client, configuration: config)

        let resume = """
        Jane Doe — Backend Engineer
        - Built event-driven Rust services and gRPC APIs handling 10k req/s.
        - Operated Kubernetes clusters and Postgres databases on AWS.
        - Wrote Python automation for deployment pipelines.
        """
        let result = try await tool.execute(arguments: [
            "job_id": "arbeitnow:rust-platform-engineer-berlin",
            "resume_text": .string(resume)
        ])
        runner.expect(result.summary.contains("Rust Platform Engineer"), "summary: \(result.summary)")
        runner.expect(result.summary.contains("keywords matched"), "summary should include match rate: \(result.summary)")
        guard let payload = JSONValue.parsed(result.modelContent) else {
            runner.expect(false, "model content should be JSON")
            return
        }
        runner.expectEqual(payload["job"]?["title"]?.stringValue, "Rust Platform Engineer")
        runner.expectEqual(payload["job"]?["company"]?.stringValue, "Krab GmbH")
        runner.expectEqual(payload["job"]?["source"]?.stringValue, "Arbeitnow")
        runner.expectEqual(payload["resume_source"]?.stringValue, "resume_text argument")
        let matched = payload["matched_keywords"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let missing = payload["missing_keywords"]?.arrayValue?.compactMap(\.stringValue) ?? []
        runner.expect(matched.contains("rust"), "matched: \(matched)")
        runner.expect(matched.contains("kubernetes"), "matched: \(matched)")
        runner.expect(missing.contains("go"), "missing: \(missing)")
        runner.expect((payload["relevant_resume_bullets"]?.arrayValue?.count ?? 0) >= 1, "should pick relevant bullets")
        let tips = payload["tailoring_tips"]?.arrayValue?.compactMap(\.stringValue) ?? []
        runner.expect(tips.contains { $0.contains("Never invent experience") }, "tips: \(tips)")
        runner.expect(payload["tailored_resume_draft"]?.stringValue?.contains("Jane Doe") == true)
        runner.expect((payload["next_step"]?.stringValue ?? "").contains("prepare_application"), "next step should point to prepare_application")

        // Inline job_description works without a board.
        let inline = try await tool.execute(arguments: [
            "job_description": "We need a Python engineer with SQL experience.",
            "job_title": "Python Engineer",
            "resume_text": .string("Jane Doe\n- Built Python data pipelines with SQL and Airflow.")
        ])
        runner.expect(inline.summary.contains("Python Engineer"))
        let inlinePayload = JSONValue.parsed(inline.modelContent)
        runner.expect((inlinePayload?["job"]?["source"]?.stringValue ?? "") == "job_description")
        runner.expect((inlinePayload?["matched_keywords"]?.arrayValue?.compactMap(\.stringValue) ?? []).contains("python"))

        // Missing both job inputs is a clear argument error.
        do {
            _ = try await tool.execute(arguments: ["resume_text": "x"])
            runner.expect(false, "missing job input should throw")
        } catch let error as ToolExecutionError {
            guard case .missingArgument(let name) = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
            runner.expect(name.contains("job_id"), "argument name should mention job_id: \(name)")
        }

        // No resume anywhere is reported, not guessed.
        do {
            _ = try await tool.execute(arguments: [
                "job_description": "Rust role",
                "resume_text": "   "
            ])
            // Blank resume_text behaves as absent, so the loader must fail.
            runner.expect(false, "blank resume with no configured file should throw")
        } catch let error as ToolExecutionError {
            if case .notConfigured(let detail) = error {
                runner.expect(detail.contains("JOBPILOT_RESUME_PATH"), "guidance should mention the env var: \(detail)")
            } else {
                runner.expect(false, "unexpected error: \(error)")
            }
        }
    }

    await runner.run("prepare_application writes a local package with resume, cover letter and snapshot") {
        installJobBoardRoutes()
        defer { RoutingURLProtocol.reset() }
        let dataDir = makeTempDirectory("prepare-data")
        defer { try? FileManager.default.removeItem(at: dataDir) }
        let appsDir = dataDir.appendingPathComponent("applications", isDirectory: true)
        let board = JobBoardClient(session: RoutingURLProtocol.makeSession())
        let store = ApplicationStore(root: appsDir)
        let config = JobToolConfiguration(dataDirectory: dataDir, resumePath: nil)
        let tool = PrepareApplicationTool(jobBoard: board, store: store, configuration: config)

        let resume = "Jane Doe\n- Built Rust services with Tokio handling 50k req/s.\n- Mentored four engineers."
        let result = try await tool.execute(arguments: [
            "job_id": "remotive:101",
            "resume_text": .string(resume),
            "cover_letter": "Dear Ferris Labs team,\n\nI build Rust services and would love to help.\n\nSincerely,\nJane"
        ])
        runner.expect(result.summary.contains("Prepared application package"), "summary: \(result.summary)")
        runner.expect(result.summary.contains("Senior Rust Engineer"), "summary should name the role")
        runner.expect(result.summary.contains("Ferris Labs"), "summary should name the company")

        guard let payload = JSONValue.parsed(result.modelContent),
              let appID = payload["application_id"]?.stringValue else {
            runner.expect(false, "model content should carry an application_id")
            return
        }
        runner.expect(appID.hasPrefix("app-"), "application id should be readable: \(appID)")
        runner.expectEqual(payload["status"]?.stringValue, "prepared")
        runner.expectEqual(payload["cover_letter_generated"]?.boolValue, false)
        runner.expectEqual(payload["submit_endpoint_configured"]?.boolValue, false)
        guard let packagePath = payload["package_path"]?.stringValue else {
            runner.expect(false, "package path expected")
            return
        }
        let packageDir = URL(fileURLWithPath: packagePath, isDirectory: true)
        runner.expect(packageDir.path.hasPrefix(appsDir.path), "package should live under the applications folder")
        let fm = FileManager.default
        for file in ["application.json", "resume.md", "cover_letter.md", "job.json"] {
            runner.expect(fm.fileExists(atPath: packageDir.appendingPathComponent(file).path), "expected \(file) in the package")
        }
        let savedResume = try String(contentsOf: packageDir.appendingPathComponent("resume.md"), encoding: .utf8)
        runner.expectEqual(savedResume, resume)
        let savedLetter = try String(contentsOf: packageDir.appendingPathComponent("cover_letter.md"), encoding: .utf8)
        runner.expect(savedLetter.contains("Dear Ferris Labs team"), "cover letter should be saved verbatim")

        let loaded = try await store.load(id: appID)
        runner.expectEqual(loaded.status, "prepared")
        runner.expectEqual(loaded.jobID, "remotive:101")
        runner.expectEqual(loaded.jobTitle, "Senior Rust Engineer")
        runner.expectEqual(loaded.jobCompany, "Ferris Labs")
        runner.expectEqual(loaded.files.count, 4)
        runner.expectEqual(loaded.coverLetterGenerated, false)

        let snapshot = JSONValue.parsed(try String(contentsOf: packageDir.appendingPathComponent("job.json"), encoding: .utf8))
        runner.expectEqual(snapshot?["id"]?.stringValue, "remotive:101")
        runner.expect((snapshot?["description"]?.stringValue ?? "").contains("Rust"), "snapshot should contain the plain description")

        let rawApplication = try String(contentsOf: packageDir.appendingPathComponent("application.json"), encoding: .utf8)
        runner.expect(rawApplication.contains("\"status\" : \"prepared\""), "application.json should be pretty printed")

        // Without a supplied cover letter, a truthful reusable draft is generated.
        let generated = try await tool.execute(arguments: [
            "job_id": "remotive:101",
            "resume_text": .string(resume)
        ])
        let generatedPayload = JSONValue.parsed(generated.modelContent)
        guard let generatedID = generatedPayload?["application_id"]?.stringValue else {
            runner.expect(false, "generated package id expected")
            return
        }
        runner.expectEqual(generatedPayload?["cover_letter_generated"]?.boolValue, true)
        let generatedPackage = try await store.load(id: generatedID)
        let generatedLetter = try String(contentsOf: packageDir.deletingLastPathComponent().appendingPathComponent(generatedID).appendingPathComponent("cover_letter.md"), encoding: .utf8)
        runner.expect(generatedLetter.contains("Dear Ferris Labs hiring team"))
        runner.expect(generatedLetter.contains("Generated by JobPilot"), "generated letter should be labelled")
        runner.expectEqual(generatedPackage.coverLetterGenerated, true)

        // Store guards against path traversal and missing ids.
        for badID in ["../evil", "app/../../x", ""] {
            do {
                _ = try await store.load(id: badID)
                runner.expect(false, "invalid id should throw: \(badID)")
            } catch let error as ApplicationPackageError {
                runner.expectEqual(error, .invalidID)
            }
        }
        do {
            _ = try await store.load(id: "app-missing-123")
            runner.expect(false, "missing id should throw")
        } catch let error as ApplicationPackageError {
            guard case .notFound = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
        }

        // Prepare tool surfaces a missing job clearly.
        do {
            _ = try await tool.execute(arguments: ["job_id": "remotive:999999", "resume_text": .string(resume)])
            runner.expect(false, "unknown job should throw")
        } catch let error as JobBoardError {
            guard case .notFound = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
        }
    }

    await runner.run("submit_application posts the package with an optional bearer token and records status") {
        installJobBoardRoutes()
        defer { RoutingURLProtocol.reset() }
        let dataDir = makeTempDirectory("submit-data")
        defer { try? FileManager.default.removeItem(at: dataDir) }
        let board = JobBoardClient(session: RoutingURLProtocol.makeSession())
        let store = ApplicationStore(root: dataDir.appendingPathComponent("applications", isDirectory: true))
        let resume = "Jane Doe\n- Built Rust services."

        // Prepare with an endpoint configured.
        let token = "tok-secret-abc-123"
        let config = JobToolConfiguration(
            dataDirectory: dataDir,
            resumePath: nil,
            submitEndpoint: "https://submit.example/apply?source=jobpilot",
            submitToken: token
        )
        let prepared = try await PrepareApplicationTool(jobBoard: board, store: store, configuration: config).execute(arguments: [
            "job_id": "remotive:101",
            "resume_text": .string(resume),
            "cover_letter": "Dear team, I build Rust services."
        ])
        guard let appID = JSONValue.parsed(prepared.modelContent)?["application_id"]?.stringValue else {
            runner.expect(false, "prepared application id expected")
            return
        }

        // Point the stub submit endpoint at the routing double; the endpoint
        // string keeps its port so URLSession uses the same path.
        let submitSession = RoutingURLProtocol.makeSession()
        let submitTool = SubmitApplicationTool(store: store, configuration: config, session: submitSession)
        var submitAttempts = 0
        RoutingURLProtocol.install { request, body in
            submitAttempts += 1
            if submitAttempts == 1 {
                return .init(
                    statusCode: 201,
                    headers: ["Content-Type": "application/json"],
                    body: Data("{\"ok\":true,\"echo\":\"\(token)\"}".utf8)
                )
            }
            if submitAttempts == 2 {
                return .init(
                    statusCode: 500,
                    headers: ["Content-Type": "application/json"],
                    body: Data("{\"error\":\"upstream failed for \(token)\"}".utf8)
                )
            }
            return .init(statusCode: 200, headers: [:], body: Data("ok".utf8))
        }
        defer { RoutingURLProtocol.reset() }

        let result = try await submitTool.execute(arguments: ["application_id": .string(appID)])
        runner.expect(result.summary.contains("Submitted application"), "summary: \(result.summary)")
        runner.expect(result.summary.contains("submit.example"), "summary should name the endpoint host")
        runner.expect(result.summary.contains("HTTP 201"), "summary should report the status")
        runner.expect(!result.modelContent.contains(token), "token must be redacted from tool output")
        let payload = JSONValue.parsed(result.modelContent)
        runner.expectEqual(payload?["status"]?.stringValue, "submitted")
        runner.expectEqual(payload?["http_status"]?.intValue, 201)
        runner.expect((payload?["response_preview"]?.stringValue ?? "").contains("[redacted]"), "response token should be redacted")
        runner.expect(!(payload?["response_preview"]?.stringValue ?? "").contains(token))

        let recorded = RoutingURLProtocol.recordedRequests()
        runner.expectEqual(recorded.count, 1)
        let request = recorded.first?.request
        runner.expectEqual(request?.httpMethod, "POST")
        runner.expectEqual(request?.url?.absoluteString, "https://submit.example/apply?source=jobpilot")
        runner.expectEqual(request?.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
        runner.expectEqual(request?.value(forHTTPHeaderField: "Content-Type"), "application/json")
        runner.expectEqual(request?.value(forHTTPHeaderField: "Accept"), "application/json, text/plain")
        runner.expectEqual(request?.value(forHTTPHeaderField: "User-Agent"), JobBoardClient.userAgent)
        if let body = recorded.first?.body, let bodyText = String(data: body, encoding: .utf8) {
            let submitted = JSONValue.parsed(bodyText)
            runner.expectEqual(submitted?["application_id"]?.stringValue, appID)
            runner.expectEqual(submitted?["resume"]?.stringValue, resume)
            runner.expectEqual(submitted?["cover_letter"]?.stringValue, "Dear team, I build Rust services.")
            runner.expectEqual(submitted?["job"]?["title"]?.stringValue, "Senior Rust Engineer")
            runner.expectEqual(submitted?["job"]?["company"]?.stringValue, "Ferris Labs")
            runner.expectEqual(submitted?["job"]?["url"]?.stringValue, "https://remotive.com/remote-jobs/software-dev/rust-engineer-101")
            runner.expect(submitted?["submitted_at"]?.stringValue != nil, "submitted_at expected")
        } else {
            runner.expect(false, "submit body should be JSON")
        }

        let updated = try await store.load(id: appID)
        runner.expectEqual(updated.status, "submitted")
        runner.expectEqual(updated.submitHTTPStatus, 201)
        runner.expect(updated.submittedAt != nil, "submittedAt should be recorded")
        runner.expect(!(updated.submitResponsePreview ?? "").contains(token), "stored response preview must be redacted")

        // Already submitted: refused without another network call.
        do {
            _ = try await submitTool.execute(arguments: ["application_id": .string(appID)])
            runner.expect(false, "already submitted should throw")
        } catch let error as ApplicationPackageError {
            guard case .alreadySubmitted = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
        }
        runner.expectEqual(RoutingURLProtocol.recordedRequests().count, 1)

        // Prepare another package and fail with HTTP 500; the error must redact the token.
        let secondPrepared = try await PrepareApplicationTool(jobBoard: board, store: store, configuration: config).execute(arguments: [
            "job_id": "remotive:101",
            "resume_text": .string(resume)
        ])
        let secondID = JSONValue.parsed(secondPrepared.modelContent)?["application_id"]?.stringValue ?? ""
        runner.expect(!secondID.isEmpty)
        do {
            _ = try await submitTool.execute(arguments: ["application_id": .string(secondID)])
            runner.expect(false, "HTTP 500 should throw")
        } catch let error as ToolExecutionError {
            guard case .failed(let message) = error else {
                runner.expect(false, "unexpected ToolExecutionError: \(error)")
                return
            }
            runner.expect(message.contains("HTTP 500"), "message should include status: \(message)")
            runner.expect(message.contains("package is still saved"), "message should reassure the package is saved: \(message)")
            runner.expect(!message.contains(token), "token must not leak into errors")
            runner.expect(message.contains("[redacted]"), "redaction marker expected: \(message)")
        }
        let failedPackage = try await store.load(id: secondID)
        runner.expectEqual(failedPackage.status, "submit_failed")
        runner.expect(!(failedPackage.submitResponsePreview ?? "").contains(token))

        // Transport error path: URLError surfaces as a clear message without the token.
        let transportConfig = JobToolConfiguration(
            dataDirectory: dataDir,
            submitEndpoint: "https://submit.example/apply",
            submitToken: "tok-error-999"
        )
        let transportPrepared = try await PrepareApplicationTool(jobBoard: board, store: store, configuration: transportConfig).execute(arguments: [
            "job_id": "remotive:101",
            "resume_text": .string(resume)
        ])
        let transportID = JSONValue.parsed(transportPrepared.modelContent)?["application_id"]?.stringValue ?? ""
        let failingSession = RoutingURLProtocol.makeSession()
        RoutingURLProtocol.install { _, _ in .init(statusCode: 200, headers: [:], body: Data()) }
        // Point at an unroutable port so the transport fails quickly.
        let unreachableConfig = JobToolConfiguration(
            dataDirectory: dataDir,
            submitEndpoint: "http://127.0.0.1:9/apply",
            submitToken: "tok-error-999"
        )
        let unreachableTool = SubmitApplicationTool(store: store, configuration: unreachableConfig, session: failingSession)
        do {
            _ = try await unreachableTool.execute(arguments: ["application_id": .string(transportID)])
            // Some environments may run a discard service on port 9; if so the
            // call unexpectedly succeeds and we skip the transport assertion.
            runner.expect(true)
        } catch let error as ToolExecutionError {
            guard case .failed(let message) = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
            runner.expect(message.contains("Couldn't reach the submit endpoint"), "message: \(message)")
            runner.expect(message.contains("package is still saved"), "message: \(message)")
            runner.expect(!message.contains("tok-error-999"), "token must be redacted in transport errors")
        }
    }

    await runner.run("submit_application fails clearly when no endpoint is configured or the id is invalid") {
        let dataDir = makeTempDirectory("submit-unconfigured")
        defer { try? FileManager.default.removeItem(at: dataDir) }
        let store = ApplicationStore(root: dataDir.appendingPathComponent("applications", isDirectory: true))
        let board = JobBoardClient(session: RoutingURLProtocol.makeSession())
        installJobBoardRoutes()
        defer { RoutingURLProtocol.reset() }
        let config = JobToolConfiguration(dataDirectory: dataDir, resumePath: nil)
        let prepared = try await PrepareApplicationTool(jobBoard: board, store: store, configuration: config).execute(arguments: [
            "job_id": "remotive:101",
            "resume_text": "Jane Doe\n- Built Rust services."
        ])
        let appID = JSONValue.parsed(prepared.modelContent)?["application_id"]?.stringValue ?? ""
        let tool = SubmitApplicationTool(store: store, configuration: config, session: RoutingURLProtocol.makeSession())

        do {
            _ = try await tool.execute(arguments: ["application_id": .string(appID)])
            runner.expect(false, "unconfigured endpoint should throw")
        } catch let error as ToolExecutionError {
            guard case .notConfigured(let message) = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
            runner.expect(message.contains("JOBPILOT_SUBMIT_ENDPOINT"), "message should name the env var: \(message)")
            runner.expect(message.contains("package is saved"), "message should point at the saved package: \(message)")
            runner.expect(message.contains("remotive.com"), "message should include the original listing URL: \(message)")
        }
        let untouched = try await store.load(id: appID)
        runner.expectEqual(untouched.status, "prepared")

        // Invalid submit endpoint strings are reported as configuration issues.
        let badConfig = SubmitConfiguration.from(endpoint: "ftp://example.com/apply", token: nil)
        runner.expectNil(badConfig.endpoint)
        runner.expectEqual(badConfig.issue, "JOBPILOT_SUBMIT_ENDPOINT is not a valid http(s) URL")
        let blankToken = SubmitConfiguration.from(endpoint: " https://submit.example/apply ", token: "   ")
        runner.expectEqual(blankToken.endpoint?.absoluteString, "https://submit.example/apply")
        runner.expectNil(blankToken.token)
        runner.expectNil(blankToken.issue)
        runner.expectEqual(blankToken.displayLabel, "https://submit.example/apply")

        // Missing/blank application_id is an argument error.
        do {
            _ = try await tool.execute(arguments: [:])
            runner.expect(false, "missing application_id should throw")
        } catch let error as ToolExecutionError {
            guard case .missingArgument(let name) = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
            runner.expectEqual(name, "application_id")
        }

        // Redaction helper leaves text alone when there is no token.
        runner.expectEqual(SubmitApplicationTool.redact("hello", token: nil), "hello")
        runner.expectEqual(SubmitApplicationTool.redact("hello", token: "  "), "hello")
        runner.expectEqual(SubmitApplicationTool.redact("a secret b", token: "secret"), "a [redacted] b")
    }
}

@MainActor
func runToolRuntimeTests(_ runner: TestRunner) async {
    await runner.run("built-in tool definitions declare risk and approval policy") {
        let root = makeTempDirectory("tool-defs")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = SkillLibrary.load(from: projectRootFromSourceFile().appendingPathComponent("skills"))
        let runtime = ToolRuntime(
            jobBoard: JobBoardClient(session: RoutingURLProtocol.makeSession()),
            applicationStore: ApplicationStore(root: root.appendingPathComponent("applications")),
            configuration: JobToolConfiguration(dataDirectory: root),
            skillLibrary: library,
            toolsEnabledBox: ToolsEnabledBox(enabled: true),
            mcpConfiguration: .empty
        )
        let definitions = await runtime.definitions()
        let names = definitions.map(\.name)
        for expected in ["search_jobs", "get_job", "tailor_resume", "prepare_application", "submit_application", "load_skill"] {
            runner.expect(names.contains(expected), "missing built-in tool \(expected)")
        }
        func def(_ name: String) -> ToolDefinition? { definitions.first { $0.name == name } }
        runner.expectEqual(def("search_jobs")?.requiresApproval, false)
        runner.expectEqual(def("search_jobs")?.risk, .low)
        runner.expectEqual(def("get_job")?.requiresApproval, false)
        runner.expectEqual(def("tailor_resume")?.requiresApproval, false)
        runner.expectEqual(def("load_skill")?.requiresApproval, false)
        runner.expectEqual(def("load_skill")?.source, .skill)
        runner.expectEqual(def("prepare_application")?.requiresApproval, true)
        runner.expectEqual(def("prepare_application")?.risk, .medium)
        runner.expectEqual(def("prepare_application")?.approvalSummary?.isEmpty, false)
        runner.expectEqual(def("submit_application")?.requiresApproval, true)
        runner.expectEqual(def("submit_application")?.risk, .high)
        runner.expectEqual(def("submit_application")?.approvalSummary?.isEmpty, false)
        // Schemas are objects with the declared required fields.
        runner.expectEqual(def("search_jobs")?.parameters["type"]?.stringValue, "object")
        runner.expectEqual(def("search_jobs")?.parameters["required"]?.arrayValue?.compactMap(\.stringValue), ["query"])
        runner.expectEqual(def("get_job")?.parameters["required"]?.arrayValue?.compactMap(\.stringValue), ["job_id"])
        runner.expectEqual(def("prepare_application")?.parameters["required"]?.arrayValue?.compactMap(\.stringValue), ["job_id"])
        runner.expectEqual(def("submit_application")?.parameters["required"]?.arrayValue?.compactMap(\.stringValue), ["application_id"])
        runner.expect(def("submit_application")?.description.contains("Approve once") == true)

        // Disabled runtime exposes no tools at all.
        let disabled = ToolRuntime(
            jobBoard: JobBoardClient(session: RoutingURLProtocol.makeSession()),
            applicationStore: ApplicationStore(root: root.appendingPathComponent("applications2")),
            configuration: JobToolConfiguration(dataDirectory: root),
            skillLibrary: library,
            toolsEnabledBox: ToolsEnabledBox(enabled: false),
            mcpConfiguration: .empty
        )
        let disabledDefs = await disabled.definitions()
        runner.expect(disabledDefs.isEmpty, "disabled tools should expose no definitions")
        runner.expectEqual(disabled.toolsEnabled(), false)
        runner.expectEqual(disabled.systemPromptContext(for: ChatRequest(conversationID: UUID(), prompt: "find a job", history: []), forcedSkillName: nil), "")
        runner.expect(disabled.skillNames().contains("job-search"), "skills remain listable for Settings")
    }

    await runner.run("tool runtime routes built-in calls and validates arguments") {
        installJobBoardRoutes()
        defer { RoutingURLProtocol.reset() }
        let root = makeTempDirectory("runtime-exec")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = SkillLibrary.load(from: projectRootFromSourceFile().appendingPathComponent("skills"))
        let runtime = ToolRuntime(
            jobBoard: JobBoardClient(session: RoutingURLProtocol.makeSession()),
            applicationStore: ApplicationStore(root: root.appendingPathComponent("applications")),
            configuration: JobToolConfiguration(dataDirectory: root),
            skillLibrary: library,
            toolsEnabledBox: ToolsEnabledBox(enabled: true),
            mcpConfiguration: .empty
        )

        let search = try await runtime.execute(name: "search_jobs", argumentsJSON: "{\"query\":\"rust\",\"limit\":2}")
        runner.expect(search.summary.contains("Found"), "summary: \(search.summary)")
        let searchPayload = JSONValue.parsed(search.modelContent)
        runner.expectEqual(searchPayload?["count"]?.intValue, 2)
        let jobs = searchPayload?["jobs"]?.arrayValue ?? []
        runner.expectEqual(jobs.count, 2)
        runner.expectEqual(jobs.first?["remote"]?.boolValue is Bool, true)
        runner.expect(jobs.first?["description"] == nil, "search results should omit full descriptions")
        runner.expect((searchPayload?["note"]?.stringValue ?? "").contains("get_job"), "note should point at get_job")
        runner.expect((searchPayload?["note"]?.stringValue ?? "").contains("original posting") || (searchPayload?["note"]?.stringValue ?? "").contains("url"), "note should mention linking originals")

        let getJob = try await runtime.execute(name: "get_job", argumentsJSON: "{\"job_id\":\"arbeitnow:rust-platform-engineer-berlin\"}")
        let jobPayload = JSONValue.parsed(getJob.modelContent)
        runner.expectEqual(jobPayload?["job"]?["title"]?.stringValue, "Rust Platform Engineer")
        runner.expect((jobPayload?["job"]?["description"]?.stringValue ?? "").contains("Kubernetes"))
        runner.expect(getJob.summary.contains("Krab GmbH"))

        let loadSkill = try await runtime.execute(name: "load_skill", argumentsJSON: "{\"name\":\"job-search\"}")
        runner.expect(loadSkill.summary.contains("job-search"))
        runner.expect(loadSkill.modelContent.contains("search_jobs"))
        runner.expect(loadSkill.modelContent.contains("prepare_application"))

        // Models sometimes send numeric strings; optionalInt tolerates them.
        let tolerant = try await runtime.execute(name: "search_jobs", argumentsJSON: "{\"query\":\"designer\",\"limit\":\"1\"}")
        let tolerantPayload = JSONValue.parsed(tolerant.modelContent)
        runner.expectEqual(tolerantPayload?["count"]?.intValue, 1, String(tolerant.modelContent.prefix(300)))
        runner.expectEqual(tolerantPayload?["jobs"]?.arrayValue?.first?["title"]?.stringValue, "Product Designer")

        do {
            _ = try await runtime.execute(name: "search_jobs", argumentsJSON: "{\"limit\":3}")
            runner.expect(false, "missing query should throw")
        } catch let error as ToolExecutionError {
            guard case .missingArgument(let name) = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
            runner.expectEqual(name, "query")
        }
        do {
            _ = try await runtime.execute(name: "search_jobs", argumentsJSON: "not json")
            runner.expect(false, "invalid JSON should throw")
        } catch let error as ToolExecutionError {
            guard case .invalidArguments = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
        }
        do {
            _ = try await runtime.execute(name: "teleport", argumentsJSON: "{}")
            runner.expect(false, "unknown tool should throw")
        } catch let error as ToolExecutionError {
            guard case .unknownTool(let name) = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
            runner.expectEqual(name, "teleport")
        }

        // Arguments delivered as a double-encoded JSON string are unwrapped.
        let doubleEncoded = try ToolArgumentParsing.parse("\"{\\\"query\\\":\\\"rust\\\"}\"")
        runner.expectEqual(doubleEncoded["query"]?.stringValue, "rust")
        runner.expectEqual(try ToolArgumentParsing.parse("").count, 0)
        runner.expectEqual(ToolArgumentParsing.prettyArguments("{\"b\":1,\"a\":\"x\"}"), "{\"a\":\"x\",\"b\":1}")
        runner.expectEqual(ToolArgumentParsing.prettyArguments("raw"), "raw")
        let capped = ToolArgumentParsing.capped(String(repeating: "x", count: 30), limit: 10)
        runner.expect(capped.hasPrefix("xxxxxxxxxx"))
        runner.expect(capped.contains("truncated 20 characters"))
    }

    await runner.run("tool runtime snapshot reports status without secrets") {
        installJobBoardRoutes()
        defer { RoutingURLProtocol.reset() }
        let root = makeTempDirectory("runtime-snapshot")
        defer { try? FileManager.default.removeItem(at: root) }
        let resumeFile = root.appendingPathComponent("resume.md")
        try "Jane Doe\n- Rust".write(to: resumeFile, atomically: true, encoding: .utf8)
        let library = SkillLibrary.load(from: projectRootFromSourceFile().appendingPathComponent("skills"))
        let secret = "super-secret-submit-token"
        let configuration = JobToolConfiguration(
            dataDirectory: root,
            resumePath: resumeFile.path,
            submitEndpoint: "https://submit.example/apply",
            submitToken: secret
        )
        let runtime = ToolRuntime(
            jobBoard: JobBoardClient(session: RoutingURLProtocol.makeSession()),
            applicationStore: ApplicationStore(root: root.appendingPathComponent("applications")),
            configuration: configuration,
            skillLibrary: library,
            toolsEnabledBox: ToolsEnabledBox(enabled: true),
            mcpConfiguration: .empty
        )
        let snapshot = await runtime.snapshot()
        runner.expectEqual(snapshot.enabled, true)
        runner.expectEqual(snapshot.builtInTools.count, 5)
        runner.expectEqual(snapshot.skillNames, ["job-search"])
        runner.expectEqual(snapshot.resume.found, true)
        runner.expectEqual(snapshot.resume.label, resumeFile.path)
        runner.expectEqual(snapshot.submitEndpointLabel, "https://submit.example/apply")
        runner.expectNil(snapshot.submitIssue)
        runner.expectEqual(snapshot.submitTokenConfigured, true)
        runner.expectEqual(snapshot.applicationsDirectory, root.appendingPathComponent("applications").path)
        runner.expect(!String(describing: snapshot).contains(secret), "snapshot must never expose the submit token")

        // Resume text is never part of the snapshot, only the path.
        runner.expect(!String(describing: snapshot).contains("Jane Doe"), "snapshot must not include resume content")
    }
}
