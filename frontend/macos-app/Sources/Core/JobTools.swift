import Foundation

// MARK: - search_jobs

struct SearchJobsTool: AgentTool {
    let jobBoard: JobBoardClient

    var definition: ToolDefinition {
        ToolDefinition(
            name: "search_jobs",
            title: "Search public job boards",
            description: "Search live public job listings from Remotive and Arbeitnow by keyword (for example \"rust\", \"product designer\", \"python\"), with optional location and remote filters. Returns compact listings with an id that get_job accepts. Read-only public API call; no approval needed. Always show the original listing URL when sharing a result.",
            parameters: [
                "type": "object",
                "properties": [
                    "query": [
                        "type": "string",
                        "description": "Keywords to search for, such as a skill, title or domain (for example \"rust\", \"backend engineer\", \"designer\")."
                    ],
                    "location": [
                        "type": "string",
                        "description": "Optional location filter, for example \"Europe\" or \"USA\". Matches against the listing location and description."
                    ],
                    "remote_only": [
                        "type": "boolean",
                        "description": "When true, only return listings marked as remote."
                    ],
                    "limit": [
                        "type": "integer",
                        "description": "Maximum number of listings to return (1-10, default 5)."
                    ],
                    "source": [
                        "type": "string",
                        "enum": ["all", "remotive", "arbeitnow"],
                        "description": "Which job board to query. Defaults to all."
                    ]
                ],
                "required": ["query"]
            ],
            risk: .low,
            requiresApproval: false,
            source: .builtIn
        )
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolExecutionResult {
        let query = try arguments.requiredString("query")
        let location = arguments.optionalString("location")
        let remoteOnly = arguments.optionalBool("remote_only") ?? false
        let limit = max(1, min(arguments.optionalInt("limit") ?? 5, 10))
        let sourceRaw = (arguments.optionalString("source") ?? "all").lowercased()
        let sources: [JobBoardSource]
        switch sourceRaw {
        case "remotive": sources = [.remotive]
        case "arbeitnow": sources = [.arbeitnow]
        case "all", "any", "both", "": sources = JobBoardSource.allCases
        default: sources = JobBoardSource.allCases
        }

        let response = try await jobBoard.search(
            query: query,
            location: location,
            remoteOnly: remoteOnly,
            limit: limit,
            sources: sources
        )

        var payload: [String: JSONValue] = [
            "query": .string(query),
            "count": .int(response.jobs.count),
            "total_matched": .int(response.totalMatched),
            "sources": .array(response.sourcesSucceeded.map { .string($0) }),
            "jobs": .array(response.jobs.map { $0.encoded(includeDescription: false) }),
            "note": .string(response.note + " Use get_job with a job id for the full description before tailoring a resume."),
            "next_step": "Pick the most relevant ids, call get_job for details, then tailor_resume."
        ]
        if let location = location { payload["location"] = .string(location) }
        if !response.sourceFailures.isEmpty {
            payload["source_failures"] = .array(response.sourceFailures.map { .string($0) })
        }

        let summary: String
        if response.jobs.isEmpty {
            summary = "No jobs matched “\(query)” on \(response.sourcesSucceeded.joined(separator: ", "))."
        } else {
            let more = response.totalMatched > response.jobs.count ? " of \(response.totalMatched)" : ""
            summary = "Found \(response.jobs.count)\(more) job\(response.jobs.count == 1 ? "" : "s") for “\(query)” via \(response.sourcesSucceeded.joined(separator: ", "))."
        }
        return ToolExecutionResult(
            summary: summary,
            modelContent: ToolArgumentParsing.capped(JSONValue.object(payload).jsonString(), limit: 24_000)
        )
    }
}

// MARK: - get_job

struct GetJobTool: AgentTool {
    let jobBoard: JobBoardClient

    var definition: ToolDefinition {
        ToolDefinition(
            name: "get_job",
            title: "Get job details",
            description: "Fetch the full listing (plain-text description, tags, location, original URL) for one job id returned by search_jobs. Read-only public API call; no approval needed.",
            parameters: [
                "type": "object",
                "properties": [
                    "job_id": [
                        "type": "string",
                        "description": "A job id from search_jobs, for example remotive:2091138 or arbeitnow:senior-rust-engineer-123."
                    ]
                ],
                "required": ["job_id"]
            ],
            risk: .low,
            requiresApproval: false,
            source: .builtIn
        )
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolExecutionResult {
        let jobID: String
        if let value = arguments.optionalString("job_id") {
            jobID = value
        } else if let alias = arguments.optionalString("id") {
            jobID = alias
        } else {
            throw ToolExecutionError.missingArgument("job_id")
        }

        let job = try await jobBoard.getJob(id: jobID)
        let payloadObject: [String: JSONValue] = [
            "job": job.encoded(includeDescription: true),
            "note": .string("Listing data comes from the public \(job.source) API. Share the original url with the user; do not repost listings elsewhere."),
            "next_step": .string("Use tailor_resume with this job_id and the user's resume, then prepare_application if the user wants to apply.")
        ]
        let summary = "Loaded “\(job.title)” at \(job.company) (\(job.source))."
        return ToolExecutionResult(
            summary: summary,
            modelContent: ToolArgumentParsing.capped(JSONValue.object(payloadObject).jsonString(), limit: 24_000)
        )
    }
}

// MARK: - Built-in tool set

enum BuiltInTools {
    static func all(
        jobBoard: JobBoardClient,
        store: ApplicationStore,
        configuration: JobToolConfiguration,
        submitSession: URLSession? = nil
    ) -> [AgentTool] {
        let session = submitSession ?? JobBoardClient.makeSession()
        return [
            SearchJobsTool(jobBoard: jobBoard),
            GetJobTool(jobBoard: jobBoard),
            TailorResumeTool(jobBoard: jobBoard, configuration: configuration),
            PrepareApplicationTool(jobBoard: jobBoard, store: store, configuration: configuration),
            SubmitApplicationTool(store: store, configuration: configuration, session: session)
        ]
    }
}
