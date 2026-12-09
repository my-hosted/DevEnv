import Combine
import Darwin
import Foundation

enum ProjectAvailability: Equatable, Sendable {
    case unknown
    case available
    case unavailable(String)

    var isUnavailable: Bool {
        if case .unavailable = self { true } else { false }
    }
}

enum ProjectRootBoundary: String, Codable, Equatable, Sendable {
    case manifest
    case git
    case explicit
}

enum ProjectRepositoryState: Equatable, Sendable {
    case branch(String)
    case detached(String)
    case nonGit
    case unknown

    static func read(projectRoot: String, fileManager: FileManager = .default) -> Self {
        var directory = URL(fileURLWithPath: projectRoot, isDirectory: true).standardizedFileURL
        while true {
            let marker = directory.appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: marker.path, isDirectory: &isDirectory) {
                let gitDirectory: URL
                if isDirectory.boolValue {
                    gitDirectory = marker
                } else {
                    guard let text = try? String(contentsOf: marker, encoding: .utf8),
                          text.hasPrefix("gitdir:") else { return .unknown }
                    let path = text.dropFirst("gitdir:".count)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    gitDirectory = URL(fileURLWithPath: path, relativeTo: directory).standardizedFileURL
                }
                guard let head = try? String(
                    contentsOf: gitDirectory.appendingPathComponent("HEAD"),
                    encoding: .utf8
                ).trimmingCharacters(in: .whitespacesAndNewlines), !head.isEmpty else { return .unknown }
                if head.hasPrefix("ref: refs/heads/") {
                    return .branch(String(head.dropFirst("ref: refs/heads/".count)))
                }
                return .detached(String(head.prefix(8)))
            }
            let parent = directory.deletingLastPathComponent()
            guard parent.path != directory.path else { return .nonGit }
            directory = parent
        }
    }
}

struct Workspace: Codable, Identifiable, Equatable, Sendable {
    static let defaultWorkspace = Workspace(id: "default", name: "默认工作区")
    let id: String
    var name: String
    var accounts: [WorkspaceAccount]

    var preferredAccount: WorkspaceAccount? {
        accounts.first(where: \.isDefault) ?? accounts.first
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, accounts
    }

    init(id: String, name: String, accounts: [WorkspaceAccount] = []) {
        self.id = id
        self.name = name
        self.accounts = WorkspaceAccount.enforceSingleDefault(accounts)
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        let decodedAccounts = try values.decodeIfPresent([WorkspaceAccount].self, forKey: .accounts) ?? []
        guard Set(decodedAccounts.map(\.id)).count == decodedAccounts.count else {
            throw ProjectRecordStoreError.corrupt
        }
        accounts = WorkspaceAccount.enforceSingleDefault(decodedAccounts)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(accounts, forKey: .accounts)
    }
}

enum WorkspaceMoveTarget: Identifiable {
    case project(String)
    case configuration(String)

    var id: String {
        switch self {
        case let .project(id): "project:\(id)"
        case let .configuration(id): "configuration:\(id)"
        }
    }
}

struct ProjectRecord: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var workspaceID: String
    var title: String

    let path: String
    let firstDiscoveredAt: Date
    var lastDiscoveredAt: Date
    var isNew: Bool
    var boundary: ProjectRootBoundary
    var availability: ProjectAvailability

    /// Project-wide shell snippet (for example `source .env`) that runs before
    /// every run configuration command owned by this project. `nil` or blank
    /// means no injection.
    var environmentInjectionCommand: String?

    /// Trimmed, non-empty injection command, or `nil` when nothing should run.
    var normalizedEnvironmentInjectionCommand: String? {
        guard let value = environmentInjectionCommand?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, path, firstDiscoveredAt, lastDiscoveredAt, isNew, boundary, workspaceID
        case environmentInjectionCommand
    }

    init(
        id: String = UUID().uuidString,
        path: String,
        discoveredAt: Date,
        isNew: Bool = true,
        boundary: ProjectRootBoundary = .manifest,
        workspaceID: String = Workspace.defaultWorkspace.id,
        environmentInjectionCommand: String? = nil
    ) {
        self.id = id
        self.workspaceID = workspaceID
        title = URL(fileURLWithPath: path, isDirectory: true).lastPathComponent
        self.path = path
        firstDiscoveredAt = discoveredAt
        lastDiscoveredAt = discoveredAt
        self.isNew = isNew
        self.boundary = boundary
        availability = .unknown
        let normalized = environmentInjectionCommand?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.environmentInjectionCommand = normalized?.isEmpty == false ? normalized : nil
    }

    init(from decoder: Decoder) throws {
        try self.init(from: decoder, legacy: false)
    }

    fileprivate init(from decoder: Decoder, legacy: Bool) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        path = try values.decode(String.self, forKey: .path)
        workspaceID = try values.decodeIfPresent(String.self, forKey: .workspaceID) ?? Workspace.defaultWorkspace.id
        id = legacy ? UUID().uuidString : try values.decode(String.self, forKey: .id)
        title = legacy
            ? URL(fileURLWithPath: path, isDirectory: true).lastPathComponent
            : try values.decode(String.self, forKey: .title)
        firstDiscoveredAt = try values.decode(Date.self, forKey: .firstDiscoveredAt)
        lastDiscoveredAt = try values.decode(Date.self, forKey: .lastDiscoveredAt)
        isNew = try values.decode(Bool.self, forKey: .isNew)
        boundary = try values.decodeIfPresent(ProjectRootBoundary.self, forKey: .boundary) ?? .manifest
        availability = .unknown
        let injection = try values.decodeIfPresent(String.self, forKey: .environmentInjectionCommand)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        environmentInjectionCommand = injection?.isEmpty == false ? injection : nil
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(workspaceID, forKey: .workspaceID)
        try values.encode(title, forKey: .title)
        try values.encode(path, forKey: .path)
        try values.encode(firstDiscoveredAt, forKey: .firstDiscoveredAt)
        try values.encode(lastDiscoveredAt, forKey: .lastDiscoveredAt)
        try values.encode(isNew, forKey: .isNew)
        try values.encode(boundary, forKey: .boundary)
        try values.encodeIfPresent(environmentInjectionCommand, forKey: .environmentInjectionCommand)
    }
}

struct IgnoredProject: Codable, Identifiable, Equatable, Sendable {
    var id: String { workspaceID == Workspace.defaultWorkspace.id ? path : "\(workspaceID):\(path)" }

    let path: String
    let ignoredAt: Date
    let boundary: ProjectRootBoundary?
    var workspaceID: String

    init(path: String, ignoredAt: Date, boundary: ProjectRootBoundary?, workspaceID: String = Workspace.defaultWorkspace.id) {
        self.path = path
        self.ignoredAt = ignoredAt
        self.boundary = boundary
        self.workspaceID = workspaceID
    }

    private enum CodingKeys: String, CodingKey { case path, ignoredAt, boundary, workspaceID }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        path = try values.decode(String.self, forKey: .path)
        ignoredAt = try values.decode(Date.self, forKey: .ignoredAt)
        boundary = try values.decodeIfPresent(ProjectRootBoundary.self, forKey: .boundary)
        workspaceID = try values.decodeIfPresent(String.self, forKey: .workspaceID) ?? Workspace.defaultWorkspace.id
    }
}

struct ProjectRemovalSummary: Equatable, Sendable {
    let projectCount: Int
    let ignoredProjectCount: Int

    var totalCount: Int { projectCount + ignoredProjectCount }
}

struct WorkspaceAccount: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var label: String?
    var username: String
    var password: String?
    var loginURL: String?
    var note: String?
    var isDefault: Bool

    var displayTitle: String {
        if let label, !label.isEmpty { return label }
        return username
    }

    var hasPassword: Bool {
        password?.isEmpty == false
    }

    init(
        id: String = UUID().uuidString,
        label: String? = nil,
        username: String,
        password: String? = nil,
        loginURL: String? = nil,
        note: String? = nil,
        isDefault: Bool = false
    ) {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = trimmedID.isEmpty ? UUID().uuidString : trimmedID
        let normalizedLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.label = normalizedLabel?.isEmpty == false ? normalizedLabel : nil
        self.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        self.password = password?.isEmpty == false ? password : nil
        let normalizedLoginURL = loginURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.loginURL = normalizedLoginURL?.isEmpty == false ? normalizedLoginURL : nil
        let normalizedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.note = normalizedNote?.isEmpty == false ? normalizedNote : nil
        self.isDefault = isDefault
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, username, password, loginURL, note, isDefault
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try values.decode(String.self, forKey: .id).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawID.isEmpty, !rawID.contains("\0") else {
            throw ProjectRecordStoreError.corrupt
        }
        id = rawID
        let rawLabel = try values.decodeIfPresent(String.self, forKey: .label)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawLabel, rawLabel.contains("\0") { throw ProjectRecordStoreError.corrupt }
        label = rawLabel?.isEmpty == false ? rawLabel : nil

        let rawUsername = try values.decode(String.self, forKey: .username)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawUsername.isEmpty, !rawUsername.contains("\0") else {
            throw ProjectRecordStoreError.corrupt
        }
        username = rawUsername

        let rawPassword = try values.decodeIfPresent(String.self, forKey: .password)
        if let rawPassword, rawPassword.contains("\0") { throw ProjectRecordStoreError.corrupt }
        password = rawPassword?.isEmpty == false ? rawPassword : nil

        let rawLoginURL = try values.decodeIfPresent(String.self, forKey: .loginURL)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawLoginURL, rawLoginURL.contains("\0") { throw ProjectRecordStoreError.corrupt }
        loginURL = rawLoginURL?.isEmpty == false ? rawLoginURL : nil

        let rawNote = try values.decodeIfPresent(String.self, forKey: .note)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawNote, rawNote.contains("\0") { throw ProjectRecordStoreError.corrupt }
        note = rawNote?.isEmpty == false ? rawNote : nil

        isDefault = try values.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
    }

    static func normalizeList(_ accounts: [WorkspaceAccount]) throws -> [WorkspaceAccount] {
        var result: [WorkspaceAccount] = []
        var usedIDs: Set<String> = []
        var hasDefault = false

        for account in accounts {
            let trimmedUsername = account.username.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedUsername.isEmpty else {
                throw WorkspaceAccountError.usernameRequired
            }
            guard !trimmedUsername.contains("\0"),
                  !(account.label?.contains("\0") ?? false),
                  !(account.password?.contains("\0") ?? false),
                  !(account.loginURL?.contains("\0") ?? false),
                  !(account.note?.contains("\0") ?? false) else {
                throw WorkspaceAccountError.invalidField
            }
            let rawID = account.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedID = (!rawID.isEmpty && !rawID.contains("\0") && usedIDs.insert(rawID).inserted)
                ? rawID
                : UUID().uuidString
            usedIDs.insert(normalizedID)

            let effectiveDefault: Bool
            if account.isDefault && !hasDefault {
                effectiveDefault = true
                hasDefault = true
            } else {
                effectiveDefault = false
            }

            result.append(WorkspaceAccount(
                id: normalizedID,
                label: account.label,
                username: trimmedUsername,
                password: account.password,
                loginURL: account.loginURL,
                note: account.note,
                isDefault: effectiveDefault
            ))
        }
        return result
    }

    static func enforceSingleDefault(_ accounts: [WorkspaceAccount]) -> [WorkspaceAccount] {
        var hasDefault = false
        return accounts.map { account in
            var copy = account
            if copy.isDefault {
                if hasDefault {
                    copy.isDefault = false
                } else {
                    hasDefault = true
                }
            }
            return copy
        }
    }
}

enum WorkspaceAccountError: LocalizedError {
    case workspaceNotFound
    case usernameRequired
    case invalidField

    var errorDescription: String? {
        switch self {
        case .workspaceNotFound: "所属工作区不存在"
        case .usernameRequired: "关联账号的用户名不能为空"
        case .invalidField: "关联账号包含无效字符"
        }
    }
}

struct ProjectRunConfiguration: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var workspaceID: String
    var projectID: String?
    var deletedProjectTitle: String?
    var deletedProjectPath: String?
    var name: String
    var command: String
    var workingDirectory: String
    var webURL: String?
    var autoOpenWeb: Bool
    var autoOpenWebDelaySeconds: Int
    let sourceIdentity: String?
    let sourceProjectID: String?
    var isEnabled: Bool

    var missingProjectTitle: String {
        "\(deletedProjectTitle ?? projectID ?? "项目")（已失效）"
    }

    func associatedProject(in records: [ProjectRecord]) -> ProjectRecord? {
        guard deletedProjectPath == nil else { return nil }
        return records.first { $0.id == projectID && $0.workspaceID == workspaceID }
    }

    mutating func invalidateProjectAssociation(_ project: ProjectRecord) {
        deletedProjectTitle = project.title
        deletedProjectPath = project.path
        if !NSString(string: workingDirectory).isAbsolutePath,
           let directory = try? ProjectRunWorkingDirectory.location(
               projectRoot: project.path, workingDirectory: workingDirectory
           ) {
            workingDirectory = directory.path
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, projectID, name, command, workingDirectory, webURL, autoOpenWeb, autoOpenWebDelaySeconds
        case sourceIdentity, sourceProjectID, isEnabled, workspaceID
        case deletedProjectTitle, deletedProjectPath
    }

    init(
        id: String = UUID().uuidString,
        projectID: String? = nil,
        name: String,
        command: String,
        workingDirectory: String,
        webURL: String? = nil,
        autoOpenWeb: Bool = false,
        autoOpenWebDelaySeconds: Int = 2,
        sourceIdentity: String? = nil,
        sourceProjectID: String? = nil,
        isEnabled: Bool = true,
        workspaceID: String = Workspace.defaultWorkspace.id
    ) {
        self.id = id
        self.projectID = projectID
        self.workspaceID = workspaceID
        self.name = name
        self.command = command
        self.workingDirectory = workingDirectory
        self.webURL = webURL
        self.autoOpenWeb = autoOpenWeb
        self.autoOpenWebDelaySeconds = min(max(autoOpenWebDelaySeconds, 0), 60)
        self.sourceIdentity = sourceIdentity
        self.sourceProjectID = sourceProjectID
        self.isEnabled = isEnabled
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        projectID = try values.decodeIfPresent(String.self, forKey: .projectID)
        deletedProjectTitle = try values.decodeIfPresent(String.self, forKey: .deletedProjectTitle)
        deletedProjectPath = try values.decodeIfPresent(String.self, forKey: .deletedProjectPath)
        workspaceID = try values.decodeIfPresent(String.self, forKey: .workspaceID) ?? Workspace.defaultWorkspace.id
        name = try values.decode(String.self, forKey: .name)
        command = try values.decode(String.self, forKey: .command)
        workingDirectory = try values.decode(String.self, forKey: .workingDirectory)
        webURL = try values.decodeIfPresent(String.self, forKey: .webURL)
        autoOpenWeb = try values.decodeIfPresent(Bool.self, forKey: .autoOpenWeb) ?? false
        autoOpenWebDelaySeconds = min(max(try values.decodeIfPresent(Int.self, forKey: .autoOpenWebDelaySeconds) ?? 2, 0), 60)
        sourceIdentity = try values.decodeIfPresent(String.self, forKey: .sourceIdentity)
        sourceProjectID = try values.decodeIfPresent(String.self, forKey: .sourceProjectID)
        isEnabled = try values.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }
}

/// Pure ordering helpers for the run configuration tile grid.
///
/// Tiling is a display-only preference: the stored order is a list of
/// configuration identities scoped to one workspace and never alters the
/// persisted `ProjectRunConfiguration` model itself.
enum RunTileOrder {
    /// Merge a persisted order with the currently visible configurations.
    ///
    /// Identities that still exist keep their stored relative order; any
    /// configuration missing from `storedOrder` is appended in the order it
    /// appears in `visible`. A deleted configuration simply drops out while
    /// the remaining cards keep the order they had before deletion.
    static func arrange(
        _ visible: [ProjectRunConfiguration],
        storedOrder: [String]
    ) -> [ProjectRunConfiguration] {
        let byID = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [ProjectRunConfiguration] = []
        var used: Set<String> = []
        for id in storedOrder {
            guard let configuration = byID[id], used.insert(id).inserted else { continue }
            result.append(configuration)
        }
        for configuration in visible where used.insert(configuration.id).inserted {
            result.append(configuration)
        }
        return result
    }

    /// Move `draggedID` to sit immediately before `targetID` in `order`.
    ///
    /// Returns the input unchanged when either identity is unknown or when the
    /// two identities are equal.
    static func moving(_ draggedID: String, before targetID: String, in order: [String]) -> [String] {
        moving(draggedID, to: targetID, after: false, in: order)
    }

    /// Move `draggedID` to sit immediately before or after `targetID`.
    ///
    /// Dropping `after` on the last card is how a card reaches the end of the
    /// list. The target index is recomputed after the removal so the move is
    /// correct regardless of drag direction.
    static func moving(_ draggedID: String, to targetID: String, after: Bool, in order: [String]) -> [String] {
        guard draggedID != targetID,
              let from = order.firstIndex(of: draggedID) else { return order }
        var result = order
        result.remove(at: from)
        guard let target = result.firstIndex(of: targetID) else { return order }
        let insertionIndex = after ? target + 1 : target
        result.insert(draggedID, at: min(max(insertionIndex, 0), result.count))
        return result
    }

    /// Drop identities that no longer exist so a deleted configuration does not
    /// keep an empty slot in the stored order.
    static func pruning(_ order: [String], to existingIDs: Set<String>) -> [String] {
        order.filter(existingIDs.contains)
    }
}

struct ProjectRunSuggestion: Equatable, Identifiable, Sendable {
    let id: String
    let projectID: String
    let name: String
    let command: String
    let workingDirectory: String
    let sourceIdentity: String
    let sourceDescription: String

    init(
        projectID: String,
        name: String,
        command: String,
        workingDirectory: String,
        sourceIdentity: String,
        sourceDescription: String
    ) {
        self.projectID = projectID
        self.name = name
        self.command = command
        self.workingDirectory = workingDirectory
        self.sourceIdentity = sourceIdentity
        self.sourceDescription = sourceDescription
        id = "\(projectID):\(sourceIdentity)"
    }
}

/// Static, local-only run suggestion discovery. It never invokes project tools.
struct ProjectRunSuggestionScanner: Sendable {
    private static let composeNames = ["compose.yaml", "compose.yml", "docker-compose.yaml", "docker-compose.yml"]
    private static let packageManagers: Set<String> = ["npm", "pnpm", "yarn", "bun"]
    private static let runScriptBases: Set<String> = ["dev", "start", "serve"]
    private static let nonRunScriptBases: Set<String> = ["build", "test", "lint", "migrate", "migration", "check", "typecheck"]

    func scan(project: ProjectRecord, analysis: ProjectRequirementsAnalysis) -> [ProjectRunSuggestion] {
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL
        guard analysis.rootPath == root.path else { return [] }
        var suggestions: [ProjectRunSuggestion] = []
        for component in analysis.components {
            let directory = component.relativePath == "."
                ? root
                : root.appendingPathComponent(component.relativePath, isDirectory: true)
            if component.manifestNames.contains("package.json"),
               let manager = uniquePackageManager(component),
               let scripts = packageScripts(at: directory.appendingPathComponent("package.json")) {
                for name in scripts.keys.sorted() where isRunScript(name) {
                    let packageRelative = relativePath(directory.appendingPathComponent("package.json"), from: root)
                    let source = "\(packageRelative)#scripts.\(name)"
                    suggestions.append(ProjectRunSuggestion(
                        projectID: project.id,
                        name: "Node.js · \(name)",
                        command: "\(manager) run \(name)",
                        workingDirectory: component.relativePath,
                        sourceIdentity: source,
                        sourceDescription: "\(packageRelative) · scripts.\(name)"
                    ))
                }
            }
            if component.manifestNames.contains("pyproject.toml"),
               component.requirements.contains(where: { $0.capability == "uv" }) {
                let manifest = directory.appendingPathComponent("pyproject.toml")
                let relative = relativePath(manifest, from: root)
                for entry in pythonEntries(at: manifest) {
                    suggestions.append(ProjectRunSuggestion(
                        projectID: project.id,
                        name: "Python · \(entry)",
                        command: "uv run \(entry)",
                        workingDirectory: component.relativePath,
                        sourceIdentity: "\(relative)#project.scripts.\(entry)",
                        sourceDescription: "\(relative) · project.scripts.\(entry)"
                    ))
                }
            }
            if component.manifestNames.contains("Cargo.toml") {
                let manifest = directory.appendingPathComponent("Cargo.toml")
                let relative = relativePath(manifest, from: root)
                for target in cargoBinTargets(at: manifest) {
                    let features = target.features.isEmpty
                        ? ""
                        : " --features \(target.features.joined(separator: ","))"
                    suggestions.append(ProjectRunSuggestion(
                        projectID: project.id,
                        name: "Cargo · \(target.name)",
                        command: "cargo run --bin \(target.name)\(features)",
                        workingDirectory: component.relativePath,
                        sourceIdentity: "\(relative)#bin.\(target.name)",
                        sourceDescription: "\(relative) · bin.\(target.name)"
                    ))
                }
            }
            if let composeName = Self.composeNames.first(where: component.manifestNames.contains),
               isReadable(directory.appendingPathComponent(composeName)) {
                let relative = relativePath(directory.appendingPathComponent(composeName), from: root)
                suggestions.append(ProjectRunSuggestion(
                    projectID: project.id,
                    name: "Compose · \(composeName)",
                    command: "docker compose up",
                    workingDirectory: component.relativePath,
                    sourceIdentity: "\(relative)#compose",
                    sourceDescription: composeName
                ))
            }
        }
        return suggestions.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    private func uniquePackageManager(_ component: ProjectComponent) -> String? {
        let managers = Set(component.requirements.compactMap { requirement in
            Self.packageManagers.contains(requirement.capability) ? requirement.capability : nil
        })
        return managers.count == 1 ? managers.first : nil
    }

    private func packageScripts(at file: URL) -> [String: String]? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let size = attributes[.size] as? NSNumber,
              size.intValue <= ProjectRequirementsScanner.maxManifestBytes,
              let data = try? Data(contentsOf: file),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let scripts = object["scripts"] as? [String: Any] else { return nil }
        return scripts.reduce(into: [:]) { result, entry in
            if let value = entry.value as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result[entry.key] = value
            }
        }
    }

    private func pythonEntries(at file: URL) -> [String] {
        guard let text = manifestText(at: file) else { return [] }
        var section: [String] = []
        var scriptsMode: String?
        var entries: [String: Int] = [:]
        func addEntry(_ name: String, _ rawValue: Substring) {
            guard isSafeCommandName(name),
                  let target = staticTomlString(rawValue),
                  target.range(
                    of: #"^[A-Za-z_][A-Za-z0-9_.]*:[A-Za-z_][A-Za-z0-9_.]*$"#,
                    options: .regularExpression
                  ) != nil else { return }
            entries[name, default: 0] += 1
        }
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = tomlLineWithoutComment(String(rawLine))
            if line.hasPrefix("[") && line.hasSuffix("]") {
                guard !line.hasPrefix("[["),
                      let path = staticTomlKeyPath(String(line.dropFirst().dropLast())) else {
                    section = []
                    continue
                }
                section = path
                if section == ["project", "scripts"] {
                    guard scriptsMode == nil else { return [] }
                    scriptsMode = "table"
                }
                continue
            }
            guard let separator = unquotedIndex(of: "=", in: line),
                  let keyPath = staticTomlKeyPath(String(line[..<separator])) else { continue }
            let value = line[line.index(after: separator)...]
            let path = section + keyPath
            if path == ["project", "dynamic"] {
                guard let dynamic = staticTomlStringArray(value) else { return [] }
                if dynamic.contains("scripts") { return [] }
            } else if section == ["project"], keyPath == ["scripts"] {
                guard scriptsMode == nil, let inlineEntries = staticTomlInlineTable(value) else { return [] }
                scriptsMode = "inline"
                for (name, target) in inlineEntries { addEntry(name, target[target.startIndex...]) }
            } else if path.count == 3, Array(path.prefix(2)) == ["project", "scripts"] {
                if section.isEmpty || section == ["project"] {
                    guard scriptsMode == nil || scriptsMode == "dotted" else { return [] }
                    scriptsMode = "dotted"
                }
                addEntry(path[2], value)
            }
        }
        guard entries.values.allSatisfy({ $0 == 1 }) else { return [] }
        return entries.keys.sorted()
    }

    private func cargoBinTargets(at file: URL) -> [(name: String, features: [String])] {
        guard let text = manifestText(at: file) else { return [] }
        var inBin = false
        var currentNames: [String] = []
        var currentFeatures: [String]? = []
        var sawRequiredFeatures = false
        var targets: [String: [[String]]] = [:]
        func finishTarget() {
            if currentNames.count == 1, let currentFeatures {
                targets[currentNames[0], default: []].append(currentFeatures)
            }
            currentNames.removeAll()
            currentFeatures = []
            sawRequiredFeatures = false
        }
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = tomlLineWithoutComment(String(rawLine))
            if line == "[[bin]]" {
                finishTarget()
                inBin = true
                continue
            }
            if line.hasPrefix("[") {
                finishTarget()
                inBin = false
                continue
            }
            guard inBin, let separator = unquotedIndex(of: "=", in: line),
                  let keyPath = staticTomlKeyPath(String(line[..<separator])),
                  keyPath.count == 1 else { continue }
            let key = keyPath[0]
            let value = line[line.index(after: separator)...]
            if key == "required-features" {
                guard !sawRequiredFeatures else { currentFeatures = nil; continue }
                sawRequiredFeatures = true
                currentFeatures = staticTomlStringArray(value).flatMap { features in
                    features.allSatisfy(isSafeCargoFeature) ? features : nil
                }
            } else if key == "name", let name = staticTomlString(value), isSafeCommandName(name) {
                currentNames.append(name)
            }
        }
        finishTarget()
        return targets.compactMap { name, declarations in
            declarations.count == 1 ? (name, declarations[0]) : nil
        }.sorted { $0.name < $1.name }
    }

    private func manifestText(at file: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let size = attributes[.size] as? NSNumber,
              size.intValue <= ProjectRequirementsScanner.maxManifestBytes,
              let data = try? Data(contentsOf: file) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func staticTomlString(_ rawValue: Substring) -> String? {
        let value = tomlLineWithoutComment(String(rawValue))
        guard value.count >= 2, let first = value.first, first == value.last,
              first == "\"" || first == "'" else { return nil }
        let result = String(value.dropFirst().dropLast())
        return result.contains(first) || result.contains("\\") ? nil : result
    }

    private func staticTomlKey(_ rawValue: String) -> String? {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if isSafeCommandName(value) { return value }
        return staticTomlString(value[value.startIndex...]).flatMap { isSafeCommandName($0) ? $0 : nil }
    }

    private func staticTomlKeyPath(_ rawValue: String) -> [String]? {
        guard let parts = splitStaticToml(rawValue, separator: ".") else { return nil }
        let keys = parts.compactMap(staticTomlKey)
        return keys.count == parts.count ? keys : nil
    }

    private func staticTomlStringArray(_ rawValue: Substring) -> [String]? {
        let value = tomlLineWithoutComment(String(rawValue))
        guard value.first == "[", value.last == "]",
              let parts = splitStaticToml(String(value.dropFirst().dropLast()), separator: ",") else { return nil }
        if parts.count == 1, parts[0].trimmingCharacters(in: .whitespaces).isEmpty { return [] }
        let strings = parts.compactMap { part in
            staticTomlString(part[part.startIndex...])
        }
        return strings.count == parts.count ? strings : nil
    }

    private func staticTomlInlineTable(_ rawValue: Substring) -> [(String, String)]? {
        let value = tomlLineWithoutComment(String(rawValue))
        guard value.first == "{", value.last == "}",
              let parts = splitStaticToml(String(value.dropFirst().dropLast()), separator: ",") else { return nil }
        var entries: [(String, String)] = []
        for part in parts {
            guard let separator = unquotedIndex(of: "=", in: part),
                  let key = staticTomlKey(String(part[..<separator])),
                  staticTomlString(part[part.index(after: separator)...]) != nil else { return nil }
            entries.append((key, String(part[part.index(after: separator)...])))
        }
        return entries
    }

    private func splitStaticToml(_ value: String, separator: Character) -> [String]? {
        var quote: Character?
        var start = value.startIndex
        var parts: [String] = []
        for index in value.indices {
            let character = value[index]
            if character == "\\" { return nil }
            if let currentQuote = quote {
                if character == currentQuote { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == separator {
                parts.append(String(value[start..<index]))
                start = value.index(after: index)
            }
        }
        guard quote == nil else { return nil }
        parts.append(String(value[start...]))
        return parts
    }

    private func unquotedIndex(of needle: Character, in value: String) -> String.Index? {
        var quote: Character?
        for index in value.indices {
            let character = value[index]
            if let currentQuote = quote {
                if character == currentQuote { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == needle {
                return index
            }
        }
        return nil
    }

    private func tomlLineWithoutComment(_ rawValue: String) -> String {
        var quote: Character?
        for index in rawValue.indices {
            let character = rawValue[index]
            if let currentQuote = quote {
                if character == currentQuote { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "#" {
                return String(rawValue[..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isSafeCommandName(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil
    }

    private func isSafeCargoFeature(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9][A-Za-z0-9_./+:-]*$"#, options: .regularExpression) != nil
    }

    private func isRunScript(_ name: String) -> Bool {
        let lowercased = name.lowercased()
        guard !Self.runScriptBases.contains(lowercased) else { return true }
        let parts = lowercased.split { ":/-".contains($0) || $0 == "." }
        guard parts.count > 1,
              let runIndex = parts.firstIndex(where: { Self.runScriptBases.contains(String($0)) }),
              runIndex == parts.startIndex || runIndex == parts.index(before: parts.endIndex) else { return false }
        return !parts.contains { Self.nonRunScriptBases.contains(String($0)) }
    }

    private func isReadable(_ file: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let size = attributes[.size] as? NSNumber,
              size.intValue <= ProjectRequirementsScanner.maxManifestBytes else { return false }
        return (try? Data(contentsOf: file)) != nil
    }

    private func relativePath(_ file: URL, from root: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let path = file.standardizedFileURL.path
        guard path != rootPath else { return "." }
        return String(path.dropFirst(rootPath.count + 1))
    }
}

struct ProjectRecordDocument: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 10

    let schemaVersion: Int
    var records: [ProjectRecord]
    var ignoredProjects: [IgnoredProject]
    var runConfigurations: [ProjectRunConfiguration]
    var workspaces: [Workspace]
    var selectedWorkspaceID: String

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, records, ignoredProjects, runConfigurations
        case workspaces, selectedWorkspaceID
    }

    init(
        records: [ProjectRecord] = [],
        ignoredProjects: [IgnoredProject] = [],
        runConfigurations: [ProjectRunConfiguration] = [],
        workspaces: [Workspace] = [Workspace.defaultWorkspace],
        selectedWorkspaceID: String = Workspace.defaultWorkspace.id
    ) {
        schemaVersion = Self.currentSchemaVersion
        self.records = records
        self.ignoredProjects = ignoredProjects
        self.runConfigurations = runConfigurations
        self.workspaces = workspaces
        self.selectedWorkspaceID = selectedWorkspaceID
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let storedSchemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        guard (1 ... Self.currentSchemaVersion).contains(storedSchemaVersion) else {
            throw ProjectRecordStoreError.incompatibleSchema(storedSchemaVersion)
        }
        schemaVersion = Self.currentSchemaVersion
        workspaces = storedSchemaVersion < 6 ? [Workspace.defaultWorkspace]
            : try values.decode([Workspace].self, forKey: .workspaces)
        selectedWorkspaceID = storedSchemaVersion < 6 ? Workspace.defaultWorkspace.id
            : try values.decode(String.self, forKey: .selectedWorkspaceID)
        guard Set(workspaces.map(\.id)).count == workspaces.count,
              workspaces.allSatisfy({ !$0.id.isEmpty && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              (workspaces.isEmpty ? selectedWorkspaceID.isEmpty : workspaces.map(\.id).contains(selectedWorkspaceID)) else {
            throw ProjectRecordStoreError.corrupt
        }
        if storedSchemaVersion < 5 {
            var legacyRecords = try values.nestedUnkeyedContainer(forKey: .records)
            records = []
            while !legacyRecords.isAtEnd {
                records.append(try ProjectRecord(from: legacyRecords.superDecoder(), legacy: true))
            }
            guard Set(records.map(\.path)).count == records.count else {
                throw ProjectRecordStoreError.corrupt
            }
        } else {
            records = try values.decode([ProjectRecord].self, forKey: .records)
        }
        guard Set(records.map(\.id)).count == records.count,
              records.allSatisfy({ !$0.id.isEmpty && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw ProjectRecordStoreError.corrupt
        }
        ignoredProjects = try values.decode([IgnoredProject].self, forKey: .ignoredProjects)
        runConfigurations = storedSchemaVersion == 1
            ? []
            : try values.decode([ProjectRunConfiguration].self, forKey: .runConfigurations)
        if storedSchemaVersion < 5 {
            let projectIDs = Dictionary(uniqueKeysWithValues: records.map { ($0.path, $0.id) })
            runConfigurations = runConfigurations.map { configuration in
                ProjectRunConfiguration(
                    id: configuration.id,
                    projectID: configuration.projectID.flatMap { projectIDs[$0] } ?? configuration.projectID,
                    name: configuration.name,
                    command: configuration.command,
                    workingDirectory: configuration.workingDirectory,
                    sourceIdentity: configuration.sourceIdentity,
                    isEnabled: configuration.isEnabled
                )
            }
        }
        if storedSchemaVersion < 7 {
            runConfigurations = runConfigurations.map { configuration in
                ProjectRunConfiguration(
                    id: configuration.id, projectID: configuration.projectID,
                    name: configuration.name, command: configuration.command,
                    workingDirectory: configuration.workingDirectory,
                    sourceIdentity: configuration.sourceIdentity,
                    sourceProjectID: configuration.sourceIdentity == nil ? nil : configuration.projectID,
                    isEnabled: configuration.isEnabled, workspaceID: configuration.workspaceID
                )
            }
        }
        if storedSchemaVersion < 6 {
            for index in records.indices { records[index].workspaceID = Workspace.defaultWorkspace.id }
            for index in ignoredProjects.indices { ignoredProjects[index].workspaceID = Workspace.defaultWorkspace.id }
            for index in runConfigurations.indices { runConfigurations[index].workspaceID = Workspace.defaultWorkspace.id }
        } else {
            // Defaults are for legacy decoding only; current documents must declare every owner.
            struct Ownership: Decodable { let workspaceID: String }
            let workspaceIDs = Set(workspaces.map(\.id))
            for key in [CodingKeys.records, .ignoredProjects, .runConfigurations] {
                let owners = try values.decode([Ownership].self, forKey: key)
                guard owners.allSatisfy({ workspaceIDs.contains($0.workspaceID) }) else {
                    throw ProjectRecordStoreError.corrupt
                }
            }
            let projectWorkspaces = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.workspaceID) })
            guard runConfigurations.allSatisfy({ configuration in
                (storedSchemaVersion >= 8 && configuration.deletedProjectPath != nil)
                    || (configuration.projectID.flatMap { projectWorkspaces[$0] }.map { $0 == configuration.workspaceID } ?? true)
            }), Set(runConfigurations.map(\.id)).count == runConfigurations.count,
                Set(ignoredProjects.map(\.id)).count == ignoredProjects.count else {
                throw ProjectRecordStoreError.corrupt
            }
        }
        if storedSchemaVersion == 10 {
            // Smoothly lift legacy configuration-scoped accounts (early v10 drafts) up to their owning workspace.
            struct LegacyConfigurationAccounts: Decodable {
                let workspaceID: String?
                let accounts: [WorkspaceAccount]?
            }
            let legacyEntries = try values.decode([LegacyConfigurationAccounts].self, forKey: .runConfigurations)
            var liftedByWorkspace: [String: [WorkspaceAccount]] = [:]
            for entry in legacyEntries {
                guard let legacyAccounts = entry.accounts, !legacyAccounts.isEmpty else { continue }
                guard Set(legacyAccounts.map(\.id)).count == legacyAccounts.count else {
                    throw ProjectRecordStoreError.corrupt
                }
                let targetWorkspaceID = entry.workspaceID ?? Workspace.defaultWorkspace.id
                liftedByWorkspace[targetWorkspaceID, default: []].append(contentsOf: legacyAccounts)
            }
            if !liftedByWorkspace.isEmpty {
                for index in workspaces.indices {
                    let workspaceID = workspaces[index].id
                    guard let lifted = liftedByWorkspace[workspaceID], !lifted.isEmpty else { continue }
                    var merged = workspaces[index].accounts
                    var usedIDs = Set(merged.map(\.id))
                    for account in lifted {
                        if let existingIndex = merged.firstIndex(where: { $0.id == account.id }) {
                            let existing = merged[existingIndex]
                            let hasSameContent = existing.label == account.label
                                && existing.username == account.username
                                && existing.password == account.password
                                && existing.loginURL == account.loginURL
                                && existing.note == account.note
                            if hasSameContent {
                                if account.isDefault && !existing.isDefault {
                                    merged[existingIndex].isDefault = true
                                }
                                continue
                            }
                            var fresh = UUID().uuidString
                            while !usedIDs.insert(fresh).inserted {
                                fresh = UUID().uuidString
                            }
                            merged.append(WorkspaceAccount(
                                id: fresh,
                                label: account.label,
                                username: account.username,
                                password: account.password,
                                loginURL: account.loginURL,
                                note: account.note,
                                isDefault: account.isDefault
                            ))
                        } else {
                            usedIDs.insert(account.id)
                            merged.append(account)
                        }
                    }
                    workspaces[index].accounts = WorkspaceAccount.enforceSingleDefault(merged)
                }
            }
        }
    }

    mutating func mergeDiscovered(
        _ paths: [String],
        gitProjectPaths: Set<String> = [],
        at date: Date = Date(),
        workspaceID: String = Workspace.defaultWorkspace.id
    ) {
        for path in paths where !ignoredProjects.contains(where: {
            $0.workspaceID == workspaceID && (path == $0.path || path.hasPrefix($0.path + "/"))
        }) {
            if let index = records.firstIndex(where: { $0.path == path && $0.workspaceID == workspaceID }) {
                records[index].lastDiscoveredAt = date
                if gitProjectPaths.contains(path), records[index].boundary == .manifest {
                    records[index].boundary = .git
                }
            } else {
                records.append(ProjectRecord(
                    path: path,
                    discoveredAt: date,
                    boundary: gitProjectPaths.contains(path) ? .git : .manifest,
                    workspaceID: workspaceID
                ))
            }
        }
        records.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    mutating func addDirect(_ paths: [String], at date: Date = Date(), workspaceID: String = Workspace.defaultWorkspace.id) {
        ignoredProjects.removeAll { $0.workspaceID == workspaceID && paths.contains($0.path) }
        for path in paths {
            records.append(ProjectRecord(path: path, discoveredAt: date, boundary: .explicit, workspaceID: workspaceID))
        }
        let replacedProjectIDs = Set(records.filter { record in
            record.workspaceID == workspaceID && record.boundary == .manifest
                && paths.contains(where: { record.path.hasPrefix($0 + "/") })
        }.map(\.id))
        _ = removeRecordsPreservingRunConfigurations(replacedProjectIDs)
        records.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    mutating func clearNew(displayedProjectIDs: Set<String>) {
        for index in records.indices where displayedProjectIDs.contains(records[index].id) {
            records[index].isNew = false
        }
    }

    mutating func remove(projectID: String, at date: Date = Date()) {
        guard records.contains(where: { $0.id == projectID }) else { return }
        _ = remove(projectIDs: [projectID], at: date)
    }

    mutating func remove(projectIDs: Set<String>, at date: Date = Date()) -> ProjectRemovalSummary {
        let projects = removeRecordsPreservingRunConfigurations(projectIDs)
        let ignoredPaths = Set(ignoredProjects.filter { projectIDs.contains($0.id) }.map(\.path))
        ignoredProjects.removeAll { projectIDs.contains($0.id) }
        for project in projects where !ignoredProjects.contains(where: { $0.path == project.path && $0.workspaceID == project.workspaceID }) {
            ignoredProjects.append(IgnoredProject(
                path: project.path,
                ignoredAt: date,
                boundary: project.boundary,
                workspaceID: project.workspaceID
            ))
        }
        ignoredProjects.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return ProjectRemovalSummary(
            projectCount: projects.count,
            ignoredProjectCount: ignoredPaths.count
        )
    }

    private mutating func removeRecordsPreservingRunConfigurations(_ projectIDs: Set<String>) -> [ProjectRecord] {
        let projects = records.filter { projectIDs.contains($0.id) }
        // Preserve the directory before losing its base; keep the stale ID until explicit detachment.
        for index in runConfigurations.indices {
            guard let project = runConfigurations[index].associatedProject(in: projects) else { continue }
            runConfigurations[index].invalidateProjectAssociation(project)
        }
        records.removeAll { projectIDs.contains($0.id) }
        return projects
    }

    func moveContents(for target: WorkspaceMoveTarget, includingRelated: Bool) -> (
        project: ProjectRecord?, configurations: [ProjectRunConfiguration]
    )? {
        switch target {
        case let .project(id):
            guard let project = records.first(where: { $0.id == id }) else { return nil }
            return (project, includingRelated ? runConfigurations.filter {
                $0.associatedProject(in: [project]) != nil
            } : [])
        case let .configuration(id):
            guard let configuration = runConfigurations.first(where: { $0.id == id }) else { return nil }
            guard includingRelated, let project = configuration.associatedProject(in: records) else {
                return (nil, [configuration])
            }
            return (project, runConfigurations.filter { $0.associatedProject(in: [project]) != nil })
        }
    }

    @discardableResult
    mutating func restore(path: String, at date: Date = Date(), workspaceID: String = Workspace.defaultWorkspace.id) -> ProjectRecord {
        let boundary = ignoredProjects.first { $0.path == path && $0.workspaceID == workspaceID }?.boundary ?? .manifest
        ignoredProjects.removeAll { $0.path == path && $0.workspaceID == workspaceID }
        let restored = ProjectRecord(path: path, discoveredAt: date, boundary: boundary, workspaceID: workspaceID)
        records.append(restored)
        records.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return restored
    }
}

enum ProjectRecordStoreError: LocalizedError {
    case corrupt
    case incompatibleSchema(Int)

    var errorDescription: String? {
        switch self {
        case .corrupt: "项目记录存储损坏或无法读取"
        case let .incompatibleSchema(version): "项目记录存储版本不兼容（版本 \(version)）"
        }
    }
}

enum ProjectRunConfigurationError: LocalizedError {
    case projectNotFound
    case configurationNotFound
    case nameRequired
    case commandRequired
    case relativeDirectoryNeedsProject
    case workingDirectoryInaccessible
    case workingDirectoryMissing
    case workingDirectoryNotDirectory

    var errorDescription: String? {
        switch self {
        case .projectNotFound: "所属项目记录不存在"
        case .configurationNotFound: "运行配置不存在"
        case .nameRequired: "名称不能为空"
        case .commandRequired: "命令不能为空"
        case .relativeDirectoryNeedsProject: "项目相对工作目录需要关联项目"
        case .workingDirectoryInaccessible: "工作目录不可访问或路径无效"
        case .workingDirectoryMissing: "工作目录不存在"
        case .workingDirectoryNotDirectory: "工作目录不是目录"
        }
    }
}

struct ProjectRecordStore: Sendable {
    private struct Header: Decodable { let schemaVersion: Int }
    private struct LegacyConfigurationAccountsPresence: Decodable {
        let runConfigurations: [Entry]?

        struct Entry: Decodable {
            let hasAccountsKey: Bool
            private enum CodingKeys: String, CodingKey { case accounts }
            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                hasAccountsKey = container.contains(.accounts)
            }
        }
    }

    private let fileURL: URL

    init(fileManager: FileManager = .default) {
        let directory = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DevEnv", isDirectory: true)
        fileURL = directory.appendingPathComponent("project-records.json")
    }

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    func load() throws -> ProjectRecordDocument {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return ProjectRecordDocument() }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let header = try? decoder.decode(Header.self, from: data) else {
            throw ProjectRecordStoreError.corrupt
        }
        guard (1 ... ProjectRecordDocument.currentSchemaVersion).contains(header.schemaVersion) else {
            throw ProjectRecordStoreError.incompatibleSchema(header.schemaVersion)
        }
        let document: ProjectRecordDocument
        do {
            document = try decoder.decode(ProjectRecordDocument.self, from: data)
        } catch {
            throw ProjectRecordStoreError.corrupt
        }
        let hasLegacyConfigurationAccounts: Bool
        if header.schemaVersion == ProjectRecordDocument.currentSchemaVersion,
           let presence = try? decoder.decode(LegacyConfigurationAccountsPresence.self, from: data) {
            hasLegacyConfigurationAccounts = presence.runConfigurations?.contains(where: \.hasAccountsKey) == true
        } else {
            hasLegacyConfigurationAccounts = false
        }
        // Publish migrated identities and lifted workspace accounts only after the atomic write succeeds.
        if header.schemaVersion < ProjectRecordDocument.currentSchemaVersion || hasLegacyConfigurationAccounts {
            try save(document)
        } else {
            tightenPermissionsBestEffort(directory: fileURL.deletingLastPathComponent(), fileURL: fileURL)
        }
        return document
    }

    func save(_ document: ProjectRecordDocument) throws {
        let directory = fileURL.deletingLastPathComponent()
        try ensurePrivateDirectory(directory)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(document)
        try writePrivateFileAtomically(data, to: fileURL, in: directory)
    }

    func recreatePreservingBackup() throws -> URL? {
        let directory = fileURL.deletingLastPathComponent()
        try ensurePrivateDirectory(directory)
        var backupURL: URL?
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let backup = directory.appendingPathComponent("project-records.backup-\(UUID().uuidString).json")
            try FileManager.default.moveItem(at: fileURL, to: backup)
            tightenPermissionsBestEffort(directory: directory, fileURL: backup)
            backupURL = backup
        }
        try save(ProjectRecordDocument())
        return backupURL
    }

    private func ensurePrivateDirectory(_ directory: URL) throws {
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        tightenDirectoryPermissionBestEffort(directory)
    }

    private func tightenPermissionsBestEffort(directory: URL, fileURL: URL) {
        tightenDirectoryPermissionBestEffort(directory)
        var fileStat = stat()
        if lstat(fileURL.path, &fileStat) == 0,
           (fileStat.st_mode & S_IFMT) == S_IFREG,
           fileStat.st_uid == getuid() {
            let currentMode = fileStat.st_mode & 0o777
            let tightenedMode = currentMode & 0o600
            if tightenedMode != currentMode {
                _ = Darwin.chmod(fileURL.path, tightenedMode)
            }
        }
    }

    private func tightenDirectoryPermissionBestEffort(_ directory: URL) {
        var dirStat = stat()
        if lstat(directory.path, &dirStat) == 0,
           (dirStat.st_mode & S_IFMT) == S_IFDIR,
           dirStat.st_uid == getuid() {
            let currentMode = dirStat.st_mode & 0o777
            let tightenedMode = currentMode & 0o700
            if tightenedMode != currentMode {
                _ = Darwin.chmod(directory.path, tightenedMode)
            }
        }
    }

    private func writePrivateFileAtomically(_ data: Data, to destination: URL, in directory: URL) throws {
        let tempURL = directory.appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
        let fd = Darwin.open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var closed = false
        func cleanupOnFailure() {
            if !closed {
                Darwin.close(fd)
                closed = true
            }
            _ = Darwin.unlink(tempURL.path)
        }

        do {
            try data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var written = 0
                while written < data.count {
                    let count = Darwin.write(fd, base.advanced(by: written), data.count - written)
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    }
                    written += count
                }
            }
            guard Darwin.fchmod(fd, 0o600) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            _ = Darwin.fsync(fd)
            guard Darwin.close(fd) == 0 else {
                closed = true
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            closed = true
            guard Darwin.rename(tempURL.path, destination.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } catch {
            cleanupOnFailure()
            throw error
        }
    }
}

struct ProjectDiscoveryResult: Sendable {
    let projectPaths: [String]
    let gitProjectPaths: Set<String>
    let errors: [String]
    let wasCancelled: Bool
}

struct ProjectDiscovery: Sendable {
    private static let excludedDirectoryNames: Set<String> = [
        ".build", ".gradle", ".swiftpm", ".venv", "DerivedData", "Pods", "build", "dist",
        "node_modules", "target", "vendor", "venv",
    ]
    private static let primaryManifestNames: Set<String> = [
        "Cargo.toml", "Gemfile", "build.gradle", "build.gradle.kts", "compose.yaml", "compose.yml",
        "docker-compose.yaml", "docker-compose.yml", "go.mod", "go.work", "package.json", "pom.xml",
        "pyproject.toml", "requirements.in", "settings.gradle", "settings.gradle.kts",
    ]

    func discover(
        searchRoots: [URL],
        ignoredPaths: Set<String>,
        explicitBoundaryPaths: Set<String> = [],
        onProgress: @Sendable (String, Int) -> Void = { _, _ in },
        isCancelled: @Sendable (String, Int) -> Bool = { _, _ in false }
    ) -> ProjectDiscoveryResult {
        let ignoredPaths = Set(ignoredPaths.map { canonicalPath(URL(fileURLWithPath: $0, isDirectory: true)) })
        let explicitBoundaryPaths = Set(explicitBoundaryPaths.map {
            canonicalPath(URL(fileURLWithPath: $0, isDirectory: true))
        })
        var projectPaths: [String] = []
        var seenProjectPaths: Set<String> = []
        var gitProjectPaths: Set<String> = []
        var errors: [String] = []
        var wasCancelled = false

        func appendProject(_ path: String, boundary: ProjectRootBoundary) {
            if boundary == .git { gitProjectPaths.insert(path) }
            guard seenProjectPaths.insert(path).inserted else { return }
            projectPaths.append(path)
        }

        func processDirectory(_ directory: URL, gitRoots: inout [String]) -> Bool {
            let path = canonicalPath(directory)
            onProgress(path, projectPaths.count)
            if isCancelled(path, projectPaths.count) {
                wasCancelled = true
                return false
            }

            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
                errors.append("\(path)：目录不存在")
                return true
            }
            guard isDirectory.boolValue else {
                errors.append("\(path)：不是目录")
                return true
            }
            let gitMarker = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(".git").path
            if FileManager.default.fileExists(atPath: gitMarker) {
                gitRoots.append(path)
                appendProject(path, boundary: .git)
                return true
            }
            guard !gitRoots.contains(where: { path.hasPrefix($0 + "/") }) else { return true }
            guard !explicitBoundaryPaths.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else {
                return true
            }
            do {
                let entries = try FileManager.default.contentsOfDirectory(atPath: path)
                if entries.contains(where: isPrimaryManifest) { appendProject(path, boundary: .manifest) }
            } catch {
                errors.append("\(path)：\(error.localizedDescription)")
            }
            return true
        }

        for selectedRoot in searchRoots {
            let root = URL(fileURLWithPath: canonicalPath(selectedRoot), isDirectory: true)
            let rootPath = root.path
            if ignoredPaths.contains(where: { rootPath == $0 || rootPath.hasPrefix($0 + "/") }) { continue }
            var gitRoots: [String] = []
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: rootPath, isDirectory: &isDirectory),
               isDirectory.boolValue,
               !explicitBoundaryPaths.contains(where: { rootPath == $0 || rootPath.hasPrefix($0 + "/") }),
               let containingGitRoot = nearestContainingGitRoot(for: root) {
                if containingGitRoot != rootPath {
                    if isCancelled(rootPath, projectPaths.count) {
                        wasCancelled = true
                        break
                    }
                    gitRoots.append(containingGitRoot)
                    appendProject(containingGitRoot, boundary: .git)
                }
            }
            if wasCancelled { break }
            guard processDirectory(root, gitRoots: &gitRoots) else { break }
            let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) { url, error in
                errors.append("\(url.path)：\(error.localizedDescription)")
                return true
            }
            if let enumerator {
                while let url = enumerator.nextObject() as? URL {
                    guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                          values.isDirectory == true else { continue }
                    if values.isSymbolicLink == true
                        || Self.excludedDirectoryNames.contains(url.lastPathComponent) {
                        enumerator.skipDescendants()
                        continue
                    }
                    let path = canonicalPath(url)
                    if ignoredPaths.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                        enumerator.skipDescendants()
                        continue
                    }
                    guard processDirectory(url, gitRoots: &gitRoots) else { break }
                }
            }
            if wasCancelled { break }
        }

        return ProjectDiscoveryResult(
            projectPaths: projectPaths,
            gitProjectPaths: gitProjectPaths,
            errors: errors,
            wasCancelled: wasCancelled
        )
    }

    func directProjectPaths(_ urls: [URL]) -> [String] {
        Array(Set(urls.map(canonicalPath))).sorted()
    }

    func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
    }

    func availability(of path: String) -> ProjectAvailability {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return .unavailable("项目根目录不存在")
        }
        guard isDirectory.boolValue else { return .unavailable("项目根路径不是目录") }
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: path)
            return .available
        } catch {
            return .unavailable("项目根目录不可读")
        }
    }

    func isGitRepository(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return false
        }
        return nearestContainingGitRoot(for: URL(fileURLWithPath: path, isDirectory: true)) != nil
    }

    func currentGitBranch(_ path: String) -> String? {
        guard let root = nearestContainingGitRoot(for: URL(fileURLWithPath: path, isDirectory: true)) else {
            return nil
        }
        let marker = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: marker.path, isDirectory: &isDirectory)
        let gitDirectory: URL
        if isDirectory.boolValue {
            gitDirectory = marker
        } else {
            guard let contents = try? String(contentsOf: marker, encoding: .utf8),
                  contents.hasPrefix("gitdir: ") else { return nil }
            let path = contents.dropFirst("gitdir: ".count).trimmingCharacters(in: .whitespacesAndNewlines)
            gitDirectory = URL(fileURLWithPath: path, relativeTo: marker.deletingLastPathComponent())
                .standardizedFileURL
        }
        guard let head = try? String(contentsOf: gitDirectory.appendingPathComponent("HEAD"), encoding: .utf8),
              head.hasPrefix("ref: refs/heads/") else { return nil }
        return head.dropFirst("ref: refs/heads/".count).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isPrimaryManifest(_ name: String) -> Bool {
        Self.primaryManifestNames.contains(name)
            || name.hasSuffix(".gemspec")
            || name.hasSuffix(".rockspec")
    }

    private func nearestContainingGitRoot(for url: URL) -> String? {
        var candidate = url
        while true {
            if FileManager.default.fileExists(atPath: candidate.appendingPathComponent(".git").path) {
                return canonicalPath(candidate)
            }
            let parent = candidate.deletingLastPathComponent()
            guard parent.path != candidate.path else { return nil }
            candidate = parent
        }
    }
}

struct ProjectScanProgress: Equatable, Sendable {
    let currentPath: String
    let discoveredCount: Int
}

@MainActor
final class ProjectsViewModel: ObservableObject {
    @Published private(set) var document: ProjectRecordDocument
    @Published private(set) var scanProgress: ProjectScanProgress?
    @Published private(set) var resultMessage: String?
    @Published private(set) var operationError: String?
    @Published private(set) var storageError: String?
    @Published private(set) var analyses: [String: ProjectRequirementsAnalysis] = [:]
    @Published private(set) var suggestionStore: [String: [ProjectRunSuggestion]] = [:]
    @Published private(set) var projectNotices: [String: [ProjectNotice]] = [:]
    @Published private(set) var staleProjectIDs: Set<String> = []
    @Published private(set) var refreshingProjectIDs: Set<String> = []

    var records: [ProjectRecord] {
        document.records.sorted { lhs, rhs in
            if lhs.isNew != rhs.isNew { return lhs.isNew }
            let lhsUnavailable = if case .unavailable = lhs.availability { true } else { false }
            let rhsUnavailable = if case .unavailable = rhs.availability { true } else { false }
            if lhsUnavailable != rhsUnavailable { return !lhsUnavailable }
            let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
            return titleOrder == .orderedSame
                ? lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
                : titleOrder == .orderedAscending
        }
    }
    var workspaceRecords: [ProjectRecord] { records.filter { $0.workspaceID == document.selectedWorkspaceID } }
    var ignoredProjects: [IgnoredProject] { document.ignoredProjects.filter { $0.workspaceID == document.selectedWorkspaceID } }
    var isScanning: Bool { scanTask != nil }
    var isRefreshingProjects: Bool { refreshTask != nil }
    var mutationsArePaused: Bool { storageError != nil }

    var currentWorkspace: Workspace {
        document.workspaces.first { $0.id == document.selectedWorkspaceID } ?? Workspace(id: "", name: "无工作区")
    }

    @discardableResult
    func createWorkspace(name: String, select: Bool = true) -> Workspace? {
        guard !mutationsArePaused else { return nil }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            operationError = "工作区名称不能为空"
            return nil
        }
        let workspace = Workspace(id: UUID().uuidString, name: name)
        guard applyDocumentChange({
            $0.workspaces.append(workspace)
            if select {
                $0.selectedWorkspaceID = workspace.id
            }
        }) else { return nil }
        return workspace
    }

    @discardableResult
    func renameWorkspace(_ id: String, name: String) -> Bool {
        guard !mutationsArePaused,
              let index = document.workspaces.firstIndex(where: { $0.id == id }) else { return false }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            operationError = "工作区名称不能为空"
            return false
        }
        return applyDocumentChange { $0.workspaces[index].name = name }
    }

    @discardableResult
    func selectWorkspace(_ id: String) -> Bool {
        guard !mutationsArePaused, document.workspaces.contains(where: { $0.id == id }) else { return false }
        guard id != document.selectedWorkspaceID else { return true }
        return applyDocumentChange { $0.selectedWorkspaceID = id }
    }

    var currentWorkspaceAccounts: [WorkspaceAccount] {
        currentWorkspace.accounts
    }

    func workspaceAccounts(workspaceID: String) -> [WorkspaceAccount] {
        document.workspaces.first(where: { $0.id == workspaceID })?.accounts ?? []
    }

    @discardableResult
    func updateWorkspaceAccounts(_ workspaceID: String, accounts: [WorkspaceAccount]) -> Bool {
        guard !mutationsArePaused else { return false }
        do {
            guard let index = document.workspaces.firstIndex(where: { $0.id == workspaceID }) else {
                throw WorkspaceAccountError.workspaceNotFound
            }
            let normalized = try WorkspaceAccount.normalizeList(accounts)
            guard applyDocumentChange({ $0.workspaces[index].accounts = normalized }) else { return false }
            return true
        } catch {
            operationError = "关联账号保存失败：\(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func upsertWorkspaceAccount(_ account: WorkspaceAccount, in workspaceID: String) -> WorkspaceAccount? {
        guard !mutationsArePaused else { return nil }
        guard let workspace = document.workspaces.first(where: { $0.id == workspaceID }) else {
            operationError = "关联账号保存失败：\(WorkspaceAccountError.workspaceNotFound.localizedDescription)"
            return nil
        }
        var updated = workspace.accounts
        if account.isDefault {
            for index in updated.indices {
                updated[index].isDefault = false
            }
        }
        if let existingIndex = updated.firstIndex(where: { $0.id == account.id }) {
            updated[existingIndex] = account
        } else {
            updated.append(account)
        }
        guard updateWorkspaceAccounts(workspaceID, accounts: updated) else { return nil }
        return document.workspaces.first(where: { $0.id == workspaceID })?.accounts.first(where: { $0.id == account.id })
            ?? document.workspaces.first(where: { $0.id == workspaceID })?.accounts.last
    }

    @discardableResult
    func setDefaultWorkspaceAccount(id accountID: String, in workspaceID: String) -> Bool {
        guard !mutationsArePaused,
              let workspace = document.workspaces.first(where: { $0.id == workspaceID }),
              workspace.accounts.contains(where: { $0.id == accountID }) else { return false }
        let updated = workspace.accounts.map { account in
            var copy = account
            copy.isDefault = (copy.id == accountID)
            return copy
        }
        return updateWorkspaceAccounts(workspaceID, accounts: updated)
    }

    @discardableResult
    func deleteWorkspaceAccount(id accountID: String, in workspaceID: String) -> Bool {
        guard !mutationsArePaused,
              let workspace = document.workspaces.first(where: { $0.id == workspaceID }),
              workspace.accounts.contains(where: { $0.id == accountID }) else { return false }
        let updated = workspace.accounts.filter { $0.id != accountID }
        return updateWorkspaceAccounts(workspaceID, accounts: updated)
    }

    private let store: ProjectRecordStore
    private let discovery: ProjectDiscovery
    private var scanTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var refreshGeneration = UUID()
    private var displayedNewProjectIDs: Set<String> = []
    private var machineSnapshot: MachineSnapshot?

    init(store: ProjectRecordStore = ProjectRecordStore(), discovery: ProjectDiscovery = ProjectDiscovery()) {
        self.store = store
        self.discovery = discovery
        do {
            document = try store.load()
        } catch {
            document = ProjectRecordDocument()
            storageError = error.localizedDescription
        }
    }

    func enterProjects() {
        displayedNewProjectIDs.removeAll()
        refreshProjects()
    }

    func leaveProjects() {
        document.clearNew(displayedProjectIDs: displayedNewProjectIDs)
        displayedNewProjectIDs.removeAll()
        persist()
    }

    func markDisplayed(_ projectID: String) {
        if document.records.first(where: { $0.id == projectID })?.isNew == true {
            displayedNewProjectIDs.insert(projectID)
        }
    }

    func records(matching searchText: String, summary: ProjectRequirementsSummary? = nil) -> [ProjectRecord] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return workspaceRecords.filter {
            (summary == nil || self.summary(for: $0) == summary)
                && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
                    || $0.path.localizedCaseInsensitiveContains(query))
        }
    }

    func summary(for project: ProjectRecord) -> ProjectRequirementsSummary? {
        if case .unavailable = project.availability { return .unavailable }
        return analyses[project.id]?.summary
    }

    func runConfigurations(projectID: String? = nil, workspaceID: String? = nil) -> [ProjectRunConfiguration] {
        document.runConfigurations
            .filter { (projectID == nil || $0.associatedProject(in: records)?.id == projectID)
                && (workspaceID == nil || $0.workspaceID == workspaceID) }
            .sorted { lhs, rhs in
                let projectOrder = (lhs.projectID ?? "").localizedStandardCompare(rhs.projectID ?? "")
                if projectOrder != .orderedSame { return projectOrder == .orderedAscending }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    func runSuggestions(projectID: String? = nil, workspaceID: String? = nil) -> [ProjectRunSuggestion] {
        let savedSources: Set<String> = Set(document.runConfigurations.compactMap { configuration in
            guard projectID == nil || configuration.sourceProjectID == projectID else { return nil }
            guard let sourceProjectID = configuration.sourceProjectID else { return nil }
            return configuration.sourceIdentity.map { "\(sourceProjectID):\($0)" }
        })
        let values = (projectID.map { suggestionStore[$0] ?? [] } ?? suggestionStore.values.flatMap { $0 })
            .filter { !savedSources.contains($0.id) }
            .filter { suggestion in
                workspaceID == nil || document.records.contains { $0.id == suggestion.projectID && $0.workspaceID == workspaceID }
            }
        return values.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    func isSuggestionSourceAvailable(_ configuration: ProjectRunConfiguration) -> Bool {
        guard let sourceIdentity = configuration.sourceIdentity else { return true }
        guard let projectID = configuration.sourceProjectID else { return false }
        return suggestionStore[projectID]?.contains { $0.sourceIdentity == sourceIdentity } == true
    }

    @discardableResult
    func adoptSuggestion(_ suggestion: ProjectRunSuggestion) -> ProjectRunConfiguration? {
        guard !document.runConfigurations.contains(where: {
            $0.sourceProjectID == suggestion.projectID && $0.sourceIdentity == suggestion.sourceIdentity
        }) else { return nil }
        return createRunConfiguration(
            projectID: suggestion.projectID,
            name: suggestion.name,
            command: suggestion.command,
            workingDirectory: suggestion.workingDirectory,
            sourceIdentity: suggestion.sourceIdentity
        )
    }

    @discardableResult
    func createRunConfiguration(
        projectID: String? = nil,
        workspaceID: String? = nil,
        name: String,
        command: String,
        workingDirectory: String,
        webURL: String? = nil,
        autoOpenWeb: Bool = false,
        autoOpenWebDelaySeconds: Int = 2,
        sourceIdentity: String? = nil,
        sourceProjectID: String? = nil
    ) -> ProjectRunConfiguration? {
        let targetWorkspaceID = workspaceID ?? document.selectedWorkspaceID
        guard !mutationsArePaused,
              document.workspaces.contains(where: { $0.id == targetWorkspaceID }),
              (projectID == nil || document.records.contains(where: { $0.id == projectID && $0.workspaceID == targetWorkspaceID })) else {
            return nil
        }
        do {
            let input = try normalizedRunConfigurationInput(
                projectID: projectID,
                name: name,
                command: command,
                workingDirectory: workingDirectory,
                webURL: webURL,
                autoOpenWeb: autoOpenWeb,
                autoOpenWebDelaySeconds: autoOpenWebDelaySeconds,
                workspaceID: targetWorkspaceID
            )
            let sourceIdentity = sourceIdentity?.trimmingCharacters(in: .whitespacesAndNewlines)
            let configuration = ProjectRunConfiguration(
                projectID: projectID,
                name: input.name,
                command: input.command,
                workingDirectory: input.workingDirectory,
                webURL: input.webURL,
                autoOpenWeb: input.autoOpenWeb,
                autoOpenWebDelaySeconds: input.autoOpenWebDelaySeconds,
                sourceIdentity: sourceIdentity?.isEmpty == false ? sourceIdentity : nil,
                sourceProjectID: sourceIdentity?.isEmpty == false ? (sourceProjectID ?? projectID) : nil,
                workspaceID: targetWorkspaceID
            )
            guard applyDocumentChange({ $0.runConfigurations.append(configuration) }) else { return nil }
            resultMessage = "已创建运行配置“\(configuration.name)”"
            return configuration
        } catch {
            operationError = "运行配置保存失败：\(error.localizedDescription)"
            return nil
        }
    }

    @discardableResult
    func updateRunConfiguration(
        _ configuration: ProjectRunConfiguration,
        name: String,
        command: String,
        workingDirectory: String,
        webURL: String? = nil,
        autoOpenWeb: Bool = false,
        autoOpenWebDelaySeconds: Int = 2,
        rememberCommand: Bool = true,
        reassociateProject: Bool = false
    ) -> Bool {
        guard !mutationsArePaused else { return false }
        do {
            guard let index = document.runConfigurations.firstIndex(where: { $0.id == configuration.id }) else {
                throw ProjectRunConfigurationError.configurationNotFound
            }
            let existing = document.runConfigurations[index]
            var directory = workingDirectory
            if let projectID = existing.projectID, configuration.projectID == nil,
               directory == existing.workingDirectory,
               !NSString(string: directory).isAbsolutePath,
               let projectPath = existing.deletedProjectPath ?? document.records.first(where: { $0.id == projectID })?.path {
                directory = try ProjectRunWorkingDirectory.location(
                    projectRoot: projectPath, workingDirectory: directory
                ).path
            }
            let input = try normalizedRunConfigurationInput(
                projectID: configuration.projectID,
                name: name,
                command: command,
                workingDirectory: directory,
                webURL: webURL,
                autoOpenWeb: autoOpenWeb,
                autoOpenWebDelaySeconds: autoOpenWebDelaySeconds,
                workspaceID: existing.workspaceID,
                existingProjectID: !reassociateProject && existing.associatedProject(in: records) == nil ? existing.projectID : nil
            )
            var updated = existing
            updated.projectID = configuration.projectID
            updated.name = input.name
            updated.command = rememberCommand ? input.command : existing.command
            updated.workingDirectory = input.workingDirectory
            updated.webURL = input.webURL
            updated.autoOpenWeb = input.autoOpenWeb
            updated.autoOpenWebDelaySeconds = input.autoOpenWebDelaySeconds
            if updated.projectID != existing.projectID || reassociateProject {
                updated.deletedProjectTitle = nil
                updated.deletedProjectPath = nil
            }
            guard applyDocumentChange({ $0.runConfigurations[index] = updated }) else { return false }
            resultMessage = "已更新运行配置“\(updated.name)”"
            return true
        } catch {
            operationError = "运行配置保存失败：\(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func setRunConfigurationEnabled(_ configuration: ProjectRunConfiguration, isEnabled: Bool) -> Bool {
        guard !mutationsArePaused,
              let index = document.runConfigurations.firstIndex(where: { $0.id == configuration.id }) else {
            return false
        }
        guard document.runConfigurations[index].isEnabled != isEnabled else { return true }
        guard applyDocumentChange({ $0.runConfigurations[index].isEnabled = isEnabled }) else { return false }
        resultMessage = "已\(isEnabled ? "启用" : "禁用")运行配置“\(configuration.name)”"
        return true
    }

    @discardableResult
    func setRunConfigurationsEnabled(ids: Set<String>, isEnabled: Bool, skippedLiveCount: Int = 0) -> Int? {
        guard !mutationsArePaused else { return nil }
        guard !ids.isEmpty else {
            if skippedLiveCount > 0 {
                resultMessage = "已跳过 \(skippedLiveCount) 个活动会话，未变更配置状态"
            }
            return 0
        }
        let targetIndices = document.runConfigurations.indices.filter {
            ids.contains(document.runConfigurations[$0].id) && document.runConfigurations[$0].isEnabled != isEnabled
        }
        guard !targetIndices.isEmpty else {
            if skippedLiveCount > 0 {
                resultMessage = "已跳过 \(skippedLiveCount) 个活动会话，其余配置已是目标状态"
            }
            return 0
        }
        guard applyDocumentChange({ document in
            for index in targetIndices {
                document.runConfigurations[index].isEnabled = isEnabled
            }
        }) else { return nil }
        let action = isEnabled ? "启用" : "禁用"
        if skippedLiveCount > 0 {
            resultMessage = "已\(action) \(targetIndices.count) 个运行配置（已跳过 \(skippedLiveCount) 个活动会话）"
        } else {
            resultMessage = "已\(action) \(targetIndices.count) 个运行配置"
        }
        return targetIndices.count
    }

    @discardableResult
    func move(_ target: WorkspaceMoveTarget, to workspaceID: String, includingRelated: Bool) -> Bool {
        guard !mutationsArePaused, !isScanning,
              document.workspaces.contains(where: { $0.id == workspaceID }),
              let contents = document.moveContents(for: target, includingRelated: includingRelated),
              let sourceID = contents.project?.workspaceID ?? contents.configurations.first?.workspaceID,
              sourceID != workspaceID else { return false }
        let configurationIDs = Set(contents.configurations.map(\.id))
        guard applyDocumentChange({ document in
            for index in document.runConfigurations.indices {
                let movesConfiguration = configurationIDs.contains(document.runConfigurations[index].id)
                if let project = document.runConfigurations[index].associatedProject(in: document.records),
                   (project.id == contents.project?.id) != movesConfiguration {
                    document.runConfigurations[index].invalidateProjectAssociation(project)
                }
                if movesConfiguration { document.runConfigurations[index].workspaceID = workspaceID }
            }
            if let project = contents.project,
               let index = document.records.firstIndex(where: { $0.id == project.id }) {
                document.records[index].workspaceID = workspaceID
                if !document.ignoredProjects.contains(where: { $0.path == project.path && $0.workspaceID == sourceID }) {
                    document.ignoredProjects.append(IgnoredProject(
                        path: project.path, ignoredAt: Date(), boundary: project.boundary, workspaceID: sourceID
                    ))
                }
                document.ignoredProjects.removeAll { $0.path == project.path && $0.workspaceID == workspaceID }
            }
        }) else { return false }
        if contents.project != nil { refreshProjects() }
        resultMessage = "已移动到目标工作区，当前运行保持不变。"
        return true
    }

    @discardableResult
    func deleteSavedContent(configurationIDs: Set<String>, workspaceID: String?) -> Bool {
        guard !mutationsArePaused, !isScanning else { return false }
        if let workspaceID {
            guard document.workspaces.contains(where: { $0.id == workspaceID }),
                  Set(document.runConfigurations.filter { $0.workspaceID == workspaceID }.map(\.id)) == configurationIDs else { return false }
        }
        let projectIDs = Set(records.filter { $0.workspaceID == workspaceID }.map(\.id))
        guard applyDocumentChange({ document in
            document.runConfigurations.removeAll { configurationIDs.contains($0.id) }
            if let workspaceID {
                document.records.removeAll { $0.workspaceID == workspaceID }
                document.ignoredProjects.removeAll { $0.workspaceID == workspaceID }
                document.workspaces.removeAll { $0.id == workspaceID }
                if document.selectedWorkspaceID == workspaceID {
                    document.selectedWorkspaceID = document.workspaces.first?.id ?? ""
                }
            }
        }) else { return false }
        for id in projectIDs {
            displayedNewProjectIDs.remove(id)
            analyses.removeValue(forKey: id)
            suggestionStore.removeValue(forKey: id)
            projectNotices.removeValue(forKey: id)
            staleProjectIDs.remove(id)
            refreshingProjectIDs.remove(id)
        }
        resultMessage = "已删除保存内容，未修改磁盘项目目录。"
        return true
    }

    func addDirect(_ urls: [URL]) {
        guard !mutationsArePaused, !isScanning, !document.workspaces.isEmpty else { return }
        let paths = discovery.directProjectPaths(urls)
        guard applyDocumentChange({ $0.addDirect(paths, workspaceID: $0.selectedWorkspaceID) }) else { return }
        refreshProjects()
        resultMessage = "已添加 \(paths.count) 个项目"
    }

    @discardableResult
    func addProject(
        path: String,
        workspaceID: String,
        title: String? = nil,
        environmentInjectionCommand: String? = nil
    ) -> ProjectRecord? {
        guard !mutationsArePaused,
              document.workspaces.contains(where: { $0.id == workspaceID }) else { return nil }
        let canonical = discovery.canonicalPath(URL(fileURLWithPath: path, isDirectory: true))
        let availability = discovery.availability(of: canonical)
        if case let .unavailable(reason) = availability {
            operationError = reason
            return nil
        }
        let normalizedInjection = environmentInjectionCommand?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let normalizedInjection, normalizedInjection.contains("\0") {
            operationError = "环境变量注入命令包含无效字符"
            return nil
        }
        var record = ProjectRecord(
            path: canonical,
            discoveredAt: Date(),
            isNew: false,
            boundary: .explicit,
            workspaceID: workspaceID,
            environmentInjectionCommand: normalizedInjection?.isEmpty == false ? normalizedInjection : nil
        )
        if let customTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines), !customTitle.isEmpty {
            record.title = customTitle
        }
        record.availability = availability
        guard applyDocumentChange({ doc in
            doc.ignoredProjects.removeAll { $0.workspaceID == workspaceID && $0.path == canonical }
            doc.records.append(record)
            doc.records.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }) else { return nil }
        refreshProjects()
        resultMessage = "已添加项目“\(record.title)”"
        return record
    }

    @discardableResult
    func renameProject(_ projectID: String, title: String) -> Bool {
        guard !mutationsArePaused,
              let index = document.records.firstIndex(where: { $0.id == projectID }) else { return false }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            operationError = "项目名称不能为空"
            return false
        }
        guard applyDocumentChange({ $0.records[index].title = title }) else { return false }
        resultMessage = "已重命名项目为“\(title)”"
        return true
    }

    /// Set or clear the project-wide environment injection command.
    ///
    /// Blank input clears the setting. The command is stored trimmed; a `NUL`
    /// byte is rejected because it cannot be written to a shell script.
    @discardableResult
    func updateProjectEnvironmentInjection(_ projectID: String, command: String?) -> Bool {
        guard !mutationsArePaused,
              let index = document.records.firstIndex(where: { $0.id == projectID }) else { return false }
        let normalized = command?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = normalized?.isEmpty == false ? normalized : nil
        if let value, value.contains("\0") {
            operationError = "环境变量注入命令包含无效字符"
            return false
        }
        let title = document.records[index].title
        guard applyDocumentChange({ $0.records[index].environmentInjectionCommand = value }) else { return false }
        resultMessage = value == nil
            ? "已清除项目“\(title)”的环境变量注入"
            : "已更新项目“\(title)”的环境变量注入"
        return true
    }

    func scan(_ urls: [URL]) {
        guard !mutationsArePaused, !isScanning, !document.workspaces.isEmpty else { return }
        cancelProjectRefresh()
        operationError = nil
        resultMessage = nil
        scanProgress = ProjectScanProgress(currentPath: urls.first?.path ?? "", discoveredCount: 0)
        let workspaceID = document.selectedWorkspaceID
        let ignoredPaths = Set(ignoredProjects.map(\.path))
        let explicitBoundaryPaths = Set(workspaceRecords.filter { $0.boundary == .explicit }.map(\.path))
        let discovery = discovery
        let model = self
        scanTask = Task.detached(priority: .userInitiated) {
            let result = discovery.discover(
                searchRoots: urls,
                ignoredPaths: ignoredPaths,
                explicitBoundaryPaths: explicitBoundaryPaths,
                onProgress: { path, count in
                    Task { @MainActor in
                        model.scanProgress = ProjectScanProgress(currentPath: path, discoveredCount: count)
                    }
                },
                isCancelled: { _, _ in Task.isCancelled }
            )
            await model.finishScan(result, workspaceID: workspaceID)
        }
    }

    func cancelScan() {
        scanTask?.cancel()
    }

    func refreshRequirements(machineSnapshot: MachineSnapshot?) {
        self.machineSnapshot = machineSnapshot
        let scanner = ProjectRequirementsScanner()
        analyses = analyses.mapValues {
            scanner.recalculate($0, machineSnapshot: machineSnapshot)
        }
        let suggestionScanner = ProjectRunSuggestionScanner()
        for project in document.records {
            guard let analysis = analyses[project.id] else { continue }
            suggestionStore[project.id] = suggestionScanner.scan(project: project, analysis: analysis)
        }
    }

    func refreshProjects() {
        guard !isScanning else { return }
        cancelProjectRefresh()
        let workspaceProjects = Dictionary(grouping: document.records, by: \.workspaceID)
        let ignoredProjects = document.ignoredProjects
        guard !workspaceProjects.isEmpty else { return }
        let generation = UUID()
        refreshGeneration = generation
        refreshingProjectIDs = Set(document.records.map(\.id))
        let discovery = discovery
        let scanner = ProjectRequirementsScanner()
        let model = self
        refreshTask = Task.detached(priority: .utility) {
            for workspaceID in workspaceProjects.keys.sorted() {
                let paths = Array(Set((workspaceProjects[workspaceID] ?? []).map(\.path))).sorted()
                let projectBoundaryPaths = Set(paths + ignoredProjects.filter { $0.workspaceID == workspaceID }.map(\.path))
                for path in paths {
                    guard !Task.isCancelled else {
                        await model.finishProjectRefresh(generation: generation, cancelled: true)
                        return
                    }
                    let availability = discovery.availability(of: path)
                    let analysis: ProjectRequirementsAnalysis? = if availability == .available {
                        scanner.scan(
                            projectRoot: URL(fileURLWithPath: path, isDirectory: true),
                            excludingProjectPaths: projectBoundaryPaths
                        )
                    } else {
                        nil
                    }
                    await model.applyProjectRefresh(
                        path: path,
                        workspaceID: workspaceID,
                        availability: availability,
                        analysis: analysis,
                        generation: generation
                    )
                }
            }
            await model.finishProjectRefresh(generation: generation, cancelled: false)
        }
    }

    func remove(_ project: ProjectRecord) {
        _ = remove(projectIDs: Set([project.id]))
    }

    @discardableResult
    func remove(
        projectIDs: Set<String>
    ) -> ProjectRemovalSummary? {
        guard !mutationsArePaused, !isScanning else { return nil }
        let previousDocument = document
        let summary = document.remove(projectIDs: projectIDs)
        guard summary.totalCount > 0 else { return summary }
        guard persist() else {
            document = previousDocument
            return nil
        }
        for projectID in projectIDs {
            displayedNewProjectIDs.remove(projectID)
            analyses.removeValue(forKey: projectID)
            suggestionStore.removeValue(forKey: projectID)
            projectNotices.removeValue(forKey: projectID)
            staleProjectIDs.remove(projectID)
            refreshingProjectIDs.remove(projectID)
        }
        return summary
    }

    func removalSummary(for projectIDs: Set<String>) -> ProjectRemovalSummary {
        ProjectRemovalSummary(
            projectCount: document.records.filter { projectIDs.contains($0.id) }.count,
            ignoredProjectCount: document.ignoredProjects.filter { projectIDs.contains($0.id) }.count
        )
    }

    @discardableResult
    func restore(_ ignoredProject: IgnoredProject) -> ProjectRecord? {
        guard !mutationsArePaused, !isScanning,
              ignoredProjects.contains(where: { $0.id == ignoredProject.id }) else { return nil }
        var restored: ProjectRecord?
        guard applyDocumentChange({ restored = $0.restore(path: ignoredProject.path, workspaceID: ignoredProject.workspaceID) }) else { return nil }
        refreshProjects()
        return restored
    }

    func recreateStore() {
        do {
            let backupURL = try store.recreatePreservingBackup()
            document = ProjectRecordDocument()
            analyses = [:]
            suggestionStore = [:]
            projectNotices = [:]
            staleProjectIDs = []
            refreshingProjectIDs = []
            storageError = nil
            operationError = nil
            resultMessage = backupURL.map { "已重新创建存储，原文件备份于 \($0.path)" } ?? "已创建新的项目记录存储"
        } catch {
            operationError = "存储重新创建失败：\(error.localizedDescription)"
        }
    }

    private func applyProjectRefresh(
        path: String,
        workspaceID: String,
        availability: ProjectAvailability,
        analysis: ProjectRequirementsAnalysis?,
        generation: UUID
    ) {
        guard generation == refreshGeneration else { return }
        for index in document.records.indices where document.records[index].path == path
            && document.records[index].workspaceID == workspaceID {
            applyProjectRefresh(index: index, availability: availability, analysis: analysis)
        }
    }

    private func applyProjectRefresh(
        index: Int,
        availability: ProjectAvailability,
        analysis: ProjectRequirementsAnalysis?
    ) {
        let project = document.records[index]
        let projectID = project.id
        document.records[index].availability = availability
        if let analysis {
            if analysis.notices.isEmpty {
                analyses[projectID] = ProjectRequirementsScanner().recalculate(
                    analysis,
                    machineSnapshot: machineSnapshot
                )
                projectNotices.removeValue(forKey: projectID)
                staleProjectIDs.remove(projectID)
            } else {
                projectNotices[projectID] = analysis.notices
                if analyses[projectID] == nil {
                    analyses[projectID] = ProjectRequirementsScanner().recalculate(
                        analysis,
                        machineSnapshot: machineSnapshot
                    )
                }
                staleProjectIDs.insert(projectID)
            }
            suggestionStore[projectID] = ProjectRunSuggestionScanner().scan(project: project, analysis: analysis)
        } else if analyses[projectID] != nil {
            staleProjectIDs.insert(projectID)
            suggestionStore.removeValue(forKey: projectID)
        } else {
            suggestionStore[projectID] = []
        }
        refreshingProjectIDs.remove(projectID)
    }

    private func finishProjectRefresh(generation: UUID, cancelled: Bool) {
        guard generation == refreshGeneration else { return }
        if cancelled {
            staleProjectIDs.formUnion(refreshingProjectIDs.filter { analyses[$0] != nil })
        }
        refreshingProjectIDs.removeAll()
        refreshTask = nil
    }

    private func cancelProjectRefresh() {
        refreshGeneration = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        staleProjectIDs.formUnion(refreshingProjectIDs.filter { analyses[$0] != nil })
        refreshingProjectIDs.removeAll()
    }

    private func finishScan(_ result: ProjectDiscoveryResult, workspaceID: String) {
        let saved = applyDocumentChange {
            $0.mergeDiscovered(result.projectPaths, gitProjectPaths: result.gitProjectPaths, workspaceID: workspaceID)
        }
        scanProgress = nil
        scanTask = nil
        refreshProjects()
        guard saved else { return }
        if !result.errors.isEmpty {
            operationError = result.errors.joined(separator: "\n")
        }
        resultMessage = result.wasCancelled
            ? "扫描已取消，保留已发现的 \(result.projectPaths.count) 个项目"
            : "扫描完成，发现 \(result.projectPaths.count) 个项目"
    }

    private func normalizedRunConfigurationInput(
        projectID: String?,
        name: String,
        command: String,
        workingDirectory: String,
        webURL: String? = nil,
        autoOpenWeb: Bool = false,
        autoOpenWebDelaySeconds: Int = 2,
        workspaceID: String? = nil,
        existingProjectID: String? = nil
    ) throws -> (name: String, command: String, workingDirectory: String, webURL: String?, autoOpenWeb: Bool, autoOpenWebDelaySeconds: Int) {
        if let projectID, projectID != existingProjectID {
            guard document.records.contains(where: {
                $0.id == projectID && $0.workspaceID == (workspaceID ?? document.selectedWorkspaceID)
            }) else {
                throw ProjectRunConfigurationError.projectNotFound
            }
        }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ProjectRunConfigurationError.nameRequired }
        guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !command.contains("\0") else {
            throw ProjectRunConfigurationError.commandRequired
        }
        let path = try ProjectRunWorkingDirectory.normalize(path: workingDirectory)
        guard path.isEmpty || NSString(string: path).isAbsolutePath || projectID != nil else {
            throw ProjectRunConfigurationError.relativeDirectoryNeedsProject
        }
        let webURL = webURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (
            name,
            command,
            path,
            webURL?.isEmpty == false ? webURL : nil,
            autoOpenWeb,
            min(max(autoOpenWebDelaySeconds, 0), 60)
        )
    }

    private func applyDocumentChange(
        _ change: (inout ProjectRecordDocument) -> Void
    ) -> Bool {
        operationError = nil
        let previousDocument = document
        change(&document)
        guard persist() else {
            document = previousDocument
            return false
        }
        return true
    }

    @discardableResult
    private func persist() -> Bool {
        guard !mutationsArePaused else { return false }
        do {
            try store.save(document)
            return true
        } catch {
            operationError = "项目记录保存失败：\(error.localizedDescription)"
            return false
        }
    }
}
