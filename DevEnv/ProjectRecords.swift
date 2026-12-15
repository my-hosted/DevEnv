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

struct ProjectRunCommandSuggestion: Equatable, Hashable, Sendable, Identifiable {
    let label: String
    let command: String
    let workingDirectory: String

    var id: String { "\(workingDirectory)|\(command)" }
}

struct ProjectSubprojectSummary: Equatable, Hashable, Sendable, Identifiable {
    let relativePath: String
    let runtimeID: String?
    let displayLabel: String

    var id: String { relativePath }
}

enum ProjectTopology: String, Equatable, Sendable {
    case single
    case monorepo
    case multiDirectory

    var badgeTitle: String? {
        switch self {
        case .single: nil
        case .monorepo: "Monorepo"
        case .multiDirectory: "复合项目"
        }
    }
}

/// 轻量项目指纹（纯内存异步派生，零子进程、不写入持久化 schema）。
struct ProjectProfile: Equatable, Sendable {
    let primaryRuntimeID: String?
    let runtimeDisplayName: String?
    let secondaryRuntimeIDs: [String]
    let packageManager: String?
    let frameworks: [String]
    let topology: ProjectTopology
    let subprojects: [ProjectSubprojectSummary]
    let suggestedCommands: [ProjectRunCommandSuggestion]

    static let empty = ProjectProfile(
        primaryRuntimeID: nil,
        runtimeDisplayName: nil,
        secondaryRuntimeIDs: [],
        packageManager: nil,
        frameworks: [],
        topology: .single,
        subprojects: [],
        suggestedCommands: []
    )

    var isEmpty: Bool {
        primaryRuntimeID == nil && frameworks.isEmpty && packageManager == nil && subprojects.isEmpty && topology == .single
    }

    /// 列表行展示用的 1~2 个精简技术栈标签（如 ["Vite", "Bun"]、["Flask", "uv"]、["Monorepo", "pnpm"]）。
    var compactTags: [String] {
        var tags: [String] = []
        if let topologyBadge = topology.badgeTitle {
            tags.append(topologyBadge)
        }
        for framework in frameworks where !tags.contains(framework) {
            tags.append(framework)
            if tags.count >= 2 { break }
        }
        if tags.count < 2, let packageManager, !tags.contains(packageManager) {
            tags.append(packageManager)
        }
        if tags.isEmpty, let runtimeDisplayName {
            tags.append(runtimeDisplayName)
        }
        return Array(tags.prefix(2))
    }

    /// 供项目列表搜索匹配的关键词集合。
    var searchableTokens: [String] {
        var tokens: [String] = []
        if let primaryRuntimeID { tokens.append(primaryRuntimeID) }
        if let runtimeDisplayName { tokens.append(runtimeDisplayName) }
        tokens.append(contentsOf: secondaryRuntimeIDs)
        if let packageManager { tokens.append(packageManager) }
        tokens.append(contentsOf: frameworks)
        if let badge = topology.badgeTitle { tokens.append(badge) }
        for sub in subprojects {
            tokens.append(sub.relativePath)
            if let rid = sub.runtimeID { tokens.append(rid) }
            tokens.append(sub.displayLabel)
        }
        return tokens
    }

    static func displayName(forRuntimeID id: String) -> String {
        switch id {
        case "node": "Node.js"
        case "python": "Python"
        case "go": "Go"
        case "java": "Java"
        case "rust": "Rust"
        case "ruby": "Ruby"
        case "lua": "Lua"
        case "flutter": "Flutter"
        case "swift": "Swift"
        case "docker": "Docker"
        default: id
        }
    }

    static func inspect(projectRoot: String, fileManager: FileManager = .default) -> Self {
        let rootURL = URL(fileURLWithPath: projectRoot, isDirectory: true).standardizedFileURL
        guard let entries = try? fileManager.contentsOfDirectory(atPath: rootURL.path) else {
            return .empty
        }
        let entrySet = Set(entries)
        let rootDetection = detectSingleDirectory(at: rootURL, entrySet: entrySet, workingDirectory: ".", fileManager: fileManager)

        var isMonorepo = entrySet.contains("pnpm-workspace.yaml")
            || entrySet.contains("turbo.json")
            || entrySet.contains("nx.json")
            || entrySet.contains("lerna.json")
            || rootDetection.hasWorkspacesField

        let candidateSubdirs = [
            "backend", "frontend", "server", "client", "web", "api", "admin", "app", "mobile", "service",
            "python", "native",
        ]
        var detectedSubprojects: [ProjectSubprojectSummary] = []
        var extraSuggestions: [ProjectRunCommandSuggestion] = []
        var secondaryRuntimes: [String] = []

        let shouldInspectSubdirs = isMonorepo || rootDetection.runtimeID == nil || rootDetection.runtimeID == "docker"
        if shouldInspectSubdirs {
            for subdir in candidateSubdirs where entrySet.contains(subdir) {
                let subURL = rootURL.appendingPathComponent(subdir, isDirectory: true)
                var isDir: ObjCBool = false
                guard fileManager.fileExists(atPath: subURL.path, isDirectory: &isDir), isDir.boolValue,
                      let subEntries = try? fileManager.contentsOfDirectory(atPath: subURL.path) else { continue }
                let subDetection = detectSingleDirectory(
                    at: subURL,
                    entrySet: Set(subEntries),
                    workingDirectory: subdir,
                    fileManager: fileManager
                )
                guard let subRuntime = subDetection.runtimeID, subRuntime != "docker" else { continue }
                var labelParts: [String] = [displayName(forRuntimeID: subRuntime)]
                if let fw = subDetection.frameworks.first {
                    labelParts.append(fw)
                } else if let pm = subDetection.packageManager {
                    labelParts.append(pm)
                }
                detectedSubprojects.append(ProjectSubprojectSummary(
                    relativePath: subdir,
                    runtimeID: subRuntime,
                    displayLabel: labelParts.joined(separator: " · ")
                ))
                if subRuntime != rootDetection.runtimeID, !secondaryRuntimes.contains(subRuntime) {
                    secondaryRuntimes.append(subRuntime)
                }
                extraSuggestions.append(contentsOf: subDetection.suggestions.prefix(1))
            }
        }

        if !isMonorepo,
           (entrySet.contains("apps") || entrySet.contains("packages")),
           rootDetection.runtimeID == "node" {
            isMonorepo = true
        }

        let topology: ProjectTopology
        let primaryRuntimeID: String?
        let packageManager: String?
        let frameworks: [String]
        var suggestions = rootDetection.suggestions

        if isMonorepo {
            topology = .monorepo
            primaryRuntimeID = rootDetection.runtimeID ?? detectedSubprojects.first?.runtimeID
            packageManager = rootDetection.packageManager
            frameworks = rootDetection.frameworks
        } else if (rootDetection.runtimeID == nil || rootDetection.runtimeID == "docker"), !detectedSubprojects.isEmpty {
            topology = detectedSubprojects.count > 1 ? .multiDirectory : .single
            primaryRuntimeID = detectedSubprojects.count == 1 ? detectedSubprojects[0].runtimeID : rootDetection.runtimeID
            packageManager = nil
            frameworks = []
            suggestions.append(contentsOf: extraSuggestions)
        } else {
            topology = .single
            primaryRuntimeID = rootDetection.runtimeID
            packageManager = rootDetection.packageManager
            frameworks = rootDetection.frameworks
        }

        // 通用本地开发脚本发现（如 ./scripts/dev_server.sh），置顶展示
        let scriptCandidates = ["scripts/dev_server.sh", "scripts/dev.sh", "scripts/start.sh"]
        var mergedSuggestions: [ProjectRunCommandSuggestion] = []
        var seenIDs = Set<String>()
        for scriptRel in scriptCandidates {
            let scriptPath = rootURL.appendingPathComponent(scriptRel).path
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: scriptPath, isDirectory: &isDir), !isDir.boolValue {
                let suggestion = ProjectRunCommandSuggestion(
                    label: URL(fileURLWithPath: scriptRel).lastPathComponent,
                    command: "./\(scriptRel)",
                    workingDirectory: "."
                )
                if seenIDs.insert(suggestion.id).inserted {
                    mergedSuggestions.append(suggestion)
                }
            }
        }
        for suggestion in suggestions {
            if seenIDs.insert(suggestion.id).inserted {
                mergedSuggestions.append(suggestion)
            }
            if mergedSuggestions.count >= 4 { break }
        }

        return ProjectProfile(
            primaryRuntimeID: primaryRuntimeID,
            runtimeDisplayName: primaryRuntimeID.map(displayName(forRuntimeID:)),
            secondaryRuntimeIDs: secondaryRuntimes,
            packageManager: packageManager,
            frameworks: Array(frameworks.prefix(3)),
            topology: topology,
            subprojects: detectedSubprojects,
            suggestedCommands: Array(mergedSuggestions.prefix(4))
        )
    }

    private struct SingleDirectoryDetection {
        var runtimeID: String?
        var packageManager: String?
        var frameworks: [String] = []
        var hasWorkspacesField = false
        var suggestions: [ProjectRunCommandSuggestion] = []
    }

    private static func detectSingleDirectory(
        at directoryURL: URL,
        entrySet: Set<String>,
        workingDirectory: String,
        fileManager: FileManager
    ) -> SingleDirectoryDetection {
        var result = SingleDirectoryDetection()

        // 1. Node.js / Bun / Deno
        if entrySet.contains("package.json") || entrySet.contains("deno.json") || entrySet.contains("deno.jsonc") {
            result.runtimeID = "node"
            if entrySet.contains("bun.lock") || entrySet.contains("bun.lockb") {
                result.packageManager = "Bun"
            } else if entrySet.contains("pnpm-lock.yaml") || entrySet.contains("pnpm-workspace.yaml") {
                result.packageManager = "pnpm"
            } else if entrySet.contains("yarn.lock") {
                result.packageManager = "yarn"
            } else if entrySet.contains("deno.json") || entrySet.contains("deno.jsonc") {
                result.packageManager = "Deno"
            } else if entrySet.contains("package-lock.json") {
                result.packageManager = "npm"
            }

            let pkgJSON = readPackageJSON(at: directoryURL.appendingPathComponent("package.json"))
            result.hasWorkspacesField = pkgJSON.hasWorkspaces

            let deps = pkgJSON.dependencyKeys
            if hasPrefixEntry(entrySet, prefix: "next.config.") || deps.contains("next") {
                result.frameworks.append("Next.js")
            }
            if hasPrefixEntry(entrySet, prefix: "nuxt.config.") || deps.contains("nuxt") {
                result.frameworks.append("Nuxt")
            }
            if hasPrefixEntry(entrySet, prefix: "astro.config.") || deps.contains("astro") {
                result.frameworks.append("Astro")
            }
            if deps.contains("@dcloudio/uni-app") || entrySet.contains("unpackage") {
                result.frameworks.append("uni-app")
            }
            if hasPrefixEntry(entrySet, prefix: "vite.config.") || deps.contains("vite") {
                result.frameworks.append("Vite")
            }
            if deps.contains("@vue/cli-service") || deps.contains("vue") {
                if !result.frameworks.contains("Nuxt") && !result.frameworks.contains("uni-app") {
                    result.frameworks.append("Vue")
                }
            }
            if deps.contains("@nestjs/core") {
                result.frameworks.append("NestJS")
            }
            if deps.contains("svelte") && !result.frameworks.contains("Vite") {
                result.frameworks.append("Svelte")
            }
            if result.frameworks.isEmpty && deps.contains("react") {
                result.frameworks.append("React")
            }

            let runnerPrefix: String = switch result.packageManager {
            case "Bun": "bun run"
            case "pnpm": "pnpm"
            case "yarn": "yarn"
            case "Deno": "deno task"
            default: "npm run"
            }
            let preferredScripts = ["dev", "dev:local", "dev:h5", "start:dev", "start", "serve"]
            for scriptName in preferredScripts where pkgJSON.scriptKeys.contains(scriptName) {
                let cmd = runnerPrefix == "pnpm" || runnerPrefix == "yarn"
                    ? "\(runnerPrefix) \(scriptName)"
                    : "\(runnerPrefix) \(scriptName)"
                result.suggestions.append(ProjectRunCommandSuggestion(
                    label: workingDirectory == "." ? scriptName : "\(workingDirectory): \(scriptName)",
                    command: cmd,
                    workingDirectory: workingDirectory
                ))
                if result.suggestions.count >= 3 { break }
            }
            return result
        }

        // 2. Python
        if entrySet.contains("pyproject.toml")
            || entrySet.contains("requirements.txt")
            || entrySet.contains("Pipfile")
            || entrySet.contains("setup.py")
            || entrySet.contains("manage.py") {
            result.runtimeID = "python"
            if entrySet.contains("uv.lock") {
                result.packageManager = "uv"
            } else if entrySet.contains("poetry.lock") {
                result.packageManager = "Poetry"
            } else if entrySet.contains("Pipfile") {
                result.packageManager = "Pipenv"
            } else if entrySet.contains("requirements.txt") {
                result.packageManager = "pip"
            }

            let combinedText = [
                readSmallText(at: directoryURL.appendingPathComponent("pyproject.toml"), maxBytes: 16_384),
                readSmallText(at: directoryURL.appendingPathComponent("requirements.txt"), maxBytes: 8_192),
                readSmallText(at: directoryURL.appendingPathComponent("manage.py"), maxBytes: 4_096),
            ].compactMap { $0 }.joined(separator: "\n").lowercased()

            if combinedText.contains("fastapi") {
                result.frameworks.append("FastAPI")
            }
            if combinedText.contains("flask") {
                result.frameworks.append("Flask")
            }
            if combinedText.contains("django") {
                result.frameworks.append("Django")
            }
            if combinedText.contains("streamlit") {
                result.frameworks.append("Streamlit")
            }

            let prefix = result.packageManager == "uv" ? "uv run " : (result.packageManager == "Poetry" ? "poetry run " : "")
            if entrySet.contains("manage.py") {
                if result.frameworks.contains("Flask") {
                    result.suggestions.append(ProjectRunCommandSuggestion(
                        label: workingDirectory == "." ? "flask run" : "\(workingDirectory): flask",
                        command: "\(prefix)flask --app manage.py run",
                        workingDirectory: workingDirectory
                    ))
                } else if result.frameworks.contains("Django") {
                    let py = prefix.isEmpty ? "python3" : "\(prefix)python"
                    result.suggestions.append(ProjectRunCommandSuggestion(
                        label: workingDirectory == "." ? "runserver" : "\(workingDirectory): runserver",
                        command: "\(py) manage.py runserver",
                        workingDirectory: workingDirectory
                    ))
                }
            } else if result.frameworks.contains("FastAPI") {
                let mainPy = directoryURL.appendingPathComponent("app/main.py").path
                if fileManager.fileExists(atPath: mainPy) {
                    result.suggestions.append(ProjectRunCommandSuggestion(
                        label: workingDirectory == "." ? "uvicorn" : "\(workingDirectory): uvicorn",
                        command: "\(prefix)uvicorn app.main:app --reload",
                        workingDirectory: workingDirectory
                    ))
                }
            }
            return result
        }

        // 3. Flutter / Dart
        if entrySet.contains("pubspec.yaml") {
            result.runtimeID = "flutter"
            result.packageManager = "pub"
            let pubspec = readSmallText(at: directoryURL.appendingPathComponent("pubspec.yaml"), maxBytes: 8_192)?.lowercased() ?? ""
            if pubspec.contains("flutter:") {
                result.frameworks.append("Dart")
                result.suggestions.append(ProjectRunCommandSuggestion(
                    label: "flutter run",
                    command: "flutter run",
                    workingDirectory: workingDirectory
                ))
            }
            return result
        }

        // 4. Go
        if entrySet.contains("go.mod") {
            result.runtimeID = "go"
            result.suggestions.append(ProjectRunCommandSuggestion(
                label: entrySet.contains(".air.toml") ? "air" : "go run",
                command: entrySet.contains(".air.toml") ? "air" : "go run .",
                workingDirectory: workingDirectory
            ))
            return result
        }

        // 5. Rust
        if entrySet.contains("Cargo.toml") {
            result.runtimeID = "rust"
            result.packageManager = "Cargo"
            result.suggestions.append(ProjectRunCommandSuggestion(
                label: "cargo run",
                command: "cargo run",
                workingDirectory: workingDirectory
            ))
            return result
        }

        // 6. Java
        if entrySet.contains("pom.xml") || entrySet.contains("build.gradle") || entrySet.contains("build.gradle.kts") {
            result.runtimeID = "java"
            result.packageManager = entrySet.contains("pom.xml") ? "Maven" : "Gradle"
            return result
        }

        // 7. Ruby
        if entrySet.contains("Gemfile") {
            result.runtimeID = "ruby"
            result.packageManager = "Bundler"
            let gemfile = readSmallText(at: directoryURL.appendingPathComponent("Gemfile"), maxBytes: 8_192)?.lowercased() ?? ""
            if gemfile.contains("rails") {
                result.frameworks.append("Rails")
                result.suggestions.append(ProjectRunCommandSuggestion(
                    label: "rails server",
                    command: "bundle exec rails server",
                    workingDirectory: workingDirectory
                ))
            }
            return result
        }

        // 8. Swift / Xcode
        if entrySet.contains("Package.swift") || entrySet.contains(where: { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }) {
            result.runtimeID = "swift"
            if entrySet.contains("Package.swift") {
                result.packageManager = "SwiftPM"
            }
            return result
        }

        // 9. Lua
        if entrySet.contains(where: { $0.hasSuffix(".rockspec") }) || entrySet.contains("init.lua") {
            result.runtimeID = "lua"
            return result
        }

        // 10. Docker fallback
        if entrySet.contains("Dockerfile") || entrySet.contains("docker-compose.yml") || entrySet.contains("docker-compose.yaml") || entrySet.contains("compose.yml") {
            result.runtimeID = "docker"
            if entrySet.contains("docker-compose.yml") || entrySet.contains("docker-compose.yaml") || entrySet.contains("compose.yml") {
                result.suggestions.append(ProjectRunCommandSuggestion(
                    label: "compose up",
                    command: "docker compose up",
                    workingDirectory: workingDirectory
                ))
            }
            return result
        }

        return result
    }

    private struct PackageJSONMetadata {
        var dependencyKeys: Set<String> = []
        var scriptKeys: Set<String> = []
        var hasWorkspaces = false
    }

    private static func readPackageJSON(at url: URL) -> PackageJSONMetadata {
        guard let text = readSmallText(at: url, maxBytes: 262_144),
              let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return PackageJSONMetadata()
        }
        var meta = PackageJSONMetadata()
        if let deps = object["dependencies"] as? [String: Any] {
            meta.dependencyKeys.formUnion(deps.keys)
        }
        if let devDeps = object["devDependencies"] as? [String: Any] {
            meta.dependencyKeys.formUnion(devDeps.keys)
        }
        if let scripts = object["scripts"] as? [String: Any] {
            meta.scriptKeys.formUnion(scripts.keys)
        }
        meta.hasWorkspaces = object["workspaces"] != nil
        return meta
    }

    private static func readSmallText(at url: URL, maxBytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes), !data.isEmpty else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func hasPrefixEntry(_ entries: Set<String>, prefix: String) -> Bool {
        entries.contains { $0.hasPrefix(prefix) }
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
        case id, title, path, workspaceID, environmentInjectionCommand
    }

    init(
        id: String = UUID().uuidString,
        path: String,
        title: String? = nil,
        workspaceID: String = Workspace.defaultWorkspace.id,
        environmentInjectionCommand: String? = nil
    ) {
        self.id = id
        self.workspaceID = workspaceID
        let normalizedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = normalizedTitle?.isEmpty == false
            ? normalizedTitle!
            : URL(fileURLWithPath: path, isDirectory: true).lastPathComponent
        self.path = path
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
        try values.encodeIfPresent(environmentInjectionCommand, forKey: .environmentInjectionCommand)
    }
}

struct ProjectRemovalSummary: Equatable, Sendable {
    let projectCount: Int

    var totalCount: Int { projectCount }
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
        case isEnabled, workspaceID, deletedProjectTitle, deletedProjectPath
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

struct ProjectRecordDocument: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 11

    let schemaVersion: Int
    var records: [ProjectRecord]
    var runConfigurations: [ProjectRunConfiguration]
    var workspaces: [Workspace]
    var selectedWorkspaceID: String

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, records, runConfigurations, workspaces, selectedWorkspaceID
    }

    init(
        records: [ProjectRecord] = [],
        runConfigurations: [ProjectRunConfiguration] = [],
        workspaces: [Workspace] = [Workspace.defaultWorkspace],
        selectedWorkspaceID: String = Workspace.defaultWorkspace.id
    ) {
        schemaVersion = Self.currentSchemaVersion
        self.records = records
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
                    webURL: configuration.webURL,
                    autoOpenWeb: configuration.autoOpenWeb,
                    autoOpenWebDelaySeconds: configuration.autoOpenWebDelaySeconds,
                    isEnabled: configuration.isEnabled
                )
            }
        }
        if storedSchemaVersion < 6 {
            for index in records.indices { records[index].workspaceID = Workspace.defaultWorkspace.id }
            for index in runConfigurations.indices { runConfigurations[index].workspaceID = Workspace.defaultWorkspace.id }
        } else {
            // Defaults are for legacy decoding only; current documents must declare every owner.
            struct Ownership: Decodable { let workspaceID: String }
            let workspaceIDs = Set(workspaces.map(\.id))
            for key in [CodingKeys.records, .runConfigurations] {
                let owners = try values.decode([Ownership].self, forKey: key)
                guard owners.allSatisfy({ workspaceIDs.contains($0.workspaceID) }) else {
                    throw ProjectRecordStoreError.corrupt
                }
            }
            let projectWorkspaces = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.workspaceID) })
            guard runConfigurations.allSatisfy({ configuration in
                (storedSchemaVersion >= 8 && configuration.deletedProjectPath != nil)
                    || (configuration.projectID.flatMap { projectWorkspaces[$0] }.map { $0 == configuration.workspaceID } ?? true)
            }), Set(runConfigurations.map(\.id)).count == runConfigurations.count else {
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

    mutating func addDirect(_ paths: [String], workspaceID: String = Workspace.defaultWorkspace.id) {
        for path in paths {
            records.append(ProjectRecord(path: path, workspaceID: workspaceID))
        }
        records.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    mutating func remove(projectID: String) {
        guard records.contains(where: { $0.id == projectID }) else { return }
        _ = remove(projectIDs: [projectID])
    }

    mutating func remove(projectIDs: Set<String>) -> ProjectRemovalSummary {
        let projects = removeRecordsPreservingRunConfigurations(projectIDs)
        return ProjectRemovalSummary(projectCount: projects.count)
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
        // Publish migrated identities, lifted workspace accounts, and clean v11 format only after atomic write succeeds.
        if header.schemaVersion < ProjectRecordDocument.currentSchemaVersion {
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

struct ProjectDiscovery: Sendable {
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
        switch ProjectRepositoryState.read(projectRoot: path) {
        case .branch, .detached, .unknown:
            return true
        case .nonGit:
            return false
        }
    }

    func currentGitBranch(_ path: String) -> String? {
        guard case let .branch(branch) = ProjectRepositoryState.read(projectRoot: path) else { return nil }
        return branch
    }
}

@MainActor
final class ProjectsViewModel: ObservableObject {
    @Published private(set) var document: ProjectRecordDocument
    @Published private(set) var resultMessage: String?
    @Published private(set) var operationError: String?
    @Published private(set) var storageError: String?
    @Published private(set) var repositoryStates: [String: ProjectRepositoryState] = [:]
    @Published private(set) var projectProfiles: [String: ProjectProfile] = [:]
    @Published private(set) var refreshingProjectIDs: Set<String> = []

    var records: [ProjectRecord] {
        document.records.sorted { lhs, rhs in
            let lhsUnavailable = lhs.availability.isUnavailable
            let rhsUnavailable = rhs.availability.isUnavailable
            if lhsUnavailable != rhsUnavailable { return !lhsUnavailable }
            let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
            return titleOrder == .orderedSame
                ? lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
                : titleOrder == .orderedAscending
        }
    }
    var workspaceRecords: [ProjectRecord] { records.filter { $0.workspaceID == document.selectedWorkspaceID } }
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
    private var refreshTask: Task<Void, Never>?
    private var refreshGeneration = UUID()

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

    func records(matching searchText: String) -> [ProjectRecord] {
        let tokens = searchText.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return workspaceRecords }
        return workspaceRecords.filter { record in
            let profileTokens = projectProfiles[record.id]?.searchableTokens ?? []
            return tokens.allSatisfy { token in
                record.title.localizedCaseInsensitiveContains(token)
                    || record.path.localizedCaseInsensitiveContains(token)
                    || profileTokens.contains { $0.localizedCaseInsensitiveContains(token) }
            }
        }
    }

    func repositoryState(for project: ProjectRecord) -> ProjectRepositoryState {
        repositoryStates[project.id] ?? .unknown
    }

    func profile(for project: ProjectRecord) -> ProjectProfile {
        projectProfiles[project.id] ?? .empty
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

    @discardableResult
    func createRunConfiguration(
        projectID: String? = nil,
        workspaceID: String? = nil,
        name: String,
        command: String,
        workingDirectory: String,
        webURL: String? = nil,
        autoOpenWeb: Bool = false,
        autoOpenWebDelaySeconds: Int = 2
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
            let configuration = ProjectRunConfiguration(
                projectID: projectID,
                name: input.name,
                command: input.command,
                workingDirectory: input.workingDirectory,
                webURL: input.webURL,
                autoOpenWeb: input.autoOpenWeb,
                autoOpenWebDelaySeconds: input.autoOpenWebDelaySeconds,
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
    func setRunConfigurationsEnabled(ids: Set<String>, isEnabled: Bool) -> Int? {
        guard !mutationsArePaused else { return nil }
        guard !ids.isEmpty else { return 0 }
        let targetIndices = document.runConfigurations.indices.filter {
            ids.contains(document.runConfigurations[$0].id) && document.runConfigurations[$0].isEnabled != isEnabled
        }
        guard !targetIndices.isEmpty else { return 0 }
        guard applyDocumentChange({ document in
            for index in targetIndices {
                document.runConfigurations[index].isEnabled = isEnabled
            }
        }) else { return nil }
        return targetIndices.count
    }

    @discardableResult
    func move(_ target: WorkspaceMoveTarget, to workspaceID: String, includingRelated: Bool) -> Bool {
        guard !mutationsArePaused,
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
            }
        }) else { return false }
        if contents.project != nil { refreshProjects() }
        resultMessage = "已移动到目标工作区，当前运行保持不变。"
        return true
    }

    @discardableResult
    func deleteSavedContent(configurationIDs: Set<String>, workspaceID: String?) -> Bool {
        guard !mutationsArePaused else { return false }
        if let workspaceID {
            guard document.workspaces.contains(where: { $0.id == workspaceID }),
                  Set(document.runConfigurations.filter { $0.workspaceID == workspaceID }.map(\.id)) == configurationIDs else { return false }
        }
        let projectIDs = Set(records.filter { $0.workspaceID == workspaceID }.map(\.id))
        guard applyDocumentChange({ document in
            document.runConfigurations.removeAll { configurationIDs.contains($0.id) }
            if let workspaceID {
                document.records.removeAll { $0.workspaceID == workspaceID }
                document.workspaces.removeAll { $0.id == workspaceID }
                if document.selectedWorkspaceID == workspaceID {
                    document.selectedWorkspaceID = document.workspaces.first?.id ?? ""
                }
            }
        }) else { return false }
        for id in projectIDs {
            repositoryStates.removeValue(forKey: id)
            refreshingProjectIDs.remove(id)
        }
        resultMessage = "已删除保存内容，未修改磁盘项目目录。"
        return true
    }

    func addDirect(_ urls: [URL]) {
        guard !mutationsArePaused, !document.workspaces.isEmpty else { return }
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
            title: title,
            workspaceID: workspaceID,
            environmentInjectionCommand: normalizedInjection?.isEmpty == false ? normalizedInjection : nil
        )
        record.availability = availability
        guard applyDocumentChange({ doc in
            doc.records.append(record)
            doc.records.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }) else { return nil }
        repositoryStates[record.id] = ProjectRepositoryState.read(projectRoot: canonical)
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

    func refreshProjects() {
        cancelProjectRefresh()
        let uniquePaths = Array(Set(document.records.map(\.path))).sorted()
        guard !uniquePaths.isEmpty else { return }
        let generation = UUID()
        refreshGeneration = generation
        refreshingProjectIDs = Set(document.records.map(\.id))
        let discovery = discovery
        let model = self
        refreshTask = Task.detached(priority: .utility) {
            for path in uniquePaths {
                guard !Task.isCancelled else {
                    await model.finishProjectRefresh(generation: generation)
                    return
                }
                let availability = discovery.availability(of: path)
                let repositoryState: ProjectRepositoryState = availability == .available
                    ? ProjectRepositoryState.read(projectRoot: path)
                    : .unknown
                let profile: ProjectProfile = availability == .available
                    ? ProjectProfile.inspect(projectRoot: path)
                    : .empty
                await model.applyProjectRefresh(
                    path: path,
                    availability: availability,
                    repositoryState: repositoryState,
                    profile: profile,
                    generation: generation
                )
            }
            await model.finishProjectRefresh(generation: generation)
        }
    }

    func remove(_ project: ProjectRecord) {
        _ = remove(projectIDs: Set([project.id]))
    }

    @discardableResult
    func remove(
        projectIDs: Set<String>
    ) -> ProjectRemovalSummary? {
        guard !mutationsArePaused else { return nil }
        let previousDocument = document
        let summary = document.remove(projectIDs: projectIDs)
        guard summary.totalCount > 0 else { return summary }
        guard persist() else {
            document = previousDocument
            return nil
        }
        for projectID in projectIDs {
            repositoryStates.removeValue(forKey: projectID)
            projectProfiles.removeValue(forKey: projectID)
            refreshingProjectIDs.remove(projectID)
        }
        return summary
    }

    func removalSummary(for projectIDs: Set<String>) -> ProjectRemovalSummary {
        ProjectRemovalSummary(
            projectCount: document.records.filter { projectIDs.contains($0.id) }.count
        )
    }

    func recreateStore() {
        do {
            let backupURL = try store.recreatePreservingBackup()
            document = ProjectRecordDocument()
            repositoryStates = [:]
            projectProfiles = [:]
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
        availability: ProjectAvailability,
        repositoryState: ProjectRepositoryState,
        profile: ProjectProfile,
        generation: UUID
    ) {
        guard generation == refreshGeneration else { return }
        for index in document.records.indices where document.records[index].path == path {
            let projectID = document.records[index].id
            document.records[index].availability = availability
            repositoryStates[projectID] = repositoryState
            projectProfiles[projectID] = profile
            refreshingProjectIDs.remove(projectID)
        }
    }

    private func finishProjectRefresh(generation: UUID) {
        guard generation == refreshGeneration else { return }
        refreshingProjectIDs.removeAll()
        refreshTask = nil
    }

    private func cancelProjectRefresh() {
        refreshGeneration = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        refreshingProjectIDs.removeAll()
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
