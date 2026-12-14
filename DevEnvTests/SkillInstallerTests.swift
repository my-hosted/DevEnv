import Foundation
import XCTest
@testable import DevEnv

final class SkillInstallerTests: XCTestCase {
    private func makeFixtureRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("devenv-skill-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makeBundledSkill(in root: URL, content: String = "---\nname: devenv\ndescription: test\n---\n# DevEnv\n") throws -> URL {
        let dir = root.appendingPathComponent("bundle/skills/devenv", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(content.utf8).write(to: dir.appendingPathComponent("SKILL.md"))
        return dir
    }

    private func makeFakeCLIBinary(in root: URL, relativePath: String = "Apps/DevEnv.app/Contents/Helpers/devenv") throws -> URL {
        let file = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }

    func testFreshInstallWritesSkillMetadataAgentSymlinksAndCLILink() throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".gemini/antigravity", isDirectory: true), withIntermediateDirectories: true)

        let bundleSkill = try makeBundledSkill(in: root)
        let cliBinary = try makeFakeCLIBinary(in: root)
        let installer = DevEnvSkillInstaller(
            homeDirectory: home,
            bundleSkillDirectory: bundleSkill,
            cliExecutableURL: cliBinary,
            bundledVersion: "0.2.10",
            bundledBuild: "16"
        )

        XCTAssertEqual(installer.inspect().primaryState, .notInstalled)

        let report = try installer.sync(force: false)
        XCTAssertEqual(report.primaryState, .upToDate)
        XCTAssertEqual(report.installedVersion, "0.2.10")
        XCTAssertEqual(report.installedBuild, "16")
        XCTAssertFalse(report.hasAnyConflict)

        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".agents/skills/devenv/SKILL.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".agents/skills/devenv/.devenv-managed.json").path))

        // Only existing agent roots should receive symlinks; absent ones must NOT be created.
        XCTAssertEqual(report.agentLinks.first(where: { $0.id == "claude" })?.state, .linked)
        XCTAssertEqual(report.agentLinks.first(where: { $0.id == "antigravity" })?.state, .linked)
        XCTAssertEqual(report.agentLinks.first(where: { $0.id == "codex" })?.state, .notDetected)
        XCTAssertEqual(report.agentLinks.first(where: { $0.id == "cursor" })?.state, .notDetected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".cursor").path))

        XCTAssertEqual(report.cliLink.state, .linked)
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: home.appendingPathComponent(".local/bin/devenv").path),
            cliBinary.standardizedFileURL.path
        )
    }

    func testAutoUpgradeUpdatesUnmodifiedManagedSkill() throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let v1Bundle = try makeBundledSkill(in: root.appendingPathComponent("v1"), content: "---\nname: devenv\ndescription: v1\n---\n# v1\n")
        let cliBinary = try makeFakeCLIBinary(in: root)
        let installerV1 = DevEnvSkillInstaller(
            homeDirectory: home,
            bundleSkillDirectory: v1Bundle,
            cliExecutableURL: cliBinary,
            bundledVersion: "0.2.9",
            bundledBuild: "15"
        )
        _ = try installerV1.sync(force: false)

        let v2Bundle = try makeBundledSkill(in: root.appendingPathComponent("v2"), content: "---\nname: devenv\ndescription: v2\n---\n# v2\n")
        let installerV2 = DevEnvSkillInstaller(
            homeDirectory: home,
            bundleSkillDirectory: v2Bundle,
            cliExecutableURL: cliBinary,
            bundledVersion: "0.2.10",
            bundledBuild: "16"
        )
        XCTAssertEqual(installerV2.inspect().primaryState, .updateAvailable)

        let updated = try installerV2.sync(force: false)
        XCTAssertEqual(updated.primaryState, .upToDate)
        XCTAssertEqual(updated.installedVersion, "0.2.10")
        let diskText = try String(contentsOf: home.appendingPathComponent(".agents/skills/devenv/SKILL.md"), encoding: .utf8)
        XCTAssertTrue(diskText.contains("# v2"))
    }

    func testLocalModificationSkipsOverwriteAndAllowsForceOverwrite() throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let bundle = try makeBundledSkill(in: root, content: "---\nname: devenv\ndescription: bundled\n---\n# Bundled\n")
        let installer = DevEnvSkillInstaller(
            homeDirectory: home,
            bundleSkillDirectory: bundle,
            cliExecutableURL: nil,
            bundledVersion: "0.2.10",
            bundledBuild: "16"
        )
        _ = try installer.sync(force: false)

        let skillFile = home.appendingPathComponent(".agents/skills/devenv/SKILL.md")
        try Data("# User customized content\n".utf8).write(to: skillFile)

        XCTAssertEqual(installer.inspect().primaryState, .locallyModified)

        let skipped = try installer.sync(force: false)
        XCTAssertEqual(skipped.primaryState, .locallyModified)
        XCTAssertTrue(skipped.hasAnyConflict)
        XCTAssertEqual(try String(contentsOf: skillFile, encoding: .utf8), "# User customized content\n")

        let forced = try installer.sync(force: true)
        XCTAssertEqual(forced.primaryState, .upToDate)
        XCTAssertFalse(forced.hasAnyConflict)
        XCTAssertTrue(try String(contentsOf: skillFile, encoding: .utf8).contains("# Bundled"))
    }

    func testUnmanagedConflictSkipsOverwriteAndRefusesNonForceUninstall() throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("home", isDirectory: true)
        let unmanagedDir = home.appendingPathComponent(".agents/skills/devenv", isDirectory: true)
        try FileManager.default.createDirectory(at: unmanagedDir, withIntermediateDirectories: true)
        let customFile = unmanagedDir.appendingPathComponent("SKILL.md")
        try Data("# Handcrafted skill\n".utf8).write(to: customFile)

        let bundle = try makeBundledSkill(in: root)
        let installer = DevEnvSkillInstaller(
            homeDirectory: home,
            bundleSkillDirectory: bundle,
            cliExecutableURL: nil,
            bundledVersion: "0.2.10",
            bundledBuild: "16"
        )

        XCTAssertEqual(installer.inspect().primaryState, .unmanagedConflict)
        let skipped = try installer.sync(force: false)
        XCTAssertEqual(skipped.primaryState, .unmanagedConflict)
        XCTAssertEqual(try String(contentsOf: customFile, encoding: .utf8), "# Handcrafted skill\n")

        XCTAssertThrowsError(try installer.uninstall(force: false))
        XCTAssertTrue(FileManager.default.fileExists(atPath: customFile.path))

        let forced = try installer.sync(force: true)
        XCTAssertEqual(forced.primaryState, .upToDate)
    }

    func testUnmanagedConflictDoesNotCreateAgentSymlinksWithoutForce() throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude", isDirectory: true), withIntermediateDirectories: true)
        let unmanagedDir = home.appendingPathComponent(".agents/skills/devenv", isDirectory: true)
        try FileManager.default.createDirectory(at: unmanagedDir, withIntermediateDirectories: true)
        try Data("# Handcrafted\n".utf8).write(to: unmanagedDir.appendingPathComponent("SKILL.md"))

        let bundle = try makeBundledSkill(in: root)
        let installer = DevEnvSkillInstaller(
            homeDirectory: home,
            bundleSkillDirectory: bundle,
            cliExecutableURL: nil,
            bundledVersion: "0.2.10",
            bundledBuild: "16"
        )

        let skipped = try installer.sync(force: false)
        XCTAssertEqual(skipped.primaryState, .unmanagedConflict)
        XCTAssertEqual(skipped.agentLinks.first(where: { $0.id == "claude" })?.state, .missing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/skills/devenv").path))
    }

    func testLocallyModifiedSkillRefusesNonForceUninstallAndHandlesSymlinkSafely() throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let bundle = try makeBundledSkill(in: root)
        let installer = DevEnvSkillInstaller(
            homeDirectory: home,
            bundleSkillDirectory: bundle,
            cliExecutableURL: nil,
            bundledVersion: "0.2.10",
            bundledBuild: "16"
        )
        _ = try installer.sync(force: false)

        // Modify SKILL.md and also place a broken symlink inside the managed directory
        let skillFile = home.appendingPathComponent(".agents/skills/devenv/SKILL.md")
        try Data("# Edited by user\n".utf8).write(to: skillFile)
        let brokenLink = home.appendingPathComponent(".agents/skills/devenv/dangling-link")
        try FileManager.default.createSymbolicLink(atPath: brokenLink.path, withDestinationPath: "/nonexistent/fifo-or-file")

        XCTAssertEqual(installer.inspect().primaryState, .locallyModified)
        XCTAssertThrowsError(try installer.uninstall(force: false))
        XCTAssertTrue(FileManager.default.fileExists(atPath: skillFile.path))

        let forced = try installer.uninstall(force: true)
        XCTAssertEqual(forced.primaryState, .notInstalled)
    }

    func testCLILinkSkipsMountedDMGVolume() throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let bundle = try makeBundledSkill(in: root)
        let mountedVolumeCLI = URL(fileURLWithPath: "/Volumes/DevEnv/DevEnv.app/Contents/Helpers/devenv")

        let installer = DevEnvSkillInstaller(
            homeDirectory: home,
            bundleSkillDirectory: bundle,
            cliExecutableURL: mountedVolumeCLI,
            bundledVersion: "0.2.10",
            bundledBuild: "16"
        )

        let report = try installer.sync(force: false)
        XCTAssertEqual(report.primaryState, .upToDate)
        XCTAssertEqual(report.cliLink.state, .skippedMountedVolume)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".local/bin/devenv").path))
    }

    @MainActor
    func testSkillControllerRunsSyncOffMainThread() async throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let bundle = try makeBundledSkill(in: root)
        let installer = DevEnvSkillInstaller(
            homeDirectory: home,
            bundleSkillDirectory: bundle,
            cliExecutableURL: nil,
            bundledVersion: "0.2.10",
            bundledBuild: "16"
        )
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "DevEnvSkillControllerTests.\(UUID().uuidString)"))
        let controller = DevEnvSkillController(installer: installer, defaults: defaults)
        XCTAssertTrue(controller.autoSyncOnLaunch)
        await controller.syncAsync(force: false)
        XCTAssertEqual(controller.report.primaryState, .upToDate)
        XCTAssertNil(controller.lastError)
    }

    @MainActor
    func testSkillControllerSerializesOverlappingRefreshAndSyncWithoutStaleOverwrite() async throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude", isDirectory: true), withIntermediateDirectories: true)
        let bundle = try makeBundledSkill(in: root)
        let cliBinary = try makeFakeCLIBinary(in: root)
        let installer = DevEnvSkillInstaller(
            homeDirectory: home,
            bundleSkillDirectory: bundle,
            cliExecutableURL: cliBinary,
            bundledVersion: "0.2.10",
            bundledBuild: "16"
        )
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "DevEnvSkillOverlapTests.\(UUID().uuidString)"))
        let controller = DevEnvSkillController(installer: installer, defaults: defaults)

        // Fire overlapping refresh + sync + refresh concurrently (mimicking launch autoSync + opening Settings).
        controller.refresh()
        controller.sync(force: false)
        controller.refresh()
        XCTAssertTrue(controller.isBusy)

        await controller.waitUntilIdle()
        XCTAssertFalse(controller.isBusy)
        XCTAssertNil(controller.lastError)
        XCTAssertEqual(controller.report.primaryState, .upToDate)
        XCTAssertEqual(controller.report.agentLinks.first(where: { $0.id == "claude" })?.state, .linked)
        XCTAssertEqual(controller.report.cliLink.state, .linked)

        // Reverse overlapping sequence: uninstall + sync should end cleanly in .upToDate.
        controller.uninstall(force: false)
        controller.sync(force: false)
        await controller.waitUntilIdle()
        XCTAssertFalse(controller.isBusy)
        XCTAssertNil(controller.lastError)
        XCTAssertEqual(controller.report.primaryState, .upToDate)
    }

    func testAgentSymlinkConflictAndCLIConflictArePreservedWithoutForce() throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("home", isDirectory: true)
        let claudeConflict = home.appendingPathComponent(".claude/skills/devenv", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeConflict, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: claudeConflict.appendingPathComponent("SKILL.md"))

        let localBin = home.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: localBin, withIntermediateDirectories: true)
        let customCLI = localBin.appendingPathComponent("devenv")
        try Data("#!/bin/sh\necho custom\n".utf8).write(to: customCLI)

        let bundle = try makeBundledSkill(in: root)
        let cliBinary = try makeFakeCLIBinary(in: root)
        let installer = DevEnvSkillInstaller(
            homeDirectory: home,
            bundleSkillDirectory: bundle,
            cliExecutableURL: cliBinary,
            bundledVersion: "0.2.10",
            bundledBuild: "16"
        )

        let report = try installer.sync(force: false)
        XCTAssertEqual(report.primaryState, .upToDate)
        XCTAssertEqual(report.agentLinks.first(where: { $0.id == "claude" })?.state, .conflict)
        XCTAssertEqual(report.cliLink.state, .conflict)
        XCTAssertTrue(report.hasAnyConflict)
        XCTAssertEqual(try String(contentsOf: customCLI, encoding: .utf8), "#!/bin/sh\necho custom\n")

        // Uninstall must NOT remove unmanaged CLI file or conflicting agent directory.
        _ = try installer.uninstall(force: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: claudeConflict.appendingPathComponent("SKILL.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: customCLI.path))
    }

    func testUninstallRemovesOnlyManagedArtifactsAndPreservesSiblingSkills() throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("home", isDirectory: true)
        let siblingSkill = home.appendingPathComponent(".agents/skills/other-skill/SKILL.md")
        try FileManager.default.createDirectory(at: siblingSkill.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("# Other\n".utf8).write(to: siblingSkill)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude", isDirectory: true), withIntermediateDirectories: true)

        let bundle = try makeBundledSkill(in: root)
        let cliBinary = try makeFakeCLIBinary(in: root)
        let installer = DevEnvSkillInstaller(
            homeDirectory: home,
            bundleSkillDirectory: bundle,
            cliExecutableURL: cliBinary,
            bundledVersion: "0.2.10",
            bundledBuild: "16"
        )
        _ = try installer.sync(force: false)

        let afterUninstall = try installer.uninstall(force: false)
        XCTAssertEqual(afterUninstall.primaryState, .notInstalled)
        XCTAssertEqual(afterUninstall.agentLinks.first(where: { $0.id == "claude" })?.state, .missing)
        XCTAssertEqual(afterUninstall.cliLink.state, .missing)
        XCTAssertTrue(FileManager.default.fileExists(atPath: siblingSkill.path))
    }

    func testManagedRevisionBumpAutoUpgradesLegacyManagedSkillWithoutBreakingLocalEditProtection() throws {
        let root = try makeFixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let bundle = try makeBundledSkill(in: root, content: "---\nname: devenv\ndescription: rev2\n---\n# Rev2\n")
        let installer = DevEnvSkillInstaller(
            homeDirectory: home,
            bundleSkillDirectory: bundle,
            cliExecutableURL: nil,
            bundledVersion: "0.6.0",
            bundledBuild: "21"
        )
        _ = try installer.sync(force: false)

        // Simulate legacy revision 1 metadata (omitting managedSkillRevision) with identical appVersion/appBuild/hashes
        let metadataURL = home.appendingPathComponent(".agents/skills/devenv/.devenv-managed.json")
        let rawObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: metadataURL)) as? [String: Any])
        var legacyObj = rawObj
        legacyObj.removeValue(forKey: "managedSkillRevision")
        let legacyData = try JSONSerialization.data(withJSONObject: legacyObj, options: [.prettyPrinted, .sortedKeys])
        try legacyData.write(to: metadataURL)

        XCTAssertEqual(installer.inspect().primaryState, .updateAvailable, "缺少新托管 revision 的未修改目录应触发自动更新")
        let upgraded = try installer.sync(force: false)
        XCTAssertEqual(upgraded.primaryState, .upToDate)

        // Now verify legacy metadata + local manual modification STILL protects user edits
        try legacyData.write(to: metadataURL)
        let skillFile = home.appendingPathComponent(".agents/skills/devenv/SKILL.md")
        try Data("# Hand edited by user\n".utf8).write(to: skillFile)
        XCTAssertEqual(installer.inspect().primaryState, .locallyModified)
        let skipped = try installer.sync(force: false)
        XCTAssertEqual(skipped.primaryState, .locallyModified)
        XCTAssertEqual(try String(contentsOf: skillFile, encoding: .utf8), "# Hand edited by user\n")
    }
}
