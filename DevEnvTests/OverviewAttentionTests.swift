import Foundation
import XCTest
@testable import DevEnv

final class OverviewAttentionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    func testRunFailuresAreUniqueAndNormalStopsAreIgnored() {
        let failed = run(id: "failed", state: .exited(1), failure: "退出码 1", failureAt: now.addingTimeInterval(-10))
        let normal = run(id: "normal", state: .exited(0))
        let stopped = run(id: "stopped", state: .stopped(15))
        let result = project(runs: [failed, normal, stopped])

        XCTAssertEqual(result.runs.map(\.id), ["failed"])
        XCTAssertEqual(result.items.map(\.kind), [.runFailure])
        XCTAssertEqual(result.items.first?.id, "run-failure:failed")
    }

    func testSameDirectoryRunFailuresKeepRunIdentity() {
        let first = run(
            id: "first",
            projectID: "api-record",
            projectPath: "/tmp/active",
            state: .exited(1),
            failure: "退出码 1",
            failureAt: now.addingTimeInterval(-1)
        )
        let second = run(
            id: "second",
            projectID: "worker-record",
            projectPath: "/tmp/active",
            state: .exited(1),
            failure: "退出码 1",
            failureAt: now.addingTimeInterval(-1)
        )

        let result = project(runs: [second, first])

        XCTAssertEqual(result.runs.map(\.id), ["first", "second"])
        XCTAssertEqual(result.items.filter { $0.kind == .runFailure }.map(\.id), ["run-failure:first", "run-failure:second"])
    }

    func testRunEvidenceIncludesReadyShellsWithUnknownOwnership() {
        let unknown = run(id: "unknown", state: .running, ownedProcessIDs: nil)
        let ready = run(id: "ready", state: .ready, ownedProcessIDs: nil)
        let starting = run(id: "starting", state: .starting, ownedProcessIDs: nil)
        let owned = run(id: "owned", state: .running, ownedProcessIDs: [42])
        let result = project(runs: [unknown, ready, starting, owned])

        XCTAssertEqual(Set(result.items.filter { $0.kind == .runEvidence }.map(\.id)), ["run-evidence:unknown", "run-evidence:ready"])
    }

    func testIndependentRunsKeepRunRisksWithoutProjectRequirementRisks() {
        let failed = run(
            id: "failed",
            projectID: nil,
            state: .exited(1),
            failure: "退出码 1",
            failureAt: now.addingTimeInterval(-10)
        )
        let exposed = run(id: "exposed", projectID: nil, state: .running, ownedProcessIDs: nil)
        let listening = run(id: "listening", projectID: nil, state: .ready, ownedProcessIDs: [42])
        let service = LocalServiceSnapshot(processName: "independent", pid: 42, bindings: [
            ListenerBinding(address: "0.0.0.0", port: 8080, family: .ipv4)
        ])

        let result = project(snapshot: makeSnapshot(localServices: [service]), runs: [failed, exposed, listening])

        XCTAssertEqual(result.items.map(\.kind), [.runFailure, .runEvidence, .exposedPort])
        XCTAssertFalse(result.items.contains { $0.kind == .projectRequirement || $0.kind == .projectRequirementsEvidence })
    }

    func testFreshnessThresholdsAreStrictlyGreaterThan60SecondsAnd24Hours() {
        let snapshot = makeSnapshot(scannedAt: now.addingTimeInterval(-24 * 60 * 60))
        let atBoundary = project(snapshot: snapshot, dynamicRefreshedAt: now.addingTimeInterval(-60))
        XCTAssertTrue(atBoundary.items.isEmpty)

        let stale = project(
            snapshot: makeSnapshot(scannedAt: now.addingTimeInterval(-24 * 60 * 60 - 1)),
            dynamicRefreshedAt: now.addingTimeInterval(-61)
        )
        XCTAssertEqual(stale.items.filter { $0.kind == .refresh }.map(\.id), ["dynamic-status-stale", "environment-snapshot-stale"])
    }

    func testExposedPortsExcludeLoopbackAndDeduplicateBindings() {
        let binding = ListenerBinding(address: "0.0.0.0", port: 8080, family: .ipv4)
        let runInput = run(id: "run", state: .running, ownedProcessIDs: [42])
        let services = [
            LocalServiceSnapshot(processName: "app", pid: 42, bindings: [
                ListenerBinding(address: "127.0.0.1", port: 3000, family: .ipv4), binding, binding
            ])
        ]
        let result = project(snapshot: makeSnapshot(localServices: services), runs: [runInput])

        let exposure = try! XCTUnwrap(result.items.first { $0.kind == .exposedPort })
        XCTAssertEqual(exposure.detail, "监听地址：0.0.0.0:8080")
    }

    func testLowDiskWarningUses20GBThreshold() {
        let atBoundary = project(snapshot: makeSnapshot(diskFreeBytes: 20 * 1_024 * 1_024 * 1_024))
        XCTAssertFalse(atBoundary.items.contains { $0.kind == .disk })

        let low = project(snapshot: makeSnapshot(diskFreeBytes: 20 * 1_024 * 1_024 * 1_024 - 1))
        XCTAssertEqual(low.items.filter { $0.kind == .disk }.count, 1)
    }

    func testItemsSortByRiskThenNewestWithinKindAndUntimedLast() {
        let newer = run(id: "new", state: .exited(1), failure: "new", failureAt: now.addingTimeInterval(-1))
        let older = run(id: "old", state: .exited(1), failure: "old", failureAt: now.addingTimeInterval(-10))
        let result = project(runs: [older, newer], scanError: "scan")
        XCTAssertEqual(result.items.map(\.id), ["run-failure:new", "run-failure:old", "environment-scan-failed"])
    }

    private func project(
        snapshot: MachineSnapshot? = nil,
        runs: [OverviewAttentionRunInput] = [],
        scanError: String? = nil,
        dynamicRefreshedAt: Date? = nil
    ) -> OverviewAttentionResult {
        OverviewAttention.project(OverviewAttentionInput(
            snapshot: snapshot ?? makeSnapshot(),
            runs: runs,
            scanError: scanError,
            dynamicRefreshError: nil,
            dynamicStatusRefreshedAt: dynamicRefreshedAt
        ), now: now)
    }

    private func run(
        id: String,
        projectID: String? = "/tmp/project",
        projectPath: String? = nil,
        workspaceID: String = Workspace.defaultWorkspace.id,
        state: ProjectRunSessionState,
        ownedProcessIDs: Set<Int32>? = [],
        failure: String? = nil,
        failureAt: Date? = nil
    ) -> OverviewAttentionRunInput {
        let project = projectID.map { ProjectRecord(id: $0, path: projectPath ?? $0, workspaceID: workspaceID) }
        return OverviewAttentionRunInput(
            configuration: ProjectRunConfiguration(id: id, projectID: projectID, name: id, command: "run", workingDirectory: projectID ?? "/tmp", workspaceID: workspaceID),
            project: project, state: state, lastSuccessfulCommand: nil, startedAt: now.addingTimeInterval(-120),
            failureMessage: failure, failureAt: failureAt, ownedProcessIDs: ownedProcessIDs,
            physicalMemoryBytes: nil, repositoryState: .nonGit
        )
    }

    private func makeSnapshot(
        scannedAt: Date? = nil,
        localServices: [LocalServiceSnapshot] = [],
        runtimes: [RuntimeSnapshot] = [],
        diskFreeBytes: UInt64? = nil
    ) -> MachineSnapshot {
        MachineSnapshot(
            schemaVersion: MachineSnapshot.currentSchemaVersion,
            scannedAt: scannedAt ?? Date(timeIntervalSince1970: 2_000_000_000),
            system: SystemSnapshot(macOSVersion: "15", build: nil, architecture: "arm64", hostName: "test", memoryBytes: nil, diskTotalBytes: nil, diskFreeBytes: diskFreeBytes),
            localServices: localServices,
            machineToolSearchPath: MachineToolSearchPathSnapshot(entries: [], source: .appProcessFallback),
            runtimes: runtimes,
            databaseInstallationOverviews: [], homebrew: HomebrewSnapshot(executable: nil, version: nil, available: false, error: nil),
            packageManagers: [], terminalApplications: [], shellInstallations: [],
            gitCLI: GitCLISnapshot(executable: nil, version: nil, state: .unavailable), gitLFS: nil,
            userGitConfiguration: nil, gitSigningConfiguration: nil, gitCredentialHelpers: nil,
            githubAuthenticationConfiguration: GitHubAuthenticationConfigurationSnapshot(cliState: .unavailable, gitProtocol: nil, localConfigurationExists: false, ghTokenExists: false, githubTokenExists: false), issues: []
        )
    }
}
