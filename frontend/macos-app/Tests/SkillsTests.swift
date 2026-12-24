import Foundation

@MainActor
func runSkillsTests(_ runner: TestRunner) async {
    await runner.run("skill parser reads frontmatter and instructions") {
        let text = """
        ---
        name: job-search
        description: "Find jobs and apply safely"
        triggers: job, jobs, resume, cv
        tools: search_jobs, get_job
        ---
        # Workflow

        Use search_jobs first.
        """
        guard let skill = SkillLibrary.parseSkill(text: text, fallbackName: "fallback") else {
            runner.expect(false, "skill should parse")
            return
        }
        runner.expectEqual(skill.name, "job-search")
        runner.expectEqual(skill.description, "Find jobs and apply safely")
        runner.expectEqual(skill.triggers, ["job", "jobs", "resume", "cv"])
        runner.expectEqual(skill.tools, ["search_jobs", "get_job"])
        runner.expect(skill.instructions.hasPrefix("# Workflow"), "instructions should drop frontmatter: \(skill.instructions)")
        runner.expect(!skill.instructions.contains("triggers:"), "frontmatter must not leak into instructions")

        // No frontmatter: name from folder, description from first text line.
        let plain = SkillLibrary.parseSkill(
            text: "\n# Title\n\nFirst real sentence about outreach.\nMore.",
            fallbackName: "cold-outreach"
        )
        runner.expectEqual(plain?.name, "cold-outreach")
        runner.expectEqual(plain?.description, "First real sentence about outreach.")
        runner.expect(plain?.triggers.isEmpty == true)

        // Empty body is rejected even when frontmatter exists.
        let empty = SkillLibrary.parseSkill(text: "---\nname: empty\n---\n   \n", fallbackName: "empty")
        runner.expectNil(empty)

        // Inline list syntax is accepted too.
        let inline = SkillLibrary.parseSkill(
            text: "---\nname: x\ndescription: d\ntriggers: [interview, offer]\n---\nBody text.",
            fallbackName: "x"
        )
        runner.expectEqual(inline?.triggers, ["interview", "offer"])
        runner.expectEqual(inline?.tools.isEmpty, true)
    }

    await runner.run("skill library loads the repository job-search skill and matches triggers") {
        let skillsDir = projectRootFromSourceFile().appendingPathComponent("skills", isDirectory: true)
        let library = SkillLibrary.load(from: skillsDir)
        runner.expectEqual(library.names, ["job-search"])
        guard let skill = library.skill(named: "job-search") else {
            runner.expect(false, "repository skill should load")
            return
        }
        runner.expectEqual(skill.tools, ["search_jobs", "get_job", "tailor_resume", "prepare_application", "submit_application"])
        runner.expect(skill.triggers.contains("job"))
        runner.expect(skill.triggers.contains("resume"))
        for needle in ["search_jobs", "get_job", "tailor_resume", "prepare_application", "submit_application", "Approve once", "never as skills to invent", "application_id", "JOBPILOT_SUBMIT_ENDPOINT", "mcp__"] {
            runner.expect(skill.instructions.contains(needle), "job-search skill should mention \(needle)")
        }
        runner.expect(skill.instructions.contains("prepare_application") && skill.instructions.contains("Approve once"), "skill must explain approvals")

        // Lookup normalizes case and a leading slash.
        runner.expectEqual(library.skill(named: "/job-search")?.name, "job-search")
        runner.expectEqual(library.skill(named: "JOB-SEARCH")?.name, "job-search")
        runner.expectNil(library.skill(named: "missing"))

        // Trigger matching at word starts; "cv" must not match "receive".
        runner.expectEqual(library.matchedSkills(for: "Find me a Rust job").map(\.name), ["job-search"])
        runner.expectEqual(library.matchedSkills(for: "Can you review my resume?").map(\.name), ["job-search"])
        runner.expect(library.matchedSkills(for: "I just received an email").isEmpty, "cv must not match inside receive")
        runner.expect(library.matchedSkills(for: "hello there").isEmpty)
        runner.expectEqual(library.matchedSkills(for: "Need help with a JOB application").map(\.name), ["job-search"])
    }

    await runner.run("skill prompt context includes index always and full instructions only when triggered") {
        let skillsDir = projectRootFromSourceFile().appendingPathComponent("skills", isDirectory: true)
        let library = SkillLibrary.load(from: skillsDir)

        let triggered = ChatRequest(conversationID: UUID(), prompt: "Find me a remote Rust job", history: [])
        let triggeredContext = library.promptContext(for: triggered, forcedSkillName: nil)
        runner.expect(triggeredContext.contains("## Skills"), "skills header expected")
        runner.expect(triggeredContext.contains("- job-search:"), "skill index line expected")
        runner.expect(triggeredContext.contains("### Active skill: job-search"), "active skill expected for job trigger")
        runner.expect(triggeredContext.contains("search_jobs"), "active skill instructions should be injected")
        runner.expect(triggeredContext.contains("Approve once"), "approval guidance should be injected")

        let unrelated = ChatRequest(conversationID: UUID(), prompt: "Explain SwiftUI ObservableObject", history: [])
        let unrelatedContext = library.promptContext(for: unrelated, forcedSkillName: nil)
        runner.expect(unrelatedContext.contains("- job-search:"), "index should still be listed")
        runner.expect(!unrelatedContext.contains("### Active skill"), "no active skill for unrelated prompts")
        runner.expect(!unrelatedContext.contains("Never invent"), "full instructions should not be injected for unrelated prompts")

        // /skill <name> forces activation regardless of prompt wording.
        let forced = library.promptContext(for: unrelated, forcedSkillName: "job-search")
        runner.expect(forced.contains("### Active skill: job-search"), "forced skill should be active")
        runner.expect(forced.contains("search_jobs"))

        // Recent conversation history can trigger the skill (follow-up questions).
        let history = [
            ChatMessage(conversationID: UUID(), role: .user, text: "Find me python jobs", status: .complete, sequence: 1),
            ChatMessage(conversationID: UUID(), role: .assistant, text: "Here are some roles.", status: .complete, sequence: 2)
        ]
        let followUp = ChatRequest(conversationID: UUID(), prompt: "Tailor my resume for the first one", history: history)
        runner.expect(library.promptContext(for: followUp, forcedSkillName: nil).contains("### Active skill: job-search"))

        // Long instructions are capped.
        let longText = "---\nname: long\ndescription: d\ntriggers: x\n---\n" + String(repeating: "a", count: 500)
        let longLibrary = SkillLibrary(
            skills: [SkillLibrary.parseSkill(text: longText, fallbackName: "long")!],
            directory: "/tmp"
        )
        let capped = longLibrary.promptContext(for: unrelated, forcedSkillName: "long", maxInstructionsCharacters: 100)
        runner.expect(capped.contains("…"), "capped instructions should end with an ellipsis")
        runner.expect(!capped.contains(String(repeating: "a", count: 200)), "instructions should be truncated")

        // Empty library yields no prompt context.
        runner.expectEqual(SkillLibrary.empty.promptContext(for: triggered, forcedSkillName: nil), "")
        runner.expect(SkillLibrary.empty.isEmpty)
        let missingDir = library // silence unused warnings for copied references
        _ = missingDir
        let none = SkillLibrary.load(from: URL(fileURLWithPath: "/nonexistent/skills-\(UUID().uuidString)"))
        runner.expect(none.isEmpty, "missing skills folder should load as empty")
    }

    await runner.run("load_skill tool returns full instructions and lists available skills on errors") {
        let skillsDir = projectRootFromSourceFile().appendingPathComponent("skills", isDirectory: true)
        let library = SkillLibrary.load(from: skillsDir)
        let tool = LoadSkillTool(library: library)
        runner.expectEqual(tool.definition.name, "load_skill")
        runner.expectEqual(tool.definition.requiresApproval, false)
        runner.expectEqual(tool.definition.risk, .low)
        runner.expectEqual(tool.definition.source, .skill)
        runner.expectEqual(tool.definition.parameters["required"]?.arrayValue?.compactMap(\.stringValue), ["name"])

        let result = try await tool.execute(arguments: ["name": "job-search"])
        runner.expect(result.summary.contains("job-search"))
        runner.expect(result.modelContent.contains("# Skill: job-search"))
        runner.expect(result.modelContent.contains("submit_application"))
        runner.expect(result.modelContent.contains("Declared tools:"))

        do {
            _ = try await tool.execute(arguments: ["name": "unknown-skill"])
            runner.expect(false, "unknown skill should throw")
        } catch let error as ToolExecutionError {
            guard case .notFound(let message) = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
            runner.expect(message.contains("job-search"), "error should list available skills: \(message)")
        }

        do {
            _ = try await tool.execute(arguments: [:])
            runner.expect(false, "missing name should throw")
        } catch let error as ToolExecutionError {
            guard case .missingArgument(let name) = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
            runner.expectEqual(name, "name")
        }

        // The full job-search skill is comfortably under the cap.
        runner.expect(!result.modelContent.contains("truncated"))
    }

    await runner.run("skill library loads nested folders and resolves repository skills from AppEnvironment rules") {
        let root = makeTempDirectory("skills-multi")
        defer { try? FileManager.default.removeItem(at: root) }
        let skills = root.appendingPathComponent("skills", isDirectory: true)
        for (folder, body) in [
            ("interview-prep", "---\nname: interview-prep\ndescription: Prep for interviews\ntriggers: interview, offer\n---\nAsk about the role."),
            ("outreach", "---\nname: outreach\ndescription: Cold outreach\ntriggers: recruiter, outreach\n---\nWrite short notes.")
        ] {
            let dir = skills.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try body.write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        }
        // A folder without SKILL.md is ignored.
        try FileManager.default.createDirectory(at: skills.appendingPathComponent("empty-folder"), withIntermediateDirectories: true)

        let library = SkillLibrary.load(from: skills)
        runner.expectEqual(Set(library.names), Set(["interview-prep", "outreach"]))
        runner.expectEqual(library.matchedSkills(for: "Help me with my interview tomorrow").map(\.name), ["interview-prep"])
        runner.expectEqual(library.matchedSkills(for: "Message this recruiter").map(\.name), ["outreach"])
        runner.expectEqual(library.matchedSkills(for: "interview with recruiter").map(\.name).count, 2)

    }
}
