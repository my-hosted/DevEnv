import CryptoKit
import Foundation
import MachO
#if !DEVENV_CLI
import Combine
#endif

enum DevEnvSkillConfiguration {
    static let skillName = "devenv"
    static let managedMetadataFilename = ".devenv-managed.json"
    static let managedSkillRevision = 2
    static let autoSyncDefaultsKey = "DevEnv.autoSyncSkillOnLaunch"
    static let defaultAutoSync = true

    struct AgentTargetSpec: Equatable, Sendable {
        let id: String
        let displayName: String
        let rootRelativePath: String
        let skillsSubpath: String
    }

    static let defaultAgentTargets: [AgentTargetSpec] = [
        AgentTargetSpec(id: "claude", displayName: "Claude Code", rootRelativePath: ".claude", skillsSubpath: "skills"),
        AgentTargetSpec(id: "codex", displayName: "Codex", rootRelativePath: ".codex", skillsSubpath: "skills"),
        AgentTargetSpec(id: "antigravity", displayName: "Antigravity", rootRelativePath: ".gemini/antigravity", skillsSubpath: "skills"),
        AgentTargetSpec(id: "cursor", displayName: "Cursor", rootRelativePath: ".cursor", skillsSubpath: "skills"),
        AgentTargetSpec(id: "opencode", displayName: "OpenCode", rootRelativePath: ".config/opencode", skillsSubpath: "skills"),
        AgentTargetSpec(id: "windsurf", displayName: "Windsurf", rootRelativePath: ".codeium/windsurf", skillsSubpath: "skills"),
    ]
}

struct DevEnvManagedSkillMetadata: Codable, Equatable, Sendable {
    static let managedByValue = "DevEnv"

    let managedBy: String
    let skillName: String
    let appVersion: String
    let appBuild: String
    let managedSkillRevision: Int?
    let contentSHA256: String
    let files: [String: String]
    let installedAt: Date

    init(
        managedBy: String,
        skillName: String,
        appVersion: String,
        appBuild: String,
        managedSkillRevision: Int? = DevEnvSkillConfiguration.managedSkillRevision,
        contentSHA256: String,
        files: [String: String],
        installedAt: Date
    ) {
        self.managedBy = managedBy
        self.skillName = skillName
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.managedSkillRevision = managedSkillRevision
        self.contentSHA256 = contentSHA256
        self.files = files
        self.installedAt = installedAt
    }
}

enum SkillPrimaryState: String, Codable, Equatable, Sendable {
    case notInstalled
    case upToDate
    case updateAvailable
    case locallyModified
    case unmanagedConflict
    case bundleSourceMissing

    var displayTitle: String {
        switch self {
        case .notInstalled: "未安装"
        case .upToDate: "已同步"
        case .updateAvailable: "可更新"
        case .locallyModified: "存在本地修改（已跳过覆盖）"
        case .unmanagedConflict: "存在非 DevEnv 托管目录（已跳过覆盖）"
        case .bundleSourceMissing: "应用内 SKILL 资源缺失"
        }
    }

    var isConflict: Bool {
        self == .locallyModified || self == .unmanagedConflict
    }
}

enum SkillLinkState: String, Codable, Equatable, Sendable {
    case linked
    case missing
    case notDetected
    case conflict
    case skippedMountedVolume
    case unavailable

    var displayTitle: String {
        switch self {
        case .linked: "已链接"
        case .missing: "未链接"
        case .notDetected: "未检测到该工具"
        case .conflict: "存在同名冲突"
        case .skippedMountedVolume: "请先拖入应用程序目录"
        case .unavailable: "不可用"
        }
    }
}

struct AgentSkillLinkReport: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let displayName: String
    let rootPath: String
    let linkPath: String
    let state: SkillLinkState
}

struct CLILinkReport: Codable, Equatable, Sendable {
    let linkPath: String
    let targetPath: String?
    let state: SkillLinkState
}

struct SkillInstallationReport: Codable, Equatable, Sendable {
    let skillName: String
    let primaryPath: String
    let primaryState: SkillPrimaryState
    let bundledVersion: String
    let bundledBuild: String
    let bundledContentSHA256: String?
    let installedVersion: String?
    let installedBuild: String?
    let agentLinks: [AgentSkillLinkReport]
    let cliLink: CLILinkReport
    let actionMessage: String?

    var hasAnyConflict: Bool {
        primaryState.isConflict
            || agentLinks.contains { $0.state == .conflict }
            || cliLink.state == .conflict
    }
}

enum DevEnvSkillInstallerError: LocalizedError, Equatable, Sendable {
    case bundleSourceMissing(String)
    case conflictRequiresForce(String)

    var errorDescription: String? {
        switch self {
        case let .bundleSourceMissing(path): "未找到应用内置 SKILL 目录：\(path)"
        case let .conflictRequiresForce(message): message
        }
    }
}

struct DevEnvSkillInstaller: Sendable {
    let homeDirectory: URL
    let bundleSkillDirectory: URL?
    let cliExecutableURL: URL?
    let bundledVersion: String
    let bundledBuild: String
    let agentTargets: [DevEnvSkillConfiguration.AgentTargetSpec]

    var primarySkillDirectory: URL {
        homeDirectory
            .appendingPathComponent(".agents", isDirectory: true)
            .appendingPathComponent("skills", isDirectory: true)
            .appendingPathComponent(DevEnvSkillConfiguration.skillName, isDirectory: true)
    }

    var cliLinkURL: URL {
        homeDirectory
            .appendingPathComponent(".local", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent("devenv")
    }

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        bundleSkillDirectory: URL? = nil,
        cliExecutableURL: URL? = nil,
        bundledVersion: String? = nil,
        bundledBuild: String? = nil,
        agentTargets: [DevEnvSkillConfiguration.AgentTargetSpec] = DevEnvSkillConfiguration.defaultAgentTargets
    ) {
        self.homeDirectory = homeDirectory.standardizedFileURL
        self.bundleSkillDirectory = bundleSkillDirectory ?? Self.defaultBundleSkillDirectory()
        self.cliExecutableURL = cliExecutableURL ?? Self.defaultCLIExecutableURL()
        self.bundledVersion = bundledVersion ?? Self.defaultAppVersion()
        self.bundledBuild = bundledBuild ?? Self.defaultAppBuild()
        self.agentTargets = agentTargets
    }

    /// Resolves the actual running binary path from the kernel (`_NSGetExecutablePath`),
    /// so bare invocations via `PATH` symlinks (e.g. `devenv`) still locate the enclosing `.app`.
    static func currentExecutableURL(bundle: Bundle = .main) -> URL? {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        if size > 0 {
            var buffer = [CChar](repeating: 0, count: Int(size))
            if _NSGetExecutablePath(&buffer, &size) == 0 {
                let rawPath = buffer.withUnsafeBufferPointer { ptr -> String in
                    guard let base = ptr.baseAddress else { return "" }
                    return String(cString: base)
                }
                if !rawPath.isEmpty {
                    return URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().standardizedFileURL
                }
            }
        }
        return bundle.executableURL?.resolvingSymlinksInPath().standardizedFileURL
    }

    static func enclosingAppBundleURL(bundle: Bundle = .main) -> URL? {
        if bundle.bundleURL.pathExtension == "app" {
            return bundle.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        }
        if let executableURL = currentExecutableURL(bundle: bundle) {
            var current = executableURL.deletingLastPathComponent()
            while current.path != "/" {
                if current.pathExtension == "app" {
                    return current
                }
                current.deleteLastPathComponent()
            }
        }
        return nil
    }

    static func defaultBundleSkillDirectory(bundle: Bundle = .main) -> URL? {
        if let resourceURL = bundle.resourceURL {
            let candidate = resourceURL
                .appendingPathComponent("skills", isDirectory: true)
                .appendingPathComponent(DevEnvSkillConfiguration.skillName, isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.appendingPathComponent("SKILL.md").path) {
                return candidate
            }
        }
        if let appBundle = enclosingAppBundleURL(bundle: bundle) {
            let candidate = appBundle
                .appendingPathComponent("Contents/Resources/skills", isDirectory: true)
                .appendingPathComponent(DevEnvSkillConfiguration.skillName, isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.appendingPathComponent("SKILL.md").path) {
                return candidate
            }
        }
        return nil
    }

    static func defaultCLIExecutableURL(bundle: Bundle = .main) -> URL? {
        if let appBundle = enclosingAppBundleURL(bundle: bundle) {
            let candidate = appBundle.appendingPathComponent("Contents/Helpers/devenv")
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate.standardizedFileURL
            }
        }
        return nil
    }

    static func defaultAppVersion(bundle: Bundle = .main) -> String {
        if let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           !version.isEmpty {
            return version
        }
        if let appBundle = enclosingAppBundleURL(bundle: bundle),
           let info = NSDictionary(contentsOf: appBundle.appendingPathComponent("Contents/Info.plist")),
           let version = info["CFBundleShortVersionString"] as? String,
           !version.isEmpty {
            return version
        }
        return "0.0.0"
    }

    static func defaultAppBuild(bundle: Bundle = .main) -> String {
        if let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
           !build.isEmpty {
            return build
        }
        if let appBundle = enclosingAppBundleURL(bundle: bundle),
           let info = NSDictionary(contentsOf: appBundle.appendingPathComponent("Contents/Info.plist")),
           let build = info["CFBundleVersion"] as? String,
           !build.isEmpty {
            return build
        }
        return "0"
    }

    func placeholderReport() -> SkillInstallationReport {
        SkillInstallationReport(
            skillName: DevEnvSkillConfiguration.skillName,
            primaryPath: primarySkillDirectory.path,
            primaryState: .notInstalled,
            bundledVersion: bundledVersion,
            bundledBuild: bundledBuild,
            bundledContentSHA256: nil,
            installedVersion: nil,
            installedBuild: nil,
            agentLinks: [],
            cliLink: CLILinkReport(linkPath: cliLinkURL.path, targetPath: cliExecutableURL?.path, state: .unavailable),
            actionMessage: nil
        )
    }

    // MARK: - Status Inspection

    func inspect(actionMessage: String? = nil) -> SkillInstallationReport {
        let bundleManifest = bundleSkillDirectory.flatMap { try? scanDirectoryHashes(at: $0) }
        let primaryEvaluation = evaluatePrimaryState(bundleManifest: bundleManifest)
        let agentLinks = agentTargets.map { inspectAgentTarget($0) }
        let cliLink = inspectCLILink()

        return SkillInstallationReport(
            skillName: DevEnvSkillConfiguration.skillName,
            primaryPath: primarySkillDirectory.path,
            primaryState: primaryEvaluation.state,
            bundledVersion: bundledVersion,
            bundledBuild: bundledBuild,
            bundledContentSHA256: bundleManifest?.combinedHash,
            installedVersion: primaryEvaluation.metadata?.appVersion,
            installedBuild: primaryEvaluation.metadata?.appBuild,
            agentLinks: agentLinks,
            cliLink: cliLink,
            actionMessage: actionMessage
        )
    }

    // MARK: - Install / Sync

    @discardableResult
    func sync(force: Bool = false) throws -> SkillInstallationReport {
        guard let sourceDirectory = bundleSkillDirectory,
              FileManager.default.fileExists(atPath: sourceDirectory.appendingPathComponent("SKILL.md").path) else {
            throw DevEnvSkillInstallerError.bundleSourceMissing(bundleSkillDirectory?.path ?? "<missing>")
        }

        let bundleManifest = try scanDirectoryHashes(at: sourceDirectory)
        let evaluation = evaluatePrimaryState(bundleManifest: bundleManifest)
        var messageParts: [String] = []
        var primaryIsManagedByDevEnv = false

        switch evaluation.state {
        case .notInstalled, .updateAvailable:
            try installPrimaryFiles(from: sourceDirectory, manifest: bundleManifest)
            primaryIsManagedByDevEnv = true
            messageParts.append(evaluation.state == .notInstalled ? "已安装 devenv SKILL" : "已更新 devenv SKILL 至 \(bundledVersion)")
        case .upToDate:
            if force {
                try installPrimaryFiles(from: sourceDirectory, manifest: bundleManifest)
                messageParts.append("已重新安装 devenv SKILL")
            } else {
                messageParts.append("devenv SKILL 已是最新版本")
            }
            primaryIsManagedByDevEnv = true
        case .locallyModified:
            if force {
                try installPrimaryFiles(from: sourceDirectory, manifest: bundleManifest)
                messageParts.append("已强制覆盖更新 devenv SKILL")
            } else {
                messageParts.append("检测到本地手动修改，已跳过覆盖")
            }
            primaryIsManagedByDevEnv = true
        case .unmanagedConflict:
            if force {
                try installPrimaryFiles(from: sourceDirectory, manifest: bundleManifest)
                primaryIsManagedByDevEnv = true
                messageParts.append("已强制覆盖更新 devenv SKILL")
            } else {
                primaryIsManagedByDevEnv = false
                messageParts.append("检测到非 DevEnv 托管的同名 SKILL，已跳过覆盖")
            }
        case .bundleSourceMissing:
            throw DevEnvSkillInstallerError.bundleSourceMissing(sourceDirectory.path)
        }

        // Only link agent directories when the primary directory is genuinely managed by DevEnv.
        if primaryIsManagedByDevEnv && FileManager.default.fileExists(atPath: primarySkillDirectory.path) {
            let linkedCount = try syncAgentSymlinks(force: force)
            if linkedCount > 0 {
                messageParts.append("已同步 \(linkedCount) 个 Agent 链接")
            }
        }

        if try syncCLISymlink(force: force) {
            messageParts.append("已链接 CLI")
        }

        return inspect(actionMessage: messageParts.joined(separator: "；"))
    }

    // MARK: - Uninstall

    @discardableResult
    func uninstall(force: Bool = false) throws -> SkillInstallationReport {
        let fm = FileManager.default
        let primaryPath = primarySkillDirectory.path
        var removedPrimary = false

        if itemExistsEvenIfBrokenSymlink(atPath: primaryPath) {
            let state = evaluatePrimaryOwnershipForRemoval()
            switch state {
            case .cleanManaged:
                try fm.removeItem(atPath: primaryPath)
                removedPrimary = true
            case .locallyModified:
                guard force else {
                    throw DevEnvSkillInstallerError.conflictRequiresForce(
                        "检测到本地手动修改，为避免丢失内容已拒绝卸载；如确认删除请使用强制卸载：\(primaryPath)"
                    )
                }
                try fm.removeItem(atPath: primaryPath)
                removedPrimary = true
            case .unmanaged:
                guard force else {
                    throw DevEnvSkillInstallerError.conflictRequiresForce(
                        "目标目录不是由 DevEnv 托管的 SKILL，请使用强制模式或手动清理：\(primaryPath)"
                    )
                }
                try fm.removeItem(atPath: primaryPath)
                removedPrimary = true
            }
        }

        var removedAgentLinks = 0
        for target in agentTargets {
            let linkURL = agentLinkURL(for: target)
            if isSymlink(atPath: linkURL.path, pointingTo: primarySkillDirectory.path) {
                try fm.removeItem(at: linkURL)
                removedAgentLinks += 1
            }
        }

        var removedCLILink = false
        if isDevEnvManagedCLILink(atPath: cliLinkURL.path) {
            try fm.removeItem(at: cliLinkURL)
            removedCLILink = true
        }

        var parts: [String] = []
        if removedPrimary { parts.append("已卸载 devenv SKILL") }
        if removedAgentLinks > 0 { parts.append("已移除 \(removedAgentLinks) 个 Agent 软链") }
        if removedCLILink { parts.append("已移除 CLI 软链") }
        let message = parts.isEmpty ? "当前未安装由 DevEnv 托管的 SKILL" : parts.joined(separator: "；")
        return inspect(actionMessage: message)
    }

    // MARK: - Internal Helpers

    private struct DirectoryManifest {
        let files: [String: String]
        let combinedHash: String
    }

    private enum PrimaryRemovalState {
        case cleanManaged
        case locallyModified
        case unmanaged
    }

    private func evaluatePrimaryOwnershipForRemoval() -> PrimaryRemovalState {
        let primaryPath = primarySkillDirectory.path
        var isDirectory: ObjCBool = false
        guard !isSymlink(atPath: primaryPath),
              FileManager.default.fileExists(atPath: primaryPath, isDirectory: &isDirectory),
              isDirectory.boolValue,
              let metadata = readMetadata(in: primarySkillDirectory),
              metadata.managedBy == DevEnvManagedSkillMetadata.managedByValue,
              metadata.skillName == DevEnvSkillConfiguration.skillName else {
            return .unmanaged
        }
        guard let diskManifest = try? scanDirectoryHashes(at: primarySkillDirectory),
              diskManifest.files == metadata.files else {
            return .locallyModified
        }
        return .cleanManaged
    }

    private func evaluatePrimaryState(
        bundleManifest: DirectoryManifest?
    ) -> (state: SkillPrimaryState, metadata: DevEnvManagedSkillMetadata?) {
        guard let bundleManifest else {
            return (.bundleSourceMissing, nil)
        }
        let primaryPath = primarySkillDirectory.path
        guard itemExistsEvenIfBrokenSymlink(atPath: primaryPath) else {
            return (.notInstalled, nil)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: primaryPath, isDirectory: &isDirectory),
              isDirectory.boolValue,
              !isSymlink(atPath: primaryPath),
              let metadata = readMetadata(in: primarySkillDirectory),
              metadata.managedBy == DevEnvManagedSkillMetadata.managedByValue,
              metadata.skillName == DevEnvSkillConfiguration.skillName else {
            return (.unmanagedConflict, nil)
        }

        guard let diskManifest = try? scanDirectoryHashes(at: primarySkillDirectory) else {
            return (.locallyModified, metadata)
        }
        if diskManifest.files != metadata.files {
            return (.locallyModified, metadata)
        }
        if metadata.contentSHA256 == bundleManifest.combinedHash
            && metadata.appVersion == bundledVersion
            && metadata.appBuild == bundledBuild
            && (metadata.managedSkillRevision ?? 1) == DevEnvSkillConfiguration.managedSkillRevision {
            return (.upToDate, metadata)
        }
        return (.updateAvailable, metadata)
    }

    private func installPrimaryFiles(from sourceDirectory: URL, manifest: DirectoryManifest) throws {
        let fm = FileManager.default
        let parent = primarySkillDirectory.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)

        let staging = parent.appendingPathComponent(".devenv-skill-staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)

        for relativePath in manifest.files.keys.sorted() {
            let sourceFile = sourceDirectory.appendingPathComponent(relativePath)
            guard !isSymlink(atPath: sourceFile.path) else { continue }
            let destinationFile = staging.appendingPathComponent(relativePath)
            try fm.createDirectory(at: destinationFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try Data(contentsOf: sourceFile)
            try data.write(to: destinationFile, options: .atomic)
        }

        let metadata = DevEnvManagedSkillMetadata(
            managedBy: DevEnvManagedSkillMetadata.managedByValue,
            skillName: DevEnvSkillConfiguration.skillName,
            appVersion: bundledVersion,
            appBuild: bundledBuild,
            contentSHA256: manifest.combinedHash,
            files: manifest.files,
            installedAt: Date()
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let metadataData = try encoder.encode(metadata)
        try metadataData.write(
            to: staging.appendingPathComponent(DevEnvSkillConfiguration.managedMetadataFilename),
            options: .atomic
        )

        // Atomically replace existing item when present (avoiding delete-then-move window).
        if isSymlink(atPath: primarySkillDirectory.path) {
            try fm.removeItem(at: primarySkillDirectory)
            try fm.moveItem(at: staging, to: primarySkillDirectory)
        } else if fm.fileExists(atPath: primarySkillDirectory.path) {
            _ = try fm.replaceItemAt(primarySkillDirectory, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: primarySkillDirectory)
        }
    }

    private func syncAgentSymlinks(force: Bool) throws -> Int {
        let fm = FileManager.default
        var linkedCount = 0
        for target in agentTargets {
            let rootURL = agentRootURL(for: target)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: rootURL.path, isDirectory: &isDir), isDir.boolValue else {
                continue
            }
            let skillsDir = rootURL.appendingPathComponent(target.skillsSubpath, isDirectory: true)
            let linkURL = skillsDir.appendingPathComponent(DevEnvSkillConfiguration.skillName)

            if isSymlink(atPath: linkURL.path, pointingTo: primarySkillDirectory.path) {
                continue
            }
            if itemExistsEvenIfBrokenSymlink(atPath: linkURL.path) {
                guard force else { continue }
                try fm.removeItem(at: linkURL)
            }
            try fm.createDirectory(at: skillsDir, withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: primarySkillDirectory.path)
            linkedCount += 1
        }
        return linkedCount
    }

    private func syncCLISymlink(force: Bool) throws -> Bool {
        let fm = FileManager.default
        guard let target = cliExecutableURL else {
            return false
        }
        if isMountedVolumePath(target.path) {
            return false
        }
        guard fm.isExecutableFile(atPath: target.path) else {
            return false
        }
        let targetPath = target.standardizedFileURL.path
        if isSymlink(atPath: cliLinkURL.path, pointingTo: targetPath) {
            return false
        }
        if itemExistsEvenIfBrokenSymlink(atPath: cliLinkURL.path) {
            if isDevEnvManagedCLILink(atPath: cliLinkURL.path) || force {
                try fm.removeItem(at: cliLinkURL)
            } else {
                return false
            }
        }
        try fm.createDirectory(at: cliLinkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: cliLinkURL.path, withDestinationPath: targetPath)
        return true
    }

    private func inspectAgentTarget(_ target: DevEnvSkillConfiguration.AgentTargetSpec) -> AgentSkillLinkReport {
        let fm = FileManager.default
        let rootURL = agentRootURL(for: target)
        let linkURL = agentLinkURL(for: target)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: rootURL.path, isDirectory: &isDir), isDir.boolValue else {
            return AgentSkillLinkReport(
                id: target.id,
                displayName: target.displayName,
                rootPath: rootURL.path,
                linkPath: linkURL.path,
                state: .notDetected
            )
        }
        let state: SkillLinkState
        if isSymlink(atPath: linkURL.path, pointingTo: primarySkillDirectory.path) {
            state = .linked
        } else if itemExistsEvenIfBrokenSymlink(atPath: linkURL.path) {
            state = .conflict
        } else {
            state = .missing
        }
        return AgentSkillLinkReport(
            id: target.id,
            displayName: target.displayName,
            rootPath: rootURL.path,
            linkPath: linkURL.path,
            state: state
        )
    }

    private func inspectCLILink() -> CLILinkReport {
        let fm = FileManager.default
        guard let target = cliExecutableURL else {
            return CLILinkReport(linkPath: cliLinkURL.path, targetPath: nil, state: .unavailable)
        }
        let targetPath = target.standardizedFileURL.path
        if isMountedVolumePath(targetPath) {
            return CLILinkReport(linkPath: cliLinkURL.path, targetPath: targetPath, state: .skippedMountedVolume)
        }
        guard fm.isExecutableFile(atPath: targetPath) else {
            return CLILinkReport(linkPath: cliLinkURL.path, targetPath: targetPath, state: .unavailable)
        }
        let state: SkillLinkState
        if isSymlink(atPath: cliLinkURL.path, pointingTo: targetPath) {
            state = .linked
        } else if itemExistsEvenIfBrokenSymlink(atPath: cliLinkURL.path) {
            state = isDevEnvManagedCLILink(atPath: cliLinkURL.path) ? .missing : .conflict
        } else {
            state = .missing
        }
        return CLILinkReport(linkPath: cliLinkURL.path, targetPath: targetPath, state: state)
    }

    private func agentRootURL(for target: DevEnvSkillConfiguration.AgentTargetSpec) -> URL {
        homeDirectory.appendingPathComponent(target.rootRelativePath, isDirectory: true)
    }

    private func agentLinkURL(for target: DevEnvSkillConfiguration.AgentTargetSpec) -> URL {
        agentRootURL(for: target)
            .appendingPathComponent(target.skillsSubpath, isDirectory: true)
            .appendingPathComponent(DevEnvSkillConfiguration.skillName)
    }

    private func readMetadata(in directory: URL) -> DevEnvManagedSkillMetadata? {
        let metadataURL = directory.appendingPathComponent(DevEnvSkillConfiguration.managedMetadataFilename)
        guard !isSymlink(atPath: metadataURL.path),
              let data = try? Data(contentsOf: metadataURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(DevEnvManagedSkillMetadata.self, from: data)
    }

    private func scanDirectoryHashes(at root: URL) throws -> DirectoryManifest {
        let fm = FileManager.default
        let standardizedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        guard let enumerator = fm.enumerator(
            at: standardizedRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return DirectoryManifest(files: [:], combinedHash: sha256Hex(Data()))
        }

        var files: [String: String] = [:]
        let prefix = standardizedRoot.path.hasSuffix("/") ? standardizedRoot.path : standardizedRoot.path + "/"
        while let itemURL = enumerator.nextObject() as? URL {
            let name = itemURL.lastPathComponent
            if name == DevEnvSkillConfiguration.managedMetadataFilename || name == ".DS_Store" {
                continue
            }
            let values = try itemURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            let resolvedPath = itemURL.standardizedFileURL.path
            guard resolvedPath.hasPrefix(prefix) else { continue }
            let relativePath = String(resolvedPath.dropFirst(prefix.count))
            if values.isSymbolicLink == true {
                // Never follow or read symlink targets (prevents hanging on FIFOs/devices or escaping root).
                let destination = (try? fm.destinationOfSymbolicLink(atPath: itemURL.path)) ?? "<unreadable>"
                files[relativePath] = sha256Hex(Data("symlink:\(destination)".utf8))
            } else if values.isRegularFile == true {
                let data = try Data(contentsOf: itemURL)
                files[relativePath] = sha256Hex(data)
            }
        }

        let summary = files.keys.sorted().map { "\($0):\(files[$0]!)" }.joined(separator: "\n")
        return DirectoryManifest(files: files, combinedHash: sha256Hex(Data(summary.utf8)))
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func itemExistsEvenIfBrokenSymlink(atPath path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    private func isSymlink(atPath path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    private func isSymlink(atPath path: String, pointingTo expectedTarget: String) -> Bool {
        guard isSymlink(atPath: path),
              let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else {
            return false
        }
        let resolvedDest: URL
        if NSString(string: destination).isAbsolutePath {
            resolvedDest = URL(fileURLWithPath: destination).standardizedFileURL
        } else {
            resolvedDest = URL(fileURLWithPath: path)
                .deletingLastPathComponent()
                .appendingPathComponent(destination)
                .standardizedFileURL
        }
        let normalizedExpected = URL(fileURLWithPath: expectedTarget).standardizedFileURL.path
        return resolvedDest.path == normalizedExpected
            || resolvedDest.resolvingSymlinksInPath().path == URL(fileURLWithPath: expectedTarget).resolvingSymlinksInPath().path
    }

    private func isDevEnvManagedCLILink(atPath path: String) -> Bool {
        guard isSymlink(atPath: path),
              let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else {
            return false
        }
        if let target = cliExecutableURL,
           isSymlink(atPath: path, pointingTo: target.standardizedFileURL.path) {
            return true
        }
        return destination.hasSuffix("/DevEnv.app/Contents/Helpers/devenv")
            || destination.hasSuffix("/DevEnv.app/Contents/MacOS/devenv")
    }

    private func isMountedVolumePath(_ path: String) -> Bool {
        path.hasPrefix("/Volumes/")
    }
}

#if !DEVENV_CLI
@MainActor
final class DevEnvSkillController: ObservableObject {
    @Published private(set) var autoSyncOnLaunch: Bool
    @Published private(set) var report: SkillInstallationReport
    @Published private(set) var lastError: String?
    @Published private(set) var isBusy = false

    private let installer: DevEnvSkillInstaller
    private let defaults: UserDefaults
    private var inFlightCount = 0
    private var latestGeneration: UInt64 = 0
    private var tailTask: Task<Void, Never>?

    init(
        installer: DevEnvSkillInstaller = DevEnvSkillInstaller(),
        defaults: UserDefaults = .standard
    ) {
        self.installer = installer
        self.defaults = defaults
        let stored = defaults.object(forKey: DevEnvSkillConfiguration.autoSyncDefaultsKey) as? Bool
        self.autoSyncOnLaunch = stored ?? DevEnvSkillConfiguration.defaultAutoSync
        self.report = installer.placeholderReport()
    }

    func setAutoSyncOnLaunch(_ enabled: Bool) {
        autoSyncOnLaunch = enabled
        defaults.set(enabled, forKey: DevEnvSkillConfiguration.autoSyncDefaultsKey)
    }

    func autoSyncIfEnabled() {
        if autoSyncOnLaunch {
            sync(force: false)
        } else {
            refresh()
        }
    }

    func refresh() {
        _ = enqueueOperation { installer in
            .success(installer.inspect())
        }
    }

    func sync(force: Bool) {
        _ = enqueueOperation { installer in
            do {
                return .success(try installer.sync(force: force))
            } catch {
                return .failure(error)
            }
        }
    }

    func uninstall(force: Bool = false) {
        _ = enqueueOperation { installer in
            do {
                return .success(try installer.uninstall(force: force))
            } catch {
                return .failure(error)
            }
        }
    }

    func refreshAsync() async {
        await enqueueOperation { installer in
            .success(installer.inspect())
        }.value
    }

    func syncAsync(force: Bool) async {
        await enqueueOperation { installer in
            do {
                return .success(try installer.sync(force: force))
            } catch {
                return .failure(error)
            }
        }.value
    }

    func uninstallAsync(force: Bool = false) async {
        await enqueueOperation { installer in
            do {
                return .success(try installer.uninstall(force: force))
            } catch {
                return .failure(error)
            }
        }.value
    }

    func waitUntilIdle() async {
        while let currentTail = tailTask {
            await currentTail.value
            if inFlightCount == 0 {
                break
            }
        }
    }

    /// Serializes all filesystem/hash operations in FIFO order while keeping `isBusy`
    /// accurate across overlapping requests and guarding state updates with a monotonic generation.
    @discardableResult
    private func enqueueOperation(
        _ work: @escaping @Sendable (DevEnvSkillInstaller) -> Result<SkillInstallationReport, Error>
    ) -> Task<Void, Never> {
        let previousTail = tailTask
        let installer = self.installer
        inFlightCount += 1
        isBusy = true
        latestGeneration &+= 1
        let generation = latestGeneration

        let task = Task { [weak self] in
            if let previousTail {
                await previousTail.value
            }
            let outcome: (result: Result<SkillInstallationReport, Error>, fallbackReport: SkillInstallationReport?) = await Task.detached(priority: .utility) {
                let result = work(installer)
                if case .failure = result {
                    return (result, installer.inspect())
                }
                return (result, nil)
            }.value

            guard let self else { return }
            if generation == self.latestGeneration {
                switch outcome.result {
                case let .success(updated):
                    self.report = updated
                    self.lastError = nil
                case let .failure(error):
                    self.lastError = error.localizedDescription
                    if let fallback = outcome.fallbackReport {
                        self.report = fallback
                    }
                }
            }
            self.inFlightCount = max(self.inFlightCount - 1, 0)
            self.isBusy = self.inFlightCount > 0
        }
        tailTask = task
        return task
    }
}
#endif
