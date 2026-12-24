import Foundation

// MARK: - Skill model & parser

struct Skill: Equatable, Sendable {
    let name: String
    let description: String
    let triggers: [String]
    let tools: [String]
    let instructions: String
    let sourcePath: String
}

/// Loads `SKILL.md` playbooks from a `skills/` folder. Each skill has simple
/// YAML-like frontmatter (name, description, triggers, tools) followed by
/// Markdown instructions that tell the agent which tools to use and in what order.
struct SkillLibrary: Equatable, Sendable {
    let skills: [Skill]
    let directory: String

    static let empty = SkillLibrary(skills: [], directory: "")

    static func load(from directory: URL) -> SkillLibrary {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return SkillLibrary(skills: [], directory: directory.path)
        }
        var loaded: [Skill] = []
        let direct = directory.appendingPathComponent("SKILL.md")
        if fileManager.fileExists(atPath: direct.path) {
            if let skill = parseSkill(at: direct, fallbackName: directory.lastPathComponent) {
                loaded.append(skill)
            }
        }
        let children = (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            var childIsDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: child.path, isDirectory: &childIsDirectory),
                  childIsDirectory.boolValue else { continue }
            let file = child.appendingPathComponent("SKILL.md")
            guard fileManager.fileExists(atPath: file.path) else { continue }
            if let skill = parseSkill(at: file, fallbackName: child.lastPathComponent) {
                loaded.append(skill)
            }
        }
        return SkillLibrary(skills: loaded, directory: directory.path)
    }

    static func parseSkill(at url: URL, fallbackName: String) -> Skill? {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return parseSkill(text: raw, fallbackName: fallbackName, sourcePath: url.path)
    }

    static func parseSkill(text: String, fallbackName: String, sourcePath: String = "") -> Skill? {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var meta: [String: String] = [:]
        var body = normalized
        if normalized.hasPrefix("---\n") {
            let afterOpening = normalized.dropFirst(4)
            if let closing = afterOpening.range(of: "\n---") {
                let header = String(afterOpening[..<closing.lowerBound])
                var remainder = String(afterOpening[closing.upperBound...])
                if remainder.hasPrefix("\n") { remainder.removeFirst() }
                body = remainder
                for line in header.components(separatedBy: "\n") {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    guard !trimmed.isEmpty, !trimmed.hasPrefix("#"),
                          let colon = trimmed.firstIndex(of: ":") else { continue }
                    let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                    var value = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                        value = String(value.dropFirst().dropLast())
                    } else if value.count >= 2, value.hasPrefix("'"), value.hasSuffix("'") {
                        value = String(value.dropFirst().dropLast())
                    }
                    meta[key] = value
                }
            }
        }

        let instructions = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (meta["name"]?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? fallbackName
        guard !name.isEmpty, !instructions.isEmpty else { return nil }
        let firstLine = instructions
            .components(separatedBy: .newlines)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("#") }
            .map { String($0.trimmingCharacters(in: .whitespaces).prefix(200)) } ?? ""
        let description = (meta["description"]?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? firstLine
        let triggers = parseList(meta["triggers"])
        let tools = parseList(meta["tools"])
        return Skill(
            name: name,
            description: description,
            triggers: triggers,
            tools: tools,
            instructions: instructions,
            sourcePath: sourcePath
        )
    }

    private static func parseList(_ raw: String?) -> [String] {
        guard var raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return [] }
        if raw.hasPrefix("["), raw.hasSuffix("]") {
            raw = String(raw.dropFirst().dropLast())
        }
        return raw
            .split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" })
            .map { item -> String in
                var text = item.trimmingCharacters(in: .whitespaces)
                if text.hasPrefix("- ") { text = String(text.dropFirst(2)) }
                return text.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            }
            .filter { !$0.isEmpty }
    }

    // MARK: Lookup

    var isEmpty: Bool { skills.isEmpty }

    func skill(named raw: String) -> Skill? {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while name.hasPrefix("/") { name.removeFirst() }
        if name.hasPrefix("skill:") { name = String(name.dropFirst("skill:".count)).trimmingCharacters(in: .whitespaces) }
        return skills.first { $0.name.lowercased() == name }
    }

    var names: [String] { skills.map(\.name) }

    /// Skills whose trigger phrases appear in the prompt, ranked by hit count.
    func matchedSkills(for prompt: String, limit: Int = 2) -> [Skill] {
        let lowered = prompt.lowercased()
        guard !lowered.isEmpty else { return [] }
        var scored: [(skill: Skill, hits: Int, order: Int)] = []
        for (order, skill) in skills.enumerated() {
            var hits = 0
            for trigger in skill.triggers {
                let term = trigger.lowercased().trimmingCharacters(in: .whitespaces)
                guard term.count >= 2 else { continue }
                if containsTrigger(lowered, term) {
                    hits += 1
                }
            }
            if hits > 0 { scored.append((skill, hits, order)) }
        }
        return scored
            .sorted { lhs, rhs in
                if lhs.hits != rhs.hits { return lhs.hits > rhs.hits }
                return lhs.order < rhs.order
            }
            .prefix(limit)
            .map(\.skill)
    }

    /// Matches triggers at a word start so "job" matches "jobs" and "job-search",
    /// while "cv" does not match "receive".
    private func containsTrigger(_ text: String, _ trigger: String) -> Bool {
        guard trigger.count >= 2 else { return false }
        var searchStart = text.startIndex
        while let range = text.range(of: trigger, range: searchStart..<text.endIndex) {
            if range.lowerBound == text.startIndex {
                return true
            }
            let previous = text[text.index(before: range.lowerBound)]
            if !previous.isLetter && !previous.isNumber {
                return true
            }
            searchStart = range.upperBound
        }
        return false
    }

    // MARK: Prompt context

    func indexLines() -> [String] {
        skills.map { skill in
            let toolList = skill.tools.isEmpty ? "general" : skill.tools.joined(separator: ", ")
            return "- \(skill.name): \(skill.description) (tools: \(toolList))"
        }
    }

    /// Builds the skills section appended to the live system prompt. The index
    /// is always shown; full instructions are injected for skills triggered by
    /// the prompt (or explicitly requested with `/skill <name>`).
    func promptContext(for request: ChatRequest, forcedSkillName: String? = nil, maxInstructionsCharacters: Int = 6_000) -> String {
        guard !skills.isEmpty else { return "" }
        var lines: [String] = []
        lines.append("## Skills")
        lines.append("You have job-search skill playbooks. When a skill below matches the request, follow its workflow and call the listed tools instead of guessing. You can also call load_skill with a skill name to read it again.")
        lines.append("")
        lines.append("Available skills:")
        lines.append(contentsOf: indexLines())

        var active: [Skill] = []
        if let forcedSkillName = forcedSkillName, let forced = skill(named: forcedSkillName) {
            active = [forced]
        } else {
            let text = ([request.prompt] + request.history.suffix(2).map(\.text)).joined(separator: "\n")
            active = matchedSkills(for: text)
        }
        for skill in active {
            lines.append("")
            lines.append("### Active skill: \(skill.name)")
            if skill.tools.isEmpty {
                lines.append("Declared tools: none")
            } else {
                lines.append("Declared tools: \(skill.tools.joined(separator: ", "))")
            }
            let body = skill.instructions.count > maxInstructionsCharacters
                ? String(skill.instructions.prefix(maxInstructionsCharacters)) + "\n…"
                : skill.instructions
            lines.append(body)
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - load_skill tool

struct LoadSkillTool: AgentTool {
    let library: SkillLibrary

    var definition: ToolDefinition {
        ToolDefinition(
            name: "load_skill",
            title: "Load skill playbook",
            description: "Read the full instructions for a JobPilot skill (for example job-search). Skills describe which tools to use and in what order. Read-only; no approval needed.",
            parameters: [
                "type": "object",
                "properties": [
                    "name": [
                        "type": "string",
                        "description": "Skill name from the Available skills list, for example job-search.",
                        "enum": .array(library.names.map { .string($0) })
                    ]
                ],
                "required": ["name"]
            ],
            risk: .low,
            requiresApproval: false,
            source: .skill
        )
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolExecutionResult {
        let name = try arguments.requiredString("name")
        guard let skill = library.skill(named: name) else {
            let available = library.names.isEmpty ? "none" : library.names.joined(separator: ", ")
            throw ToolExecutionError.notFound("No skill named “\(name)”. Available skills: \(available).")
        }
        var lines: [String] = []
        lines.append("# Skill: \(skill.name)")
        lines.append("")
        lines.append(skill.instructions)
        lines.append("")
        lines.append("Declared tools: \(skill.tools.isEmpty ? "none" : skill.tools.joined(separator: ", "))")
        return ToolExecutionResult(
            summary: "Loaded skill “\(skill.name)”.",
            modelContent: ToolArgumentParsing.capped(lines.joined(separator: "\n"), limit: 16_000)
        )
    }
}
