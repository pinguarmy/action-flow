import Foundation
import Darwin
import ActionFlowCore

// Offline file inspection only. This target deliberately does not import AppKit
// or the runtime, and never runs rules, requests permissions, or uses live paths.
private let helpText = """
Usage: actionflow-cli <command> [path]

Commands:
  help                      Show this help.
  validate <path>           Validate an existing configuration, without writing it.
  summarize <path>          Show counts and rule metadata, not action text.
  plan <path>               Preview redacted action plans. Never execute them.
  example <new-path>        Create a private, disabled example. Never overwrite.
  templates                 List built-in disabled template packs.
  template <id> <new-path>  Export a disabled template pack. Never overwrite.

Paths are explicit local filesystem paths. No default live configuration is used.
JSON output is pretty-printed with sorted keys. Errors are JSON on stderr.
Exit codes: 0 success, 1 invalid configuration, unknown template, or file failure,
2 usage error.
This tool never executes rules, scripts, window actions, or keyboard input.
"""

private struct CLIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private struct ValidationOutput: Encodable {
    let valid: Bool
    let ruleCount: Int
    let schemaVersion: Int
}

private struct TemplateMetadata: Encodable {
    let id: String
    let name: String
    let detail: String
    let ruleCount: Int
    let capabilities: [AutomationCapability]

    init(_ template: RuleTemplate) {
        id = template.id
        name = template.name
        detail = template.detail
        ruleCount = template.rules.count
        let required = Set(template.rules.flatMap { RuleRequirements.capabilities(for: $0, automatic: true) })
        capabilities = AutomationCapability.allCases.filter { required.contains($0) }
    }
}

private struct PlanOutput: Encodable {
    struct Rule: Encodable {
        let id: UUID
        let plan: ExecutionPlan
    }
    let schemaVersion: Int
    let rules: [Rule]

    init(_ configuration: Configuration, declaredSchemaVersion: Int) {
        // The version the file declares, not the in-memory normalized one.
        schemaVersion = declaredSchemaVersion
        // Unlike summarize, plans intentionally omit names and trigger summaries.
        // ExecutionPlan contains descriptive counts, never action payloads.
        rules = configuration.rules.map { Rule(id: $0.id, plan: ExecutionPlan(rule: $0)) }
    }
}

private struct SummaryOutput: Encodable {
    struct Counts: Encodable {
        let rules: Int
        let enabledRules: Int
        let disabledRules: Int
        let actions: Int
        let actionsByKind: [String: Int]
    }
    struct Rule: Encodable {
        let id: UUID
        let name: String
        let trigger: String
        let actionCount: Int
    }
    let schemaVersion: Int
    let automationEnabled: Bool
    let allowScripts: Bool
    let launchAtLogin: Bool
    let counts: Counts
    let rules: [Rule]

    init(_ configuration: Configuration, declaredSchemaVersion: Int) {
        schemaVersion = declaredSchemaVersion
        automationEnabled = configuration.automationEnabled
        allowScripts = configuration.allowScripts
        launchAtLogin = configuration.launchAtLogin
        let actions = configuration.rules.flatMap(\.actions)
        let enabled = configuration.rules.filter(\.enabled).count
        counts = Counts(rules: configuration.rules.count, enabledRules: enabled,
                        disabledRules: configuration.rules.count - enabled, actions: actions.count,
                        actionsByKind: Dictionary(uniqueKeysWithValues: ActionKind.allCases.map { kind in
                            (kind.rawValue, actions.filter { $0.kind == kind }.count)
                        }))
        rules = configuration.rules.map {
            Rule(id: $0.id, name: $0.name, trigger: $0.trigger.summary.english, actionCount: $0.actions.count)
        }
    }
}

private func encoded<Value: Encodable>(_ value: Value) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    var data = try encoder.encode(value)
    data.append(0x0A)
    return data
}

private func output<Value: Encodable>(_ value: Value) throws {
    try FileHandle.standardOutput.write(contentsOf: encoded(value))
}

private func loadExisting(_ path: String) throws -> (configuration: Configuration, declaredSchemaVersion: Int) {
    let url = URL(fileURLWithPath: path).standardizedFileURL
    // ConfigurationStore.load intentionally returns defaults for missing files;
    // an inspection command must instead fail, including removal during a read.
    var before = stat()
    let result = url.withUnsafeFileSystemRepresentation { pointer in
        pointer.map { Darwin.fstatat(AT_FDCWD, $0, &before, 0) } ?? -1
    }
    guard result == 0 else { throw posixError("Cannot inspect configuration", code: errno) }
    guard before.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
        throw CLIError(message: "The configuration must be an existing regular file.")
    }
    let loaded = try ConfigurationStore(url: url).loadWithDeclaredSchemaVersion()
    var after = stat()
    let stillPresent = url.withUnsafeFileSystemRepresentation { pointer in
        pointer.map { Darwin.fstatat(AT_FDCWD, $0, &after, 0) } ?? -1
    }
    guard stillPresent == 0, before.st_dev == after.st_dev, before.st_ino == after.st_ino,
          before.st_size == after.st_size,
          before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
          before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else {
        throw CLIError(message: "The configuration changed while being inspected. Retry with a stable file.")
    }
    return loaded
}

private func exampleConfiguration() -> Configuration {
    // Stable fixture identities make repeated example output reproducible.
    let left = AutomationRule(id: UUID(uuidString: "10000000-0000-4000-8000-000000000001")!,
                              name: "Window to left half", enabled: false, group: "Examples",
                              trigger: Trigger(keyCode: 123),
                              actions: [AutomationAction(.window(.leftHalf),
                                                         id: UUID(uuidString: "20000000-0000-4000-8000-000000000001")!)])
    let right = AutomationRule(id: UUID(uuidString: "10000000-0000-4000-8000-000000000002")!,
                               name: "Window to right half", enabled: false, group: "Examples",
                               trigger: Trigger(keyCode: 124),
                               actions: [AutomationAction(.window(.rightHalf),
                                                         id: UUID(uuidString: "20000000-0000-4000-8000-000000000002")!)])
    return Configuration(rules: [left, right], automationEnabled: false, allowScripts: false, launchAtLogin: false)
}

private func posixError(_ operation: String, code: Int32) -> CLIError {
    CLIError(message: "\(operation): \(String(cString: strerror(code))).")
}

/// Publishing in one step, unlike a fileExists check followed by export, cannot clobber
/// a racing writer, existing symlink, directory, or existing destination file.
private func createConfiguration(_ configuration: Configuration, at path: String) throws {
    let destination = URL(fileURLWithPath: path).standardizedFileURL
    // Like ConfigurationStore, write the oldest schema that can represent the content.
    let data = try encoded(configuration.withMinimumSchemaVersion())
    guard data.count <= ConfigurationStore.maximumFileBytes else {
        throw CLIError(message: "The exported configuration exceeds the configuration file limit.")
    }
    do {
        try PrivateFile.write(data, to: destination, publication: .creating, followsDirectoryLink: false)
    } catch let error as NSError where error.domain == NSPOSIXErrorDomain {
        if error.code == Int(EEXIST) {
            throw CLIError(message: "The destination already exists. No configuration was written or overwritten.")
        }
        throw posixError("Cannot create the configuration", code: Int32(error.code))
    }
    try output(["created": true, "rulesDisabled": true, "automationEnabled": false, "allowScripts": false, "launchAtLogin": false])
}

private func run(_ arguments: [String]) throws -> Int32 {
    guard let command = arguments.first else { throw UsageError() }
    if ["help", "--help", "-h"].contains(command), arguments.count == 1 {
        try FileHandle.standardOutput.write(contentsOf: Data((helpText + "\n").utf8))
        return 0
    }
    if command == "templates" {
        guard arguments.count == 1 else { throw UsageError() }
        try output(RuleTemplates.all.map { TemplateMetadata($0) })
        return 0
    }
    if command == "template" {
        guard arguments.count == 3, !arguments[1].isEmpty, !arguments[2].isEmpty,
              !arguments[1].contains("\0"), !arguments[2].contains("\0") else { throw UsageError() }
        guard let template = RuleTemplates.find(id: arguments[1]) else {
            throw CLIError(message: "Unknown template identifier. Run actionflow-cli templates to list available packs.")
        }
        try createConfiguration(template.configuration, at: arguments[2])
        return 0
    }
    guard arguments.count == 2, ["validate", "summarize", "plan", "example"].contains(command),
          !arguments[1].isEmpty, !arguments[1].contains("\0") else { throw UsageError() }
    switch command {
    case "validate":
        let loaded = try loadExisting(arguments[1])
        try output(ValidationOutput(valid: true, ruleCount: loaded.configuration.rules.count,
                                    schemaVersion: loaded.declaredSchemaVersion))
    case "summarize":
        let loaded = try loadExisting(arguments[1])
        try output(SummaryOutput(loaded.configuration, declaredSchemaVersion: loaded.declaredSchemaVersion))
    case "plan":
        let loaded = try loadExisting(arguments[1])
        try output(PlanOutput(loaded.configuration, declaredSchemaVersion: loaded.declaredSchemaVersion))
    case "example":
        try createConfiguration(exampleConfiguration(), at: arguments[1])
    default:
        throw UsageError()
    }
    return 0
}

private struct UsageError: Error {}

let exitCode: Int32
do {
    exitCode = try run(Array(CommandLine.arguments.dropFirst()))
} catch is UsageError {
    let message = ["error": "Invalid usage. Run actionflow-cli help.\n" + helpText]
    if let data = try? encoded(message) { try? FileHandle.standardError.write(contentsOf: data) }
    exitCode = 2
} catch {
    if let data = try? encoded(["error": error.localizedDescription]) {
        try? FileHandle.standardError.write(contentsOf: data)
    }
    exitCode = 1
}
Darwin.exit(exitCode)
