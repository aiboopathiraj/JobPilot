import Foundation

// MARK: - Resume loading

struct ResumeResolution: Equatable, Sendable {
    let text: String
    /// Human-readable where the resume came from. Never contains the resume body.
    let origin: String
}

enum ResumeLoader {
    static let maxCharacters = 20_000
    static let maxFileBytes = 25 * 1024 * 1024

    static let candidateFileNames = ["resume.pdf", "resume.txt", "resume.md", "resume/resume.pdf", "resume/resume.txt", "resume/resume.md"]

    /// Resolves resume text using a fixed precedence:
    /// inline `resume_text` → explicit `resume_path` → configured
    /// `JOBPILOT_RESUME_PATH` → `resume.pdf` / `resume.txt` / `resume.md` in the
    /// app data folder. Plain text, Markdown, HTML and text-based PDFs work.
    static func resolve(
        explicitText: String?,
        explicitPath: String?,
        configuredPath: String?,
        dataDirectory: URL,
        projectRoot: URL? = nil
    ) throws -> ResumeResolution {
        if let inline = normalizedInlineText(explicitText) {
            return ResumeResolution(text: String(inline.prefix(maxCharacters)), origin: "resume_text argument")
        }

        if let path = normalizedPath(explicitPath) {
            let url = resolvePath(path, projectRoot: projectRoot)
            return try read(url: url, missingHint: "The resume_path argument points to a file that could not be read.")
        }

        if let path = normalizedPath(configuredPath) {
            let url = resolvePath(path, projectRoot: projectRoot)
            return try read(url: url, missingHint: "Check JOBPILOT_RESUME_PATH in .env or the path in Settings → Tools.")
        }

        for relative in candidateFileNames {
            let candidate = dataDirectory.appendingPathComponent(relative)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return try read(url: candidate, missingHint: "")
            }
        }

        throw ToolExecutionError.notConfigured(
            "No resume found. Add resume.txt, resume.md or resume.pdf in \(dataDirectory.path), set JOBPILOT_RESUME_PATH=/path/to/resume.pdf in .env (then relaunch with ./scripts/run.sh), or pass resume_path / resume_text to tailor_resume."
        )
    }

    /// Returns a location summary for Settings without reading the body.
    static func status(
        configuredPath: String?,
        dataDirectory: URL,
        projectRoot: URL? = nil
    ) -> ResumeStatus {
        if let path = normalizedPath(configuredPath) {
            let url = resolvePath(path, projectRoot: projectRoot)
            if let resolution = try? read(url: url, missingHint: "") {
                return ResumeStatus(found: true, label: resolution.origin)
            }
            return ResumeStatus(found: false, label: "JOBPILOT_RESUME_PATH not readable: \(url.path)")
        }
        for relative in candidateFileNames {
            let candidate = dataDirectory.appendingPathComponent(relative)
            if FileManager.default.fileExists(atPath: candidate.path),
               (try? read(url: candidate, missingHint: "")) != nil {
                return ResumeStatus(found: true, label: candidate.path)
            }
        }
        return ResumeStatus(
            found: false,
            label: "No resume file yet (expected \(dataDirectory.appendingPathComponent("resume.txt").path), resume.md or resume.pdf)"
        )
    }

    private static func normalizedInlineText(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func normalizedPath(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        // Models occasionally wrap a path in quotes or backticks.
        var cleaned = trimmed
        for pair in [("\"", "\""), ("'", "'"), ("`", "`")] where cleaned.count >= 2 && cleaned.hasPrefix(pair.0) && cleaned.hasSuffix(pair.1) {
            cleaned = String(cleaned.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !cleaned.isEmpty else { return nil }
        return cleaned
    }

    private static func resolvePath(_ raw: String, projectRoot: URL?) -> URL {
        let expanded = (raw as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded)
        }
        let base = projectRoot ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        return base.appendingPathComponent(expanded)
    }

    private static func read(url: URL, missingHint: String) throws -> ResumeResolution {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            let hint = missingHint.isEmpty ? "" : " \(missingHint)"
            throw ToolExecutionError.notConfigured("Couldn't find a resume file at \(url.path).\(hint)")
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        if let size = attributes?[.size] as? NSNumber, size.intValue > maxFileBytes {
            throw ToolExecutionError.failed("The resume file at \(url.path) is larger than \(maxFileBytes / (1024 * 1024)) MB. Export a smaller text-based PDF or plain text.")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ToolExecutionError.failed("Couldn't read the resume file at \(url.path): \(error.localizedDescription)")
        }
        guard !data.isEmpty else {
            throw ToolExecutionError.failed("The resume file at \(url.path) is empty.")
        }

        let fileExtension = url.pathExtension.lowercased()
        let rawText: String
        if fileExtension == "pdf" || DocumentText.hasPDFMagic(data) {
            do {
                rawText = try DocumentText.pdfText(at: url)
            } catch let error as DocumentTextError {
                throw ToolExecutionError.failed(
                    "Couldn't read the resume PDF at \(url.path): \(error.errorDescription ?? "unknown PDF error")."
                )
            } catch {
                throw ToolExecutionError.failed("Couldn't read the resume PDF at \(url.path): \(error.localizedDescription)")
            }
        } else if ["docx", "doc", "pages", "odt", "rtf"].contains(fileExtension) {
            throw ToolExecutionError.failed(
                "Unsupported resume format “.\(fileExtension)” at \(url.path). Export it as a text-based PDF or plain text/Markdown, or pass resume_text."
            )
        } else if fileExtension == "html" || fileExtension == "htm" {
            rawText = HTMLText.plain(String(decoding: data, as: UTF8.self), limit: maxCharacters * 2)
        } else if let utf8 = String(data: data, encoding: .utf8) {
            rawText = utf8
        } else if data.contains(0) {
            throw ToolExecutionError.failed(
                "Couldn't read \(url.path) as text. Supported resumes: plain text/Markdown (.txt, .md) and text-based PDFs; or pass resume_text."
            )
        } else {
            rawText = String(decoding: data, as: UTF8.self)
        }

        let trimmed = DocumentText.normalize(rawText)
        guard !trimmed.isEmpty else {
            throw ToolExecutionError.failed("The resume file at \(url.path) has no readable text.")
        }
        return ResumeResolution(text: String(trimmed.prefix(maxCharacters)), origin: url.path)
    }
}

struct ResumeStatus: Equatable, Sendable {
    let found: Bool
    let label: String
}

// MARK: - Deterministic tailoring analysis

struct ResumeTailoring: Equatable, Sendable {
    let keywords: [String]
    let matched: [String]
    let missing: [String]
    let bullets: [String]
    let tips: [String]
    let draft: String
}

enum ResumeTailor {
    /// Common skills and domain phrases worth checking for, in priority order.
    static let lexicon: [String] = [
        "rust", "swift", "swiftui", "python", "typescript", "javascript", "react", "react native",
        "next.js", "node.js", "node", "go", "golang", "java", "kotlin", "c++", "c#", ".net",
        "graphql", "rest", "grpc", "microservices", "distributed systems", "system design",
        "aws", "gcp", "azure", "docker", "kubernetes", "terraform", "ci/cd", "github actions",
        "linux", "macos", "ios", "android", "postgres", "postgresql", "sql", "sqlite", "mongodb",
        "redis", "kafka", "elasticsearch", "observability", "devops", "sre", "security",
        "authentication", "oauth", "payments", "fintech", "machine learning", "llm", "rag",
        "pytorch", "tensorflow", "data pipelines", "etl", "airflow", "spark", "dbt", "analytics",
        "product design", "figma", "ui/ux", "accessibility", "seo", "salesforce", "hubspot",
        "excel", "sql", "project management", "agile", "scrum", "leadership", "mentoring",
        "communication", "customer success", "b2b", "saas", "e-commerce", "healthcare",
        "api design", "performance", "scalability", "testing", "automation"
    ]

    private static let stopWords: Set<String> = [
        "about", "above", "after", "again", "against", "all", "also", "and", "any", "are", "because",
        "been", "before", "being", "below", "between", "both", "but", "can", "could", "did", "does",
        "doing", "down", "during", "each", "few", "for", "from", "further", "had", "has", "have",
        "having", "her", "here", "hers", "herself", "him", "himself", "his", "how", "into", "its",
        "itself", "just", "more", "most", "not", "now", "off", "once", "only", "other", "our", "ours",
        "out", "over", "own", "same", "she", "should", "some", "such", "than", "that", "the", "their",
        "theirs", "them", "then", "there", "these", "they", "this", "those", "through", "too", "under",
        "until", "very", "was", "were", "what", "when", "where", "which", "while", "who", "whom", "why",
        "will", "with", "would", "you", "your", "yours", "yourself", "will", "well", "work", "working",
        "works", "role", "roles", "job", "jobs", "team", "teams", "company", "companies", "candidate",
        "candidates", "experience", "experienced", "years", "year", "skills", "skill", "strong",
        "excellent", "ability", "able", "help", "build", "building", "develop", "developing",
        "development", "design", "designing", "using", "used", "use", "requirements", "required",
        "responsibilities", "benefits", "position", "positions", "opportunity", "opportunities",
        "looking", "seeking", "join", "joining", "remote", "hybrid", "office", "full", "part", "time",
        "great", "good", "plus", "nice", "must", "should", "have", "like", "including", "etc",
        "world", "class", "high", "level", "across", "within", "into", "other", "more", "most",
        "make", "making", "made", "take", "taking", "want", "need", "needs", "new", "well", "way"
    ]

    static func analyze(jobText: String, jobTitle: String, jobCompany: String, resumeText: String) -> ResumeTailoring {
        let normalizedJob = jobText.lowercased()
        let normalizedResume = resumeText.lowercased()

        var keywords: [String] = []
        var seen: Set<String> = []
        for term in lexicon where containsTerm(normalizedJob, term) {
            let key = term.lowercased()
            if !seen.contains(key) {
                seen.insert(key)
                keywords.append(term)
            }
        }

        // Add frequent, meaningful words from the posting (for example a niche
        // tool the lexicon doesn't list yet), keeping lexicon skills first.
        var frequencies: [String: Int] = [:]
        for token in latinTokens(normalizedJob) where token.count >= 4 && !stopWords.contains(token) && !seen.contains(token) {
            frequencies[token, default: 0] += 1
        }
        let titleTokens = Set(latinTokens(jobTitle.lowercased()))
        let extras = frequencies
            .filter { $0.value >= 2 || titleTokens.contains($0.key) }
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .map(\.key)
        for extra in extras where keywords.count < 16 {
            if !seen.contains(extra) {
                seen.insert(extra)
                keywords.append(extra)
            }
        }

        let matched = keywords.filter { containsTerm(normalizedResume, $0) }
        let missing = keywords.filter { !matched.contains($0) }

        // Pick the resume lines that best back up the matched keywords.
        let resumeLines = resumeText.components(separatedBy: .newlines)
        var scoredLines: [(index: Int, score: Int, text: String)] = []
        for (index, rawLine) in resumeLines.enumerated() {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            while let first = line.first, "-*•–—".contains(first) {
                line.removeFirst()
                line = line.trimmingCharacters(in: .whitespaces)
            }
            if let dot = line.firstIndex(of: "."), line[..<dot].allSatisfy({ $0.isNumber }) {
                line = String(line[line.index(after: dot)...]).trimmingCharacters(in: .whitespaces)
            }
            guard line.count >= 35 else { continue }
            let lower = line.lowercased()
            let score = matched.reduce(0) { $0 + (containsTerm(lower, $1) ? 1 : 0) }
            scoredLines.append((index, score, line))
        }
        let ranked = scoredLines.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }
        var picked = Array(ranked.filter { $0.score > 0 }.prefix(5))
        if picked.count < 3 {
            for candidate in ranked where !picked.contains(where: { $0.index == candidate.index }) {
                picked.append(candidate)
                if picked.count >= 3 { break }
            }
        }
        let bullets = picked.sorted { $0.index < $1.index }.map(\.text)

        var tips: [String] = []
        if !missing.isEmpty {
            let topMissing = missing.prefix(4).joined(separator: ", ")
            tips.append("Never invent experience. If you truly have hands-on work with \(topMissing), add a concrete bullet with what you built and the result. If not, address it briefly in the cover letter as a growth area.")
        } else if !keywords.isEmpty {
            tips.append("Your resume already mentions every keyword found in the posting. Sharpen the top bullets with measurable outcomes.")
        }
        if !matched.isEmpty {
            tips.append("Lead with the matched keywords that appear in your strongest bullets: \(matched.prefix(6).joined(separator: ", ")).")
        }
        if !jobTitle.isEmpty {
            tips.append("Use wording close to “\(jobTitle)” in your resume headline only if it accurately describes your experience.")
        }
        tips.append("Keep every claim truthful — only include experience you can back up in an interview.")

        var draftLines: [String] = []
        let heading = jobCompany.isEmpty
            ? "# Resume draft — tailored for \(jobTitle.isEmpty ? "this role" : jobTitle)"
            : "# Resume draft — tailored for \(jobTitle.isEmpty ? "this role" : jobTitle) at \(jobCompany)"
        draftLines.append(heading)
        draftLines.append("")
        draftLines.append("_Built only from your existing resume. Review before sharing._")
        draftLines.append("")
        if !bullets.isEmpty {
            draftLines.append("## Highlights to lead with")
            draftLines.append(contentsOf: bullets.map { "- \($0)" })
            draftLines.append("")
        }
        if !matched.isEmpty {
            draftLines.append("## Matched keywords")
            draftLines.append(matched.joined(separator: ", "))
            draftLines.append("")
        }
        if !missing.isEmpty {
            draftLines.append("## Gaps to address honestly")
            draftLines.append(missing.joined(separator: ", "))
            draftLines.append("")
        }
        draftLines.append("## Base resume")
        draftLines.append(resumeText)

        let draft = String(draftLines.joined(separator: "\n").prefix(14_000))
        return ResumeTailoring(
            keywords: keywords,
            matched: matched,
            missing: missing,
            bullets: bullets,
            tips: tips,
            draft: draft
        )
    }

    // MARK: Text helpers

    private static func latinTokens(_ text: String) -> [String] {
        text.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    /// Case-insensitive term match that respects word boundaries so "go" does
    /// not match "google" and "java" does not match "javascript".
    static func containsTerm(_ haystack: String, _ term: String) -> Bool {
        let lowered = term.lowercased()
        guard !lowered.isEmpty else { return false }
        guard haystack.contains(lowered) else { return false }
        let escaped = NSRegularExpression.escapedPattern(for: lowered)
        let pattern = "(?<![a-z0-9])\(escaped)(?![a-z0-9])"
        return haystack.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

// MARK: - Application packages

struct ApplicationPackage: Codable, Equatable, Sendable {
    let id: String
    let createdAt: Date
    var status: String
    let jobID: String
    let jobTitle: String
    let jobCompany: String
    let jobURL: String
    let jobSource: String
    let packagePath: String
    let files: [String: String]
    let coverLetterGenerated: Bool
    var submittedAt: Date?
    var submitHTTPStatus: Int?
    var submitResponsePreview: String?
}

enum ApplicationPackageError: LocalizedError, Equatable {
    case invalidID
    case notFound(String)
    case alreadySubmitted(String)

    var errorDescription: String? {
        switch self {
        case .invalidID:
            return "That application_id isn't valid. Use the id returned by prepare_application."
        case .notFound(let id):
            return "No prepared application found for “\(id)”. Run prepare_application first."
        case .alreadySubmitted(let id):
            return "Application “\(id)” was already submitted. Prepare a new package if you need to send it again."
        }
    }
}

/// Stores each prepared application in its own folder under `<data>/applications`.
actor ApplicationStore {
    let root: URL
    private let fileManager = FileManager.default

    init(root: URL) {
        self.root = root
    }

    func prepare(
        job: JobListing,
        resumeText: String,
        coverLetter: String,
        coverLetterGenerated: Bool
    ) throws -> ApplicationPackage {
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let id = Self.makeID()
        let directory = root.appendingPathComponent(id, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let formatter = ISO8601DateFormatter()
        let now = Date()
        let package = ApplicationPackage(
            id: id,
            createdAt: now,
            status: "prepared",
            jobID: job.id,
            jobTitle: job.title,
            jobCompany: job.company,
            jobURL: job.url,
            jobSource: job.source,
            packagePath: directory.path,
            files: [
                "application": directory.appendingPathComponent("application.json").path,
                "resume": directory.appendingPathComponent("resume.md").path,
                "cover_letter": directory.appendingPathComponent("cover_letter.md").path,
                "job": directory.appendingPathComponent("job.json").path
            ],
            coverLetterGenerated: coverLetterGenerated,
            submittedAt: nil,
            submitHTTPStatus: nil,
            submitResponsePreview: nil
        )

        try resumeText.write(to: directory.appendingPathComponent("resume.md"), atomically: true, encoding: .utf8)
        try coverLetter.write(to: directory.appendingPathComponent("cover_letter.md"), atomically: true, encoding: .utf8)

        let jobSnapshot: JSONValue = [
            "id": .string(job.id),
            "source": .string(job.source),
            "title": .string(job.title),
            "company": .string(job.company),
            "location": .string(job.location),
            "remote": .bool(job.remote),
            "url": .string(job.url),
            "tags": .array(job.tags.map { .string($0) }),
            "job_type": .string(job.jobType),
            "salary": .string(job.salary),
            "published_at": .string(job.publishedAt),
            "description": .string(job.description),
            "snapshot_taken_at": .string(formatter.string(from: now))
        ]
        try jobSnapshot.jsonString(pretty: true).write(
            to: directory.appendingPathComponent("job.json"),
            atomically: true,
            encoding: .utf8
        )
        try Self.encode(package).write(
            to: directory.appendingPathComponent("application.json"),
            options: .atomic
        )
        return package
    }

    func load(id rawID: String) throws -> ApplicationPackage {
        let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidID(id) else { throw ApplicationPackageError.invalidID }
        let url = root.appendingPathComponent(id, isDirectory: true).appendingPathComponent("application.json")
        guard fileManager.fileExists(atPath: url.path) else {
            throw ApplicationPackageError.notFound(id)
        }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ApplicationPackage.self, from: data)
    }

    func markSubmitted(id: String, httpStatus: Int, responsePreview: String) throws -> ApplicationPackage {
        var package = try load(id: id)
        package.status = "submitted"
        package.submittedAt = Date()
        package.submitHTTPStatus = httpStatus
        package.submitResponsePreview = String(responsePreview.prefix(600))
        try write(package)
        return package
    }

    func markSubmitFailed(id: String, message: String) throws -> ApplicationPackage {
        var package = try load(id: id)
        package.status = "submit_failed"
        package.submitResponsePreview = String(message.prefix(600))
        try write(package)
        return package
    }

    func readFile(applicationID: String, name: String) throws -> String {
        let package = try load(id: applicationID)
        guard let path = package.files[name] else {
            throw ToolExecutionError.notFound("No \(name) file in application \(package.id).")
        }
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    private func write(_ package: ApplicationPackage) throws {
        let url = root.appendingPathComponent(package.id, isDirectory: true).appendingPathComponent("application.json")
        try Self.encode(package).write(to: url, options: .atomic)
    }

    static func encode(_ package: ApplicationPackage) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(package)
    }

    static func isValidID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 80 else { return false }
        return id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private static func makeID() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let suffix = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(6)).lowercased()
        return "app-\(stamp)-\(suffix)"
    }
}

// MARK: - Submit configuration

struct SubmitConfiguration: Equatable, Sendable {
    let endpoint: URL?
    let token: String?
    let issue: String?

    var isConfigured: Bool { endpoint != nil }

    var displayLabel: String {
        if let endpoint = endpoint {
            return endpoint.absoluteString
        }
        return issue ?? "Not configured"
    }

    static func from(endpoint: String?, token: String?) -> SubmitConfiguration {
        let rawEndpoint = endpoint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawToken = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanToken = (rawToken?.isEmpty ?? true) ? nil : rawToken
        guard !rawEndpoint.isEmpty else {
            return SubmitConfiguration(endpoint: nil, token: cleanToken, issue: "JOBPILOT_SUBMIT_ENDPOINT is not set")
        }
        guard let url = URL(string: rawEndpoint),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return SubmitConfiguration(endpoint: nil, token: cleanToken, issue: "JOBPILOT_SUBMIT_ENDPOINT is not a valid http(s) URL")
        }
        return SubmitConfiguration(endpoint: url, token: cleanToken, issue: nil)
    }
}

// MARK: - Built-in tool: tailor_resume

struct TailorResumeTool: AgentTool {
    let jobBoard: JobBoardClient
    let configuration: JobToolConfiguration

    var definition: ToolDefinition {
        ToolDefinition(
            name: "tailor_resume",
            title: "Tailor resume",
            description: "Analyze the candidate's resume against a job posting (pass job_id from search_jobs, or raw job_description text). Returns matched and missing keywords, the most relevant existing resume bullets, truthful tailoring tips and a draft that only reuses existing resume content. Read-only: does not create or send files.",
            parameters: [
                "type": "object",
                "properties": [
                    "job_id": [
                        "type": "string",
                        "description": "Job id returned by search_jobs or get_job, for example remotive:123 or arbeitnow:some-slug."
                    ],
                    "job_description": [
                        "type": "string",
                        "description": "Raw job description text when no job_id is available."
                    ],
                    "job_title": [
                        "type": "string",
                        "description": "Optional title when using job_description directly."
                    ],
                    "resume_path": [
                        "type": "string",
                        "description": "Optional path to a resume file: plain text, Markdown or a text-based PDF. Defaults to JOBPILOT_RESUME_PATH or resume.pdf/resume.txt/resume.md in the app data folder."
                    ],
                    "resume_text": [
                        "type": "string",
                        "description": "Optional resume text pasted directly instead of reading a file."
                    ]
                ],
                "required": []
            ],
            risk: .low,
            requiresApproval: false,
            source: .builtIn
        )
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolExecutionResult {
        let jobID = arguments.optionalString("job_id", aliases: ["id"])
        let description = arguments.optionalString("job_description", aliases: ["description", "job_text"])
        let titleArg = arguments.optionalString("job_title", aliases: ["title"]) ?? ""

        guard jobID != nil || description != nil else {
            throw ToolExecutionError.missingArgument("job_id (or job_description)")
        }

        let job: JobListing?
        let jobText: String
        let jobTitle: String
        let jobCompany: String
        let jobURL: String
        let jobSource: String

        if let jobID = jobID {
            let listing = try await jobBoard.getJob(id: jobID)
            job = listing
            jobText = ([listing.title, listing.company, listing.jobType, listing.tags.joined(separator: " "), listing.description]
                .filter { !$0.isEmpty })
                .joined(separator: "\n")
            jobTitle = listing.title
            jobCompany = listing.company
            jobURL = listing.url
            jobSource = listing.source
        } else {
            job = nil
            let raw = description ?? ""
            jobText = titleArg.isEmpty ? raw : "\(titleArg)\n\(raw)"
            jobTitle = titleArg
            jobCompany = ""
            jobURL = ""
            jobSource = "job_description"
        }

        let resume = try ResumeLoader.resolve(
            explicitText: arguments.optionalString("resume_text", aliases: ["resume_content", "resume_markdown"]),
            explicitPath: arguments.optionalString("resume_path", aliases: ["resume_file", "path"]),
            configuredPath: configuration.resumePath,
            dataDirectory: configuration.dataDirectory,
            projectRoot: configuration.projectRoot
        )

        let analysis = ResumeTailor.analyze(
            jobText: jobText,
            jobTitle: jobTitle,
            jobCompany: jobCompany,
            resumeText: resume.text
        )

        let matchRate = analysis.keywords.isEmpty
            ? "no explicit keywords found"
            : "\(analysis.matched.count)/\(analysis.keywords.count) keywords matched"

        var jobObject: [String: JSONValue] = [
            "title": .string(jobTitle),
            "company": .string(jobCompany),
            "url": .string(jobURL),
            "source": .string(jobSource)
        ]
        if let job = job { jobObject["id"] = .string(job.id) }

        let payload: JSONValue = [
            "job": .object(jobObject),
            "resume_source": .string(resume.origin),
            "keyword_match": .string(matchRate),
            "matched_keywords": .array(analysis.matched.map { .string($0) }),
            "missing_keywords": .array(analysis.missing.map { .string($0) }),
            "relevant_resume_bullets": .array(analysis.bullets.map { .string($0) }),
            "tailoring_tips": .array(analysis.tips.map { .string($0) }),
            "tailored_resume_draft": .string(analysis.draft),
            "next_step": "Write a concise, truthful cover letter using the matched keywords and existing experience. To save the package on disk, call prepare_application with job_id (Approve once required). Only call submit_application after the user explicitly confirms they want it sent."
        ]

        let title = jobTitle.isEmpty ? "the role" : "“\(jobTitle)”"
        let companySuffix = jobCompany.isEmpty ? "" : " at \(jobCompany)"
        let summary = "Tailored resume for \(title)\(companySuffix) — \(matchRate), \(analysis.bullets.count) relevant bullets."
        return ToolExecutionResult(
            summary: summary,
            modelContent: ToolArgumentParsing.capped(payload.jsonString(), limit: 24_000)
        )
    }
}

// MARK: - Built-in tool: prepare_application

struct PrepareApplicationTool: AgentTool {
    let jobBoard: JobBoardClient
    let store: ApplicationStore
    let configuration: JobToolConfiguration

    var definition: ToolDefinition {
        ToolDefinition(
            name: "prepare_application",
            title: "Prepare application package",
            description: "Create a local application package on this Mac containing the job snapshot, the resume and a cover letter under the JobPilot data folder. Nothing is sent anywhere. Requires the user's approval because it writes files.",
            parameters: [
                "type": "object",
                "properties": [
                    "job_id": [
                        "type": "string",
                        "description": "Job id returned by search_jobs or get_job."
                    ],
                    "cover_letter": [
                        "type": "string",
                        "description": "Cover letter text written for this role. Only claim experience that appears in the resume. If omitted, a short generic letter is generated from the resume."
                    ],
                    "resume_path": [
                        "type": "string",
                        "description": "Optional path to a resume file: plain text, Markdown or a text-based PDF. Defaults to JOBPILOT_RESUME_PATH or resume.pdf/resume.txt/resume.md in the app data folder."
                    ],
                    "resume_text": [
                        "type": "string",
                        "description": "Optional resume text to save instead of reading the configured resume."
                    ]
                ],
                "required": ["job_id"]
            ],
            risk: .medium,
            requiresApproval: true,
            source: .builtIn,
            approvalSummary: "Write a local application package (resume, cover letter and job snapshot) into JobPilot's data folder. Nothing is sent."
        )
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolExecutionResult {
        let jobID = try arguments.requiredString("job_id", aliases: ["id"])
        let job = try await jobBoard.getJob(id: jobID)
        let resume = try ResumeLoader.resolve(
            explicitText: arguments.optionalString("resume_text", aliases: ["resume_content", "resume_markdown"]),
            explicitPath: arguments.optionalString("resume_path", aliases: ["resume_file", "path"]),
            configuredPath: configuration.resumePath,
            dataDirectory: configuration.dataDirectory,
            projectRoot: configuration.projectRoot
        )

        let suppliedLetter = arguments.optionalString("cover_letter", aliases: ["letter", "coverletter"])
        let coverLetter: String
        let generated: Bool
        if let suppliedLetter = suppliedLetter {
            coverLetter = suppliedLetter
            generated = false
        } else {
            coverLetter = Self.generatedCoverLetter(job: job, resumeText: resume.text)
            generated = true
        }

        let package = try await store.prepare(
            job: job,
            resumeText: resume.text,
            coverLetter: coverLetter,
            coverLetterGenerated: generated
        )
        let submit = configuration.submitConfiguration()

        let payload: JSONValue = [
            "application_id": .string(package.id),
            "status": .string(package.status),
            "package_path": .string(package.packagePath),
            "files": .object(package.files.mapValues { .string($0) }),
            "job": [
                "id": .string(job.id),
                "title": .string(job.title),
                "company": .string(job.company),
                "url": .string(job.url),
                "source": .string(job.source)
            ],
            "resume_source": .string(resume.origin),
            "cover_letter_generated": .bool(generated),
            "submit_endpoint_configured": .bool(submit.isConfigured),
            "next_step": "Show the user what was saved. Call submit_application with this application_id only if the user explicitly wants it sent; that call asks for Approve once and posts to JOBPILOT_SUBMIT_ENDPOINT."
        ]

        let summary = "Prepared application package \(package.id) for “\(job.title)” at \(job.company) — 3 files saved locally."
        return ToolExecutionResult(
            summary: summary,
            modelContent: ToolArgumentParsing.capped(payload.jsonString(), limit: 24_000)
        )
    }

    /// A safe fallback letter built only from facts already present in the
    /// resume and the job listing. The model is encouraged to write a better one.
    static func generatedCoverLetter(job: JobListing, resumeText: String) -> String {
        let firstSubstantialLine = resumeText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { line in
                line.count >= 20 && !line.hasPrefix("#") && !line.hasPrefix("-") && !line.hasPrefix("*")
            } ?? ""
        let focus = job.tags.prefix(3).joined(separator: ", ")
        var lines: [String] = []
        lines.append("Dear \(job.company) hiring team,")
        lines.append("")
        lines.append("I'm writing to apply for the \(job.title) role. My background, summarized in the attached resume, includes experience I believe is relevant to this position.")
        if !focus.isEmpty {
            lines.append("")
            lines.append("The posting highlights \(focus). I would welcome the chance to discuss how my experience maps to those needs.")
        }
        if !firstSubstantialLine.isEmpty {
            lines.append("")
            lines.append("A quick snapshot from my resume: \(firstSubstantialLine)")
        }
        lines.append("")
        lines.append("Thank you for your time and consideration.")
        lines.append("")
        lines.append("Sincerely,")
        lines.append("[Your name]")
        lines.append("")
        lines.append("_(Generated by JobPilot from your resume. Review and personalize before sending.)_")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Built-in tool: submit_application

struct SubmitApplicationTool: AgentTool {
    let store: ApplicationStore
    let configuration: JobToolConfiguration
    let session: URLSession

    static let risk = ToolRisk.high

    var definition: ToolDefinition {
        ToolDefinition(
            name: "submit_application",
            title: "Submit application",
            description: "Submit an already prepared application package to the configured JOBPILOT_SUBMIT_ENDPOINT via HTTPS POST. This is an external write action: it always requires Approve once for this specific call and must only be used when the user explicitly wants to send the application.",
            parameters: [
                "type": "object",
                "properties": [
                    "application_id": [
                        "type": "string",
                        "description": "The application_id returned by prepare_application."
                    ]
                ],
                "required": ["application_id"]
            ],
            risk: .high,
            requiresApproval: true,
            source: .builtIn,
            approvalSummary: "Send the prepared application (resume, cover letter and job details) to the configured submit endpoint. This leaves this Mac and cannot be undone."
        )
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolExecutionResult {
        let applicationID = try arguments.requiredString("application_id", aliases: ["app_id", "id"])
        let package = try await store.load(id: applicationID)
        if package.status == "submitted" {
            throw ApplicationPackageError.alreadySubmitted(package.id)
        }

        let submit = configuration.submitConfiguration()
        guard let endpoint = submit.endpoint else {
            let reason = submit.issue ?? "JOBPILOT_SUBMIT_ENDPOINT is not set"
            throw ToolExecutionError.notConfigured(
                "\(reason). Add JOBPILOT_SUBMIT_ENDPOINT=https://your-endpoint.example/apply to .env (and optionally JOBPILOT_SUBMIT_TOKEN), then relaunch with ./scripts/run.sh. The package is saved at \(package.packagePath) and can also be submitted manually at \(package.jobURL)."
            )
        }

        let resume = try await store.readFile(applicationID: package.id, name: "resume")
        let coverLetter = try await store.readFile(applicationID: package.id, name: "cover_letter")
        let formatter = ISO8601DateFormatter()
        let payload: JSONValue = [
            "application_id": .string(package.id),
            "submitted_at": .string(formatter.string(from: Date())),
            "job": [
                "id": .string(package.jobID),
                "title": .string(package.jobTitle),
                "company": .string(package.jobCompany),
                "url": .string(package.jobURL),
                "source": .string(package.jobSource)
            ],
            "resume": .string(resume),
            "cover_letter": .string(coverLetter),
            "client": "JobPilot/0.3 (macOS)"
        ]

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/plain", forHTTPHeaderField: "Accept")
        request.setValue(JobBoardClient.userAgent, forHTTPHeaderField: "User-Agent")
        if let token = submit.token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = Data(payload.jsonString().utf8)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .timedOut {
            _ = try? await store.markSubmitFailed(id: package.id, message: "Submit endpoint timed out")
            throw ToolExecutionError.failed("The submit endpoint timed out after 30 seconds. The package is still saved at \(package.packagePath); check the endpoint and try again.")
        } catch {
            let detail = Self.redact(error.localizedDescription, token: submit.token)
            _ = try? await store.markSubmitFailed(id: package.id, message: "Transport error: \(detail)")
            throw ToolExecutionError.failed("Couldn't reach the submit endpoint: \(detail). The package is still saved at \(package.packagePath).")
        }

        guard let http = response as? HTTPURLResponse else {
            throw ToolExecutionError.failed("The submit endpoint returned an unexpected response.")
        }

        let detail: String
        if let apiMessage = APIErrorParser.message(from: data) {
            detail = Self.redact(apiMessage, token: submit.token)
        } else if let text = String(data: data, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            detail = Self.redact(APIErrorParser.sanitize(text, limit: 240), token: submit.token)
        } else {
            detail = ""
        }

        guard (200..<300).contains(http.statusCode) else {
            let message = "Submit endpoint returned HTTP \(http.statusCode)\(detail.isEmpty ? "" : ": \(detail)")."
            _ = try? await store.markSubmitFailed(id: package.id, message: message)
            throw ToolExecutionError.failed("\(message) The package is still saved at \(package.packagePath).")
        }

        let bodyPreview = String(data: data, encoding: .utf8).map { Self.redact($0, token: submit.token) } ?? ""
        let updated = try await store.markSubmitted(
            id: package.id,
            httpStatus: http.statusCode,
            responsePreview: bodyPreview
        )

        let resultPayload: JSONValue = [
            "application_id": .string(updated.id),
            "status": .string(updated.status),
            "http_status": .int(updated.submitHTTPStatus ?? http.statusCode),
            "endpoint": .string(endpoint.absoluteString),
            "response_preview": .string(String(updated.submitResponsePreview?.prefix(500) ?? "")),
            "package_path": .string(updated.packagePath),
            "job": [
                "title": .string(updated.jobTitle),
                "company": .string(updated.jobCompany),
                "url": .string(updated.jobURL)
            ]
        ]
        let host = endpoint.host ?? endpoint.absoluteString
        return ToolExecutionResult(
            summary: "Submitted application \(updated.id) to \(host) (HTTP \(http.statusCode)).",
            modelContent: ToolArgumentParsing.capped(resultPayload.jsonString(), limit: 16_000)
        )
    }

    static func redact(_ text: String, token: String?) -> String {
        guard let token = token?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
            return text
        }
        return text.replacingOccurrences(of: token, with: "[redacted]")
    }
}

// MARK: - Shared configuration

struct JobToolConfiguration: Sendable {
    let dataDirectory: URL
    let projectRoot: URL?
    let resumePath: String?
    let submitEndpoint: String?
    let submitToken: String?

    init(
        dataDirectory: URL,
        projectRoot: URL? = nil,
        resumePath: String? = nil,
        submitEndpoint: String? = nil,
        submitToken: String? = nil
    ) {
        self.dataDirectory = dataDirectory
        self.projectRoot = projectRoot
        self.resumePath = resumePath
        self.submitEndpoint = submitEndpoint
        self.submitToken = submitToken
    }

    func submitConfiguration() -> SubmitConfiguration {
        SubmitConfiguration.from(endpoint: submitEndpoint, token: submitToken)
    }
}
