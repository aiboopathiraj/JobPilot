import Foundation
import CoreGraphics
import CoreText

// MARK: - PDF fixture helper

/// Writes a small text-based PDF using CoreGraphics/CoreText so tests can
/// exercise the real PDFKit extraction path without binary fixtures.
func makeTestPDF(at url: URL, pages: [String]) throws {
    var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
    guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
        throw NSError(domain: "jobpilot.tests", code: 1, userInfo: [NSLocalizedDescriptionKey: "could not create PDF context"])
    }
    let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
    for page in pages {
        context.beginPDFPage(nil)
        let lines = page.components(separatedBy: "\n")
        var y: CGFloat = 740
        for line in lines {
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font
            ]
            let attributed = NSAttributedString(string: line, attributes: attributes)
            let ctLine = CTLineCreateWithAttributedString(attributed)
            context.textPosition = CGPoint(x: 40, y: y)
            CTLineDraw(ctLine, context)
            y -= 16
        }
        context.endPDFPage()
    }
    context.closePDF()
}

@MainActor
func runDocumentTextTests(_ runner: TestRunner) async {
    await runner.run("PDF resumes are read through PDFKit and normalized for analysis") {
        let root = makeTempDirectory("pdf-resume")
        defer { try? FileManager.default.removeItem(at: root) }
        let pdfURL = root.appendingPathComponent("Boopathiraj Thangarasu - Resume.pdf-2.pdf-2.pdf")
        try makeTestPDF(at: pdfURL, pages: [
            """
            JANE DOE
            AI / ML Engineer | Generative AI | RAG & Multi-Agent Systems
            PROFESSIONAL SUMMARY
            Built production Python and Rust services with LangGraph and RAG pipelines.
            TECHNICAL SKILLS
            Python, Rust, PyO3, FastAPI, PostgreSQL, Docker, AWS, Kubernetes
            EXPERIENCE
            - Built high-throughput Rust services handling 40k requests per second.
            - Designed Postgres schemas and mentored four engineers.
            """
        ])

        // DocumentText direct extraction.
        let extracted = try DocumentText.pdfText(at: pdfURL)
        runner.expect(extracted.contains("JANE DOE"), "name should extract: \(extracted.prefix(120))")
        runner.expect(extracted.contains("Rust"), "Rust should extract")
        runner.expect(extracted.contains("PostgreSQL"), "skills should extract")
        runner.expect(!extracted.contains("\u{000C}"), "form feeds should be stripped")

        // ResumeLoader explicit path (space-heavy file name, nested quotes in PDF).
        let resolution = try ResumeLoader.resolve(
            explicitText: nil,
            explicitPath: pdfURL.path,
            configuredPath: nil,
            dataDirectory: root
        )
        runner.expectEqual(resolution.origin, pdfURL.path)
        runner.expect(resolution.text.contains("LangGraph"))
        runner.expect(resolution.text.count <= ResumeLoader.maxCharacters)

        // Auto-discovery picks resume.pdf when nothing else is configured.
        let autoDir = root.appendingPathComponent("auto", isDirectory: true)
        try FileManager.default.createDirectory(at: autoDir, withIntermediateDirectories: true)
        let autoPDF = autoDir.appendingPathComponent("resume.pdf")
        try makeTestPDF(at: autoPDF, pages: ["AUTO PDF RESUME\nBuilt Rust and Python systems."])
        let auto = try ResumeLoader.resolve(explicitText: nil, explicitPath: nil, configuredPath: nil, dataDirectory: autoDir)
        runner.expect(auto.text.contains("AUTO PDF RESUME"), "resume.pdf in the data folder should be discovered")
        let status = ResumeLoader.status(configuredPath: nil, dataDirectory: autoDir)
        runner.expect(status.found, "status should find resume.pdf")
        runner.expectEqual(status.label, autoPDF.path)

        // tailor_resume reads the PDF straight from resume_path.
        let board = JobBoardClient(session: RoutingURLProtocol.makeSession())
        let tool = TailorResumeTool(jobBoard: board, configuration: JobToolConfiguration(dataDirectory: root))
        installJobBoardRoutes()
        defer { RoutingURLProtocol.reset() }
        let tailored = try await tool.execute(arguments: [
            "job_id": "arbeitnow:rust-platform-engineer-berlin",
            "resume_path": .string(pdfURL.path)
        ])
        let payload = JSONValue.parsed(tailored.modelContent)
        let matched = payload?["matched_keywords"]?.arrayValue?.compactMap(\.stringValue) ?? []
        runner.expect(matched.contains("rust"), "PDF resume should match rust: \(matched)")
        runner.expect(matched.contains("kubernetes"), "PDF resume should match kubernetes: \(matched)")
        runner.expectEqual(payload?["resume_source"]?.stringValue, pdfURL.path)
        runner.expect((payload?["tailored_resume_draft"]?.stringValue ?? "").contains("Built high-throughput Rust services"))

        // prepare_application saves the extracted text as resume.md from a PDF path.
        let store = ApplicationStore(root: root.appendingPathComponent("applications", isDirectory: true))
        // Tool calls in production go through ToolArgumentParsing, which
        // normalizes camelCase keys before the tool executes.
        let normalizedArguments = ToolArgumentParsing.normalizeKeys([
            "jobId": .string("remotive:101"),
            "resumePath": .string(pdfURL.path),
            "coverLetter": .string("Dear Ferris Labs team,\n\nI build Rust services.\n\nSincerely,\nJane")
        ])
        let prepared = try await PrepareApplicationTool(
            jobBoard: board,
            store: store,
            configuration: JobToolConfiguration(dataDirectory: root)
        ).execute(arguments: normalizedArguments)
        let preparedPayload = JSONValue.parsed(prepared.modelContent)
        let appID = preparedPayload?["application_id"]?.stringValue ?? ""
        runner.expect(!appID.isEmpty, "camelCase prepare_application keys should create a package")
        let savedResume = try await store.readFile(applicationID: appID, name: "resume")
        runner.expect(savedResume.contains("Built high-throughput Rust services"), "saved resume.md should contain PDF text")
        let savedLetter = try await store.readFile(applicationID: appID, name: "cover_letter")
        runner.expect(savedLetter.contains("Dear Ferris Labs team,\n\nI build Rust services."), "cover letter should preserve the literal newlines: \(savedLetter)")
    }

    await runner.run("PDF edge cases fail with specific guidance") {
        let root = makeTempDirectory("pdf-edge")
        defer { try? FileManager.default.removeItem(at: root) }

        // PDF with pages but no text layer (scanned-image style).
        let blankPDF = root.appendingPathComponent("blank.pdf")
        try makeTestPDF(at: blankPDF, pages: ["", ""])
        runner.expect(!DocumentText.hasPDFMagic(Data()), "empty data is not a PDF")
        do {
            _ = try DocumentText.pdfText(at: blankPDF)
            runner.expect(false, "blank PDF should throw")
        } catch let error as DocumentTextError {
            runner.expectEqual(error, .noSelectableText)
        }
        do {
            _ = try ResumeLoader.resolve(explicitText: nil, explicitPath: blankPDF.path, configuredPath: nil, dataDirectory: root)
            runner.expect(false, "blank PDF resume should throw")
        } catch let error as ToolExecutionError {
            guard case .failed(let message) = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
            runner.expect(message.contains("no selectable text"), "message should explain scanned PDFs: \(message)")
            runner.expect(message.contains("paste"), "message should suggest pasting text: \(message)")
        }

        // Corrupt file with .pdf extension.
        let corruptPDF = root.appendingPathComponent("corrupt.pdf")
        try "this is not really a pdf".write(to: corruptPDF, atomically: true, encoding: .utf8)
        do {
            _ = try ResumeLoader.resolve(explicitText: nil, explicitPath: corruptPDF.path, configuredPath: nil, dataDirectory: root)
            runner.expect(false, "corrupt PDF should throw")
        } catch let error as ToolExecutionError {
            if case .failed(let message) = error {
                runner.expect(message.contains("Couldn't read the resume PDF"), "message: \(message)")
            } else {
                runner.expect(false, "unexpected error: \(error)")
            }
        }

        // Word documents are rejected with conversion advice.
        let docx = root.appendingPathComponent("resume.docx")
        try Data("PK\u{0003}\u{0004}fake-docx".utf8).write(to: docx)
        do {
            _ = try ResumeLoader.resolve(explicitText: nil, explicitPath: docx.path, configuredPath: nil, dataDirectory: root)
            runner.expect(false, "docx should throw")
        } catch let error as ToolExecutionError {
            if case .failed(let message) = error {
                runner.expect(message.contains("Unsupported resume format"), "message: \(message)")
                runner.expect(message.contains("PDF") || message.contains("PDF".lowercased()), "message should mention PDF as a supported export")
            } else {
                runner.expect(false, "unexpected error: \(error)")
            }
        }

        // Plain text resumes still work exactly as before.
        let txt = root.appendingPathComponent("resume.txt")
        try "Plain text resume\n- Built Rust services.".write(to: txt, atomically: true, encoding: .utf8)
        let plain = try ResumeLoader.resolve(explicitText: nil, explicitPath: txt.path, configuredPath: nil, dataDirectory: root)
        runner.expect(plain.text.contains("Built Rust services"))
        runner.expectEqual(plain.origin, txt.path)

        // Quoted paths from models are unwrapped.
        let quoted = try ResumeLoader.resolve(explicitText: nil, explicitPath: "\"\(txt.path)\"", configuredPath: nil, dataDirectory: root)
        runner.expectEqual(quoted.text, plain.text)
        let backticked = try ResumeLoader.resolve(explicitText: nil, explicitPath: "`\(txt.path)`", configuredPath: nil, dataDirectory: root)
        runner.expectEqual(backticked.text, plain.text)

        // Empty plain-text file still errors clearly.
        let empty = root.appendingPathComponent("empty.md")
        try "   \n".write(to: empty, atomically: true, encoding: .utf8)
        do {
            _ = try ResumeLoader.resolve(explicitText: nil, explicitPath: empty.path, configuredPath: nil, dataDirectory: root)
            runner.expect(false, "empty resume should throw")
        } catch let error as ToolExecutionError {
            if case .failed(let message) = error {
                runner.expect(message.contains("empty") || message.contains("no readable text"), "message: \(message)")
            }
        }

        // HTML exports are converted to text.
        let html = root.appendingPathComponent("resume.html")
        try "<html><body><h1>Jane Doe</h1><ul><li>Built Rust services</li></ul></body></html>".write(to: html, atomically: true, encoding: .utf8)
        let htmlResume = try ResumeLoader.resolve(explicitText: nil, explicitPath: html.path, configuredPath: nil, dataDirectory: root)
        runner.expect(htmlResume.text.contains("Jane Doe"))
        runner.expect(htmlResume.text.contains("Rust services"))
        runner.expect(!htmlResume.text.contains("<h1>"))
    }
}

@MainActor
func runToolArgumentParsingTests(_ runner: TestRunner) async {
    await runner.run("argument parser normalizes camelCase keys and common model mistakes") {
        runner.expectEqual(ToolArgumentParsing.snakeCaseKey("jobId"), "job_id")
        runner.expectEqual(ToolArgumentParsing.snakeCaseKey("jobID"), "job_id")
        runner.expectEqual(ToolArgumentParsing.snakeCaseKey("resumePath"), "resume_path")
        runner.expectEqual(ToolArgumentParsing.snakeCaseKey("applicationId"), "application_id")
        runner.expectEqual(ToolArgumentParsing.snakeCaseKey("applicationID"), "application_id")
        runner.expectEqual(ToolArgumentParsing.snakeCaseKey("remoteOnly"), "remote_only")
        runner.expectEqual(ToolArgumentParsing.snakeCaseKey("coverLetter"), "cover_letter")
        runner.expectEqual(ToolArgumentParsing.snakeCaseKey("ResumePath"), "resume_path")
        runner.expectEqual(ToolArgumentParsing.snakeCaseKey("remote-only"), "remote_only")
        runner.expectEqual(ToolArgumentParsing.snakeCaseKey("job_id"), "job_id")
        runner.expectEqual(ToolArgumentParsing.snakeCaseKey("query"), "query")

        // camelCase keys.
        let camel = try ToolArgumentParsing.parse("{\"jobId\":\"remotive:101\",\"resumePath\":\"/tmp/r.pdf\",\"coverLetter\":\"Hi\"}")
        runner.expectEqual(camel["job_id"]?.stringValue, "remotive:101")
        runner.expectEqual(camel["resume_path"]?.stringValue, "/tmp/r.pdf")
        runner.expectEqual(camel["cover_letter"]?.stringValue, "Hi")

        // Literal newlines and tabs inside a cover letter string.
        let rawNewlines = "{\"job_id\":\"remotive:101\",\"cover_letter\":\"Dear team,\n\nI build Rust services.\n\tSincerely,\nJane\"}"
        let repaired = try ToolArgumentParsing.parse(rawNewlines)
        runner.expectEqual(repaired["cover_letter"]?.stringValue, "Dear team,\n\nI build Rust services.\n\tSincerely,\nJane")
        runner.expectEqual(repaired["job_id"]?.stringValue, "remotive:101")

        // Markdown code fences and surrounding prose.
        let fenced = try ToolArgumentParsing.parse("```json\n{\"job_id\": \"remotive:101\", \"resume_path\": \"/tmp/r.pdf\",}\n```")
        runner.expectEqual(fenced["job_id"]?.stringValue, "remotive:101")
        runner.expectEqual(fenced["resume_path"]?.stringValue, "/tmp/r.pdf")
        let prose = try ToolArgumentParsing.parse("Here are the arguments: {\"job_id\":\"remotive:101\"} — thanks!")
        runner.expectEqual(prose["job_id"]?.stringValue, "remotive:101")

        // Trailing commas before } and ].
        let trailing = try ToolArgumentParsing.parse("{\"job_id\":\"remotive:101\",\"tags\":[\"rust\",\"backend\",],}")
        runner.expectEqual(trailing["job_id"]?.stringValue, "remotive:101")
        runner.expectEqual(trailing["tags"]?.arrayValue?.compactMap(\.stringValue), ["rust", "backend"])

        // Double-encoded JSON string.
        let doubleEncoded = try ToolArgumentParsing.parse("\"{\\\"query\\\":\\\"rust\\\",\\\"remote_only\\\":true}\"")
        runner.expectEqual(doubleEncoded["query"]?.stringValue, "rust")
        runner.expectEqual(doubleEncoded["remote_only"]?.boolValue, true)

        // Wrapped in an arguments/parameters envelope.
        let wrapped = try ToolArgumentParsing.parse("{\"name\":\"prepare_application\",\"arguments\":{\"jobId\":\"remotive:101\"}}")
        runner.expectEqual(wrapped["job_id"]?.stringValue, "remotive:101")
        runner.expectNil(wrapped["arguments"])
        let wrappedString = try ToolArgumentParsing.parse("{\"arguments\":\"{\\\"job_id\\\":\\\"remotive:101\\\"}\"}")
        runner.expectEqual(wrappedString["job_id"]?.stringValue, "remotive:101")

        // An MCP tool legitimately taking an "input" object must not be unwrapped.
        let mcpInput = try ToolArgumentParsing.parse("{\"input\":{\"text\":\"hello\"}}")
        runner.expectEqual(mcpInput["input"]?["text"]?.stringValue, "hello")

        // Escaped newlines inside JSON strings stay intact (not double-escaped).
        let escaped = try ToolArgumentParsing.parse("{\"cover_letter\":\"Line one\\nLine two\"}")
        runner.expectEqual(escaped["cover_letter"]?.stringValue, "Line one\nLine two")
        runner.expectEqual(ToolArgumentParsing.repairJSON("{\"a\":\"x\\ny\"}"), "{\"a\":\"x\\ny\"}")

        // Invalid and empty inputs.
        runner.expectEqual(try ToolArgumentParsing.parse("   ").count, 0)
        do {
            _ = try ToolArgumentParsing.parse("not json at all")
            runner.expect(false, "invalid arguments should throw")
        } catch let error as ToolExecutionError {
            guard case .invalidArguments = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
        }
        do {
            _ = try ToolArgumentParsing.parse("[1,2,3]")
            runner.expect(false, "a JSON array is not an argument object")
        } catch let error as ToolExecutionError {
            guard case .invalidArguments = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
        }

        // Aliases and numeric ids.
        let aliased: [String: JSONValue] = ["id": 2091138, "letter": "Hi", "path": "/tmp/r.pdf"]
        runner.expectEqual(try aliased.requiredString("job_id", aliases: ["id"]), "2091138")
        runner.expectEqual(aliased.optionalString("cover_letter", aliases: ["letter"]), "Hi")
        runner.expectEqual(aliased.optionalString("resume_path", aliases: ["path"]), "/tmp/r.pdf")

        // Pretty printing reflects the repaired/normalized object.
        let pretty = ToolArgumentParsing.prettyArguments("{\"jobId\":\"remotive:101\"}")
        runner.expect(pretty.contains("\"job_id\":\"remotive:101\""), "pretty: \(pretty)")
        runner.expectEqual(ToolArgumentParsing.prettyArguments("not json"), "not json")
    }

    await runner.run("apply tool arguments parse from fenced camelCase JSON with raw newlines") {
        let root = makeTempDirectory("apply-args")
        defer { try? FileManager.default.removeItem(at: root) }
        installJobBoardRoutes()
        defer { RoutingURLProtocol.reset() }

        let library = SkillLibrary.load(from: projectRootFromSourceFile().appendingPathComponent("skills"))
        let runtime = ToolRuntime(
            jobBoard: JobBoardClient(session: RoutingURLProtocol.makeSession()),
            applicationStore: ApplicationStore(root: root.appendingPathComponent("applications", isDirectory: true)),
            configuration: JobToolConfiguration(dataDirectory: root, resumePath: nil),
            skillLibrary: library,
            toolsEnabledBox: ToolsEnabledBox(enabled: true),
            mcpConfiguration: .empty
        )

        let raw = """
        ```json
        {"jobId": "remotive:101", "resumePath": "\(root.appendingPathComponent("resume.txt").path)", "coverLetter": "Dear Ferris Labs team,
        I build Rust services and async pipelines.
        Sincerely,
        Jane"}
        ```
        """
        try "Jane Doe\n- Built Rust services with Tokio.".write(to: root.appendingPathComponent("resume.txt"), atomically: true, encoding: .utf8)
        let result = try await runtime.execute(name: "prepare_application", argumentsJSON: raw)
        let payload = JSONValue.parsed(result.modelContent)
        runner.expect(payload?["application_id"]?.stringValue != nil, "package should be prepared: \(result.modelContent.prefix(200))")
        runner.expectEqual(payload?["cover_letter_generated"]?.boolValue, false)
        let appID = payload?["application_id"]?.stringValue ?? ""
        let letter = try await runtime.applicationStore.readFile(applicationID: appID, name: "cover_letter")
        runner.expect(letter.contains("Dear Ferris Labs team,\nI build Rust services and async pipelines."), "letter: \(letter)")
        runner.expect(letter.contains("Sincerely,\nJane"))

        // submit_application accepts appId/id aliases too.
        let submitRaw = "{\"appId\":\"\(appID)\"}"
        do {
            _ = try await runtime.execute(name: "submit_application", argumentsJSON: submitRaw)
            runner.expect(false, "unconfigured submit endpoint should fail")
        } catch let error as ToolExecutionError {
            guard case .notConfigured(let message) = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
            runner.expect(message.contains("JOBPILOT_SUBMIT_ENDPOINT"), "message: \(message)")
            let loaded = try await runtime.applicationStore.load(id: appID)
            runner.expectEqual(loaded.status, "prepared", "appId alias should have parsed and reached the submit handler")
        }
    }
}
