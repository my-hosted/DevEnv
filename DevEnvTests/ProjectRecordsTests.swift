import Darwin
import XCTest
@testable import DevEnv

final class ProjectRecordsTests: XCTestCase {

    @MainActor
    func testWorkspaceMoveCombinationsPreserveIdentityAndOnlyCarryValidAssociations() throws {
        for moveProject in [true, false] {
            for includeRelated in [true, false] {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: root) }
                let target = Workspace(id: "target", name: "目标")
                let project = ProjectRecord(id: "project", path: root.path)
                let duplicate = ProjectRecord(id: "duplicate", path: root.path, workspaceID: target.id)
                let first = ProjectRunConfiguration(id: "first", projectID: project.id, name: "服务", command: "  serve\n", workingDirectory: "api")
                let disabled = ProjectRunConfiguration(id: "disabled", projectID: project.id, name: "服务", command: "worker", workingDirectory: "", isEnabled: false)
                let unrelated = ProjectRunConfiguration(id: "unrelated", projectID: duplicate.id, name: "服务", command: "other", workingDirectory: "", workspaceID: target.id)
                let standalone = ProjectRunConfiguration(id: "standalone", name: "独立", command: "pwd", workingDirectory: root.path)
                let store = ProjectRecordStore(fileURL: root.appendingPathComponent("records.json"))
                try store.save(ProjectRecordDocument(records: [project, duplicate], runConfigurations: [first, disabled, unrelated, standalone], workspaces: [.defaultWorkspace, target]))
                let model = ProjectsViewModel(store: store)
                let selection: WorkspaceMoveTarget = moveProject ? .project(project.id) : .configuration(first.id)
                XCTAssertTrue(model.move(selection, to: target.id, includingRelated: includeRelated))
                let loaded = try store.load()
                let movedFirst = try XCTUnwrap(loaded.runConfigurations.first { $0.id == first.id })
                let movedDisabled = try XCTUnwrap(loaded.runConfigurations.first { $0.id == disabled.id })
                XCTAssertEqual(loaded.selectedWorkspaceID, Workspace.defaultWorkspace.id)
                XCTAssertEqual(Set(loaded.records.map(\.id)), [project.id, duplicate.id])
                XCTAssertEqual(loaded.records.first { $0.id == project.id }?.workspaceID, moveProject || includeRelated ? target.id : project.workspaceID)
                XCTAssertEqual(movedFirst.workspaceID, !moveProject || includeRelated ? target.id : first.workspaceID)
                XCTAssertEqual(movedDisabled.workspaceID, includeRelated ? target.id : disabled.workspaceID)
                XCTAssertEqual(movedDisabled.isEnabled, false)
                XCTAssertEqual(movedFirst.name, first.name)
                XCTAssertEqual(movedFirst.command, first.command)
                XCTAssertEqual(movedFirst.projectID, project.id)
                XCTAssertEqual(movedFirst.deletedProjectPath, includeRelated ? nil : root.path)
                XCTAssertEqual(movedFirst.associatedProject(in: loaded.records)?.id, includeRelated ? project.id : nil)
                XCTAssertEqual(movedFirst.workingDirectory, includeRelated ? "api" : root.appendingPathComponent("api").path)
                XCTAssertEqual(loaded.runConfigurations.first { $0.id == unrelated.id }, unrelated)
                XCTAssertEqual(loaded.runConfigurations.first { $0.id == standalone.id }, standalone)
            }
        }
    }

    @MainActor
    func testSeparatedMovesStayInvalidUntilExplicitRelinkingAndFailedMovesRollback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
        }
        let target = Workspace(id: "target", name: "目标")
        let project = ProjectRecord(id: "project", path: root.path)
        let configuration = ProjectRunConfiguration(id: "run", projectID: project.id, name: "服务", command: "pwd", workingDirectory: "")
        let file = root.appendingPathComponent("records.json")
        let store = ProjectRecordStore(fileURL: file)
        try store.save(ProjectRecordDocument(records: [project], runConfigurations: [configuration], workspaces: [.defaultWorkspace, target]))
        let model = ProjectsViewModel(store: store)
        let original = model.document
        let originalData = try Data(contentsOf: file)
        XCTAssertFalse(model.move(.project(project.id), to: "missing", includingRelated: true))
        XCTAssertFalse(model.move(.configuration("missing"), to: target.id, includingRelated: true))
        XCTAssertFalse(model.move(.project(project.id), to: project.workspaceID, includingRelated: true))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        XCTAssertFalse(model.move(.project(project.id), to: target.id, includingRelated: true))
        XCTAssertEqual(model.document, original)
        XCTAssertEqual(try Data(contentsOf: file), originalData)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        XCTAssertTrue(model.move(.configuration(configuration.id), to: target.id, includingRelated: false))
        XCTAssertNil(model.document.moveContents(for: .configuration(configuration.id), includingRelated: true)?.project)
        XCTAssertTrue(model.move(.project(project.id), to: target.id, includingRelated: true))
        let reloaded = ProjectsViewModel(store: store)
        var invalid = try XCTUnwrap(reloaded.runConfigurations().first)
        XCTAssertNil(invalid.associatedProject(in: reloaded.records))
        XCTAssertTrue(reloaded.runConfigurations(projectID: project.id).isEmpty)
        XCTAssertTrue(reloaded.updateRunConfiguration(invalid, name: "改名", command: "pwd", workingDirectory: invalid.workingDirectory))
        invalid = try XCTUnwrap(reloaded.runConfigurations().first)
        XCTAssertNotNil(invalid.deletedProjectPath)
        XCTAssertTrue(reloaded.updateRunConfiguration(invalid, name: invalid.name, command: invalid.command, workingDirectory: invalid.workingDirectory, reassociateProject: true))
        let restored = try XCTUnwrap(try store.load().runConfigurations.first)
        XCTAssertNil(restored.deletedProjectPath)
        XCTAssertEqual(restored.associatedProject(in: reloaded.records)?.id, project.id)
        XCTAssertEqual(restored.workingDirectory, root.path)
    }

    func testVersionFiveMigratesToDefaultWorkspaceAndInvalidOwnershipNeverOverwritesStore() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("records.json")
        let legacy = Data(#"""
        {"schemaVersion":5,"records":[{"id":"project","title":"API","path":"/Projects/app","firstDiscoveredAt":"1970-01-01T00:01:40Z","lastDiscoveredAt":"1970-01-01T00:01:40Z","isNew":false}],"ignoredProjects":[{"path":"/Projects/ignored","ignoredAt":"1970-01-01T00:01:40Z"}],"runConfigurations":[{"id":"run","projectID":"project","name":"API","command":"  serve\n","workingDirectory":"api","sourceIdentity":"api/package.json#scripts.dev","isEnabled":false}],"trustedProjectRoots":[]}
        """#.utf8)
        try legacy.write(to: file)
        let store = ProjectRecordStore(fileURL: file)
        let migrated = try store.load()
        XCTAssertEqual(migrated.schemaVersion, ProjectRecordDocument.currentSchemaVersion)
        XCTAssertEqual(migrated.workspaces, [Workspace.defaultWorkspace])
        XCTAssertEqual(migrated.records.first?.id, "project")
        XCTAssertEqual(migrated.records.first?.workspaceID, Workspace.defaultWorkspace.id)
        XCTAssertEqual(migrated.runConfigurations.first?.workspaceID, Workspace.defaultWorkspace.id)
        XCTAssertEqual(migrated.runConfigurations.first?.projectID, "project")
        XCTAssertEqual(migrated.runConfigurations.first?.command, "  serve\n")
        XCTAssertEqual(migrated.runConfigurations.first?.workingDirectory, "api")
        XCTAssertEqual(migrated.runConfigurations.first?.isEnabled, false)
        XCTAssertEqual(try store.load(), migrated)

        let valid = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertNil(valid["ignoredProjects"])
        XCTAssertNil(valid["trustedProjectRoots"])
        for field in ["records", "runConfigurations"] {
            for workspaceID: String? in [nil, "unknown"] {
                var object = valid
                var rows = try XCTUnwrap(object[field] as? [[String: Any]])
                rows[0]["workspaceID"] = workspaceID
                object[field] = rows
                let corrupt = try JSONSerialization.data(withJSONObject: object)
                try corrupt.write(to: file)
                XCTAssertThrowsError(try store.load())
                XCTAssertEqual(try Data(contentsOf: file), corrupt)
            }
        }
        var crossWorkspace = valid
        crossWorkspace["workspaces"] = [["id": "default", "name": "默认工作区"], ["id": "other", "name": "其他"]]
        var runs = try XCTUnwrap(crossWorkspace["runConfigurations"] as? [[String: Any]])
        runs[0]["workspaceID"] = "other"
        crossWorkspace["runConfigurations"] = runs
        let corrupt = try JSONSerialization.data(withJSONObject: crossWorkspace)
        try corrupt.write(to: file)
        XCTAssertThrowsError(try store.load())
        XCTAssertEqual(try Data(contentsOf: file), corrupt)
    }

    @MainActor
    func testWorkspaceProjectAndConfigurationOwnershipStayIsolated() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: root.appendingPathComponent("records.json"))
        let model = ProjectsViewModel(store: store)
        let firstWorkspace = model.currentWorkspace.id
        model.addDirect([root])
        model.addDirect([root])
        let first = try XCTUnwrap(model.workspaceRecords.first)
        let sibling = try XCTUnwrap(model.workspaceRecords.first { $0.id != first.id })
        let run = try XCTUnwrap(model.createRunConfiguration(projectID: first.id, name: "API", command: "serve", workingDirectory: "."))

        let secondWorkspace = try XCTUnwrap(model.createWorkspace(name: "第二工作区"))
        XCTAssertTrue(model.workspaceRecords.isEmpty)
        XCTAssertTrue(model.runConfigurations(workspaceID: secondWorkspace.id).isEmpty)
        XCTAssertNil(model.createRunConfiguration(projectID: first.id, name: "越界", command: "serve", workingDirectory: "."))

        model.addDirect([root])
        let second = try XCTUnwrap(model.workspaceRecords.first)
        XCTAssertNotEqual(second.id, first.id)
        XCTAssertNotEqual(second.id, sibling.id)
        let secondRun = try XCTUnwrap(model.createRunConfiguration(projectID: second.id, name: "服务", command: "serve", workingDirectory: "."))
        XCTAssertEqual(secondRun.workspaceID, secondWorkspace.id)
        XCTAssertEqual(run.workspaceID, firstWorkspace)

        let reloaded = try store.load()
        XCTAssertEqual(reloaded.runConfigurations, model.document.runConfigurations)
        XCTAssertEqual(reloaded.records.map(\.workspaceID), model.document.records.map(\.workspaceID))

        XCTAssertTrue(model.selectWorkspace(firstWorkspace))
        model.remove(first)
        XCTAssertEqual(model.workspaceRecords.map(\.id), [sibling.id])
        XCTAssertTrue(model.selectWorkspace(secondWorkspace.id))
        XCTAssertEqual(model.workspaceRecords.map(\.id), [second.id])
    }

    @MainActor
    func testWorkspacesPersistSelectionNamesAndRejectEmptyNamesWithSaveRollback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
        }
        let store = ProjectRecordStore(fileURL: root.appendingPathComponent("records.json"))
        let model = ProjectsViewModel(store: store)
        let defaultID = model.currentWorkspace.id
        XCTAssertNil(model.createWorkspace(name: " \n"))
        let workspace = try XCTUnwrap(model.createWorkspace(name: "  服务端  "))
        XCTAssertEqual(model.currentWorkspace.name, "服务端")
        XCTAssertNotEqual(workspace.id, defaultID)
        XCTAssertTrue(model.renameWorkspace(workspace.id, name: "API"))
        XCTAssertFalse(model.renameWorkspace(workspace.id, name: " "))
        let reloaded = ProjectsViewModel(store: store)
        XCTAssertEqual(reloaded.currentWorkspace.id, workspace.id)
        XCTAssertEqual(reloaded.currentWorkspace.name, "API")
        XCTAssertTrue(model.selectWorkspace(defaultID))
        let original = try Data(contentsOf: root.appendingPathComponent("records.json"))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        XCTAssertNil(model.createWorkspace(name: "不能保存"))
        XCTAssertFalse(model.renameWorkspace(defaultID, name: "不能保存"))
        XCTAssertFalse(model.selectWorkspace(workspace.id))
        XCTAssertEqual(model.currentWorkspace.id, defaultID)
        XCTAssertEqual(model.document.workspaces.count, 2)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("records.json")), original)
    }

    @MainActor
    func testExplicitSameDirectoryProjectsKeepIndependentPersistentIdentities() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: root.appendingPathComponent("records.json"))
        let model = ProjectsViewModel(store: store)
        model.addDirect([root])
        let first = try XCTUnwrap(model.records.first)
        model.addDirect([root])
        XCTAssertEqual(model.records.count, 2)
        XCTAssertEqual(Set(model.records.map(\.id)).count, 2)
        XCTAssertNotEqual(first.id, first.path)
        XCTAssertEqual(Set(try store.load().records.map(\.id)), Set(model.records.map(\.id)))
    }

    @MainActor
    func testSameDirectoryNamesAndRemovalAreRecordScoped() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let markerFile = root.appendingPathComponent("README.md")
        try Data("hello".utf8).write(to: markerFile)
        let store = ProjectRecordStore(fileURL: root.appendingPathComponent("records.json"))
        let model = ProjectsViewModel(store: store)
        model.addDirect([root])
        let first = try XCTUnwrap(model.records.first)
        model.addDirect([root])
        let second = try XCTUnwrap(model.records.first { $0.id != first.id })
        XCTAssertTrue(model.renameProject(first.id, title: "API"))
        XCTAssertTrue(model.renameProject(second.id, title: "Worker"))
        for _ in 0 ..< 100 where model.isRefreshingProjects {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.records.map(\.title), ["API", "Worker"])
        XCTAssertTrue(model.records.allSatisfy { $0.availability == .available })

        let firstRun = try XCTUnwrap(model.createRunConfiguration(projectID: first.id, name: "API Dev", command: "npm run dev", workingDirectory: "."))
        let secondRun = try XCTUnwrap(model.createRunConfiguration(projectID: second.id, name: "Worker Dev", command: "npm run worker", workingDirectory: "."))

        model.remove(first)
        XCTAssertEqual(model.records.map(\.id), [second.id])
        XCTAssertEqual(Set(model.runConfigurations().map(\.id)), [firstRun.id, secondRun.id])
        let retained = try XCTUnwrap(model.runConfigurations().first { $0.id == firstRun.id })
        XCTAssertEqual(retained.projectID, first.id)
        XCTAssertNil(retained.associatedProject(in: model.records))
        XCTAssertTrue(model.runConfigurations(projectID: first.id).isEmpty)
        XCTAssertEqual(try store.load().records.first?.title, "Worker")
        XCTAssertTrue(FileManager.default.fileExists(atPath: markerFile.path))
    }

    func testLegacyProjectAssociationsMigrateOnceWithoutChangingRunIntent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("records.json")
        try Data(#"""
        {"schemaVersion":4,"records":[{"path":"/Projects/app","firstDiscoveredAt":"1970-01-01T00:01:40Z","lastDiscoveredAt":"1970-01-01T00:03:20Z","isNew":false,"boundary":"explicit"}],"ignoredProjects":[],"runConfigurations":[{"id":"original-run","projectID":"/Projects/app","name":"API","command":"  npm run dev\n","workingDirectory":"services/api","sourceIdentity":"services/api/package.json#scripts.dev","isEnabled":false}],"trustedProjectRoots":["/Projects/app"]}
        """#.utf8).write(to: file)
        let store = ProjectRecordStore(fileURL: file)
        let migrated = try store.load()
        XCTAssertEqual(migrated.schemaVersion, ProjectRecordDocument.currentSchemaVersion)
        let project = try XCTUnwrap(migrated.records.first)
        let run = try XCTUnwrap(migrated.runConfigurations.first)
        XCTAssertNotEqual(project.id, project.path)
        XCTAssertEqual(project.title, "app")
        XCTAssertEqual(run.projectID, project.id)
        XCTAssertEqual(run.id, "original-run")
        XCTAssertEqual(run.command, "  npm run dev\n")
        XCTAssertEqual(run.workingDirectory, "services/api")
        XCTAssertFalse(run.isEnabled)
        XCTAssertEqual(try store.load(), migrated)
        let persisted = try String(contentsOf: file, encoding: .utf8)
        for removedKey in ["trustedProjectRoots", "ignoredProjects", "firstDiscoveredAt", "lastDiscoveredAt", "isNew", "boundary", "sourceIdentity", "sourceProjectID"] {
            XCTAssertFalse(persisted.contains("\"\(removedKey)\""), "迁移后的 v11 JSON 不得再包含废弃键 \(removedKey)")
        }
    }

    @MainActor
    func testProjectSaveAndMigrationFailuresPreserveOriginalData() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("records.json")
        let store = ProjectRecordStore(fileURL: file)
        let model = ProjectsViewModel(store: store)
        model.addDirect([root])
        let project = try XCTUnwrap(model.records.first)
        let original = try Data(contentsOf: file)
        XCTAssertFalse(model.renameProject(project.id, title: " \n"))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        XCTAssertFalse(model.renameProject(project.id, title: "Cannot save"))
        model.addDirect([root])
        XCTAssertEqual(model.records.map(\.id), [project.id])
        XCTAssertEqual(model.records.first?.title, project.title)
        XCTAssertNotNil(model.operationError)
        XCTAssertEqual(try Data(contentsOf: file), original)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        let legacy = Data(#"{"schemaVersion":1,"records":[{"path":"/Projects/app","firstDiscoveredAt":"1970-01-01T00:01:40Z","lastDiscoveredAt":"1970-01-01T00:01:40Z","isNew":false}],"ignoredProjects":[]}"#.utf8)
        try legacy.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        XCTAssertThrowsError(try store.load())
        let blocked = ProjectsViewModel(store: store)
        XCTAssertTrue(blocked.mutationsArePaused)
        blocked.addDirect([root])
        XCTAssertEqual(try Data(contentsOf: file), legacy)
    }

    @MainActor
    func testCurrentSchemaRejectsMissingOrDuplicateProjectIdentityWithoutOverwriting() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("records.json")
        let store = ProjectRecordStore(fileURL: file)
        let record = ProjectRecord(path: "/Projects/app")
        try store.save(ProjectRecordDocument(records: [record]))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let valid = try XCTUnwrap((object["records"] as? [[String: Any]])?.first)
        var missingID = valid
        missingID.removeValue(forKey: "id")
        var missingTitle = valid
        missingTitle.removeValue(forKey: "title")
        for records in [[missingID], [missingTitle], [valid, valid]] {
            object["records"] = records
            let corrupt = try JSONSerialization.data(withJSONObject: object)
            try corrupt.write(to: file)
            XCTAssertThrowsError(try store.load())
            let model = ProjectsViewModel(store: store)
            model.addDirect([root])
            XCTAssertTrue(model.mutationsArePaused)
            XCTAssertEqual(try Data(contentsOf: file), corrupt)
        }
    }

    func testProjectRepositoryStateReadsBranchDetachedHeadAndWorktreeMarker() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = root.appendingPathComponent("repository")
        let nested = repository.appendingPathComponent("packages/app")
        let gitDirectory = repository.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: gitDirectory, withIntermediateDirectories: true)
        try Data("ref: refs/heads/feature/overview\n".utf8).write(to: gitDirectory.appendingPathComponent("HEAD"))

        XCTAssertEqual(ProjectRepositoryState.read(projectRoot: nested.path), .branch("feature/overview"))
        XCTAssertTrue(ProjectDiscovery().isGitRepository(nested.path))
        XCTAssertEqual(ProjectDiscovery().currentGitBranch(nested.path), "feature/overview")

        try Data("0123456789abcdef\n".utf8).write(to: gitDirectory.appendingPathComponent("HEAD"))
        XCTAssertEqual(ProjectRepositoryState.read(projectRoot: nested.path), .detached("01234567"))
        XCTAssertTrue(ProjectDiscovery().isGitRepository(nested.path))
        XCTAssertNil(ProjectDiscovery().currentGitBranch(nested.path))

        let worktree = root.appendingPathComponent("worktree")
        let worktreeGit = root.appendingPathComponent("worktree-git")
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: worktreeGit, withIntermediateDirectories: true)
        try Data("gitdir: ../worktree-git\n".utf8).write(to: worktree.appendingPathComponent(".git"))
        try Data("ref: refs/heads/develop\n".utf8).write(to: worktreeGit.appendingPathComponent("HEAD"))
        XCTAssertEqual(ProjectRepositoryState.read(projectRoot: worktree.path), .branch("develop"))
        XCTAssertEqual(ProjectRepositoryState.read(projectRoot: root.appendingPathComponent("plain").path), .nonGit)
    }

    func testRemovalPreservesDirectoryAndStaleAssociationAcrossReload() throws {
        let project = ProjectRecord(id: "project", path: "/Projects/app")
        let rootRun = ProjectRunConfiguration(id: "root", projectID: project.id, name: "根", command: "pwd", workingDirectory: "")
        let childRun = ProjectRunConfiguration(id: "child", projectID: project.id, name: "子", command: "pwd", workingDirectory: "api")
        var document = ProjectRecordDocument(records: [project], runConfigurations: [rootRun, childRun])

        let summary = document.remove(projectIDs: [project.id])
        XCTAssertEqual(summary, ProjectRemovalSummary(projectCount: 1))
        XCTAssertTrue(document.records.isEmpty)
        XCTAssertEqual(document.runConfigurations.map(\.workingDirectory), ["/Projects/app", "/Projects/app/api"])
        XCTAssertEqual(document.runConfigurations.map(\.deletedProjectPath), ["/Projects/app", "/Projects/app"])
        XCTAssertEqual(document.runConfigurations.map(\.deletedProjectTitle), ["app", "app"])
        XCTAssertTrue(document.runConfigurations.allSatisfy { $0.associatedProject(in: document.records) == nil })
    }

    func testProjectRecordStoreRoundTripsAndRecreatesCorruptStoreWithBackup() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("project-records.json")
        let store = ProjectRecordStore(fileURL: fileURL)
        var document = ProjectRecordDocument()
        document.addDirect(["/Projects/alpha"])

        try store.save(document)
        let restored = try store.load()

        XCTAssertEqual(restored.schemaVersion, ProjectRecordDocument.currentSchemaVersion)
        XCTAssertEqual(restored.records.first?.path, "/Projects/alpha")
        XCTAssertEqual(restored.records.first?.availability, .unknown)

        let corruptData = Data("not json".utf8)
        try corruptData.write(to: fileURL, options: .atomic)
        XCTAssertThrowsError(try store.load())
        XCTAssertEqual(try Data(contentsOf: fileURL), corruptData)

        let backupURL = try XCTUnwrap(store.recreatePreservingBackup())
        XCTAssertEqual(try Data(contentsOf: backupURL), corruptData)
        XCTAssertTrue(try store.load().records.isEmpty)
    }

    func testProjectRecordStoreRejectsIncompatibleOrIncompleteSchemaWithoutOverwritingIt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("project-records.json")
        let incompatible = Data("{\"schemaVersion\":99,\"records\":[]}".utf8)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try incompatible.write(to: fileURL)
        let store = ProjectRecordStore(fileURL: fileURL)

        XCTAssertThrowsError(try store.load())
        XCTAssertEqual(try Data(contentsOf: fileURL), incompatible)

        let incomplete = Data("{\"schemaVersion\":2,\"records\":[]}".utf8)
        try incomplete.write(to: fileURL)
        XCTAssertThrowsError(try store.load())
        XCTAssertEqual(try Data(contentsOf: fileURL), incomplete)
    }

    func testVersionOneStoreMigratesWithoutLosingProjectRecordsAndIgnoresLegacyFields() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("project-records.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"""
        {
          "schemaVersion": 1,
          "records": [{
            "path": "/Projects/alpha",
            "firstDiscoveredAt": "1970-01-01T00:01:40Z",
            "lastDiscoveredAt": "1970-01-01T00:01:40Z",
            "isNew": false,
            "boundary": "git"
          }],
          "ignoredProjects": [{
            "path": "/Projects/beta",
            "ignoredAt": "1970-01-01T00:03:20Z",
            "boundary": "manifest"
          }]
        }
        """#.utf8).write(to: fileURL)

        let document = try ProjectRecordStore(fileURL: fileURL).load()

        XCTAssertEqual(document.schemaVersion, ProjectRecordDocument.currentSchemaVersion)
        XCTAssertEqual(document.records.map(\.path), ["/Projects/alpha"])
        XCTAssertTrue(document.runConfigurations.isEmpty)
        let persistedText = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertFalse(persistedText.contains("\"ignoredProjects\""))
        XCTAssertFalse(persistedText.contains("\"firstDiscoveredAt\""))
    }

    func testVersionTwoStoreMigratesToCurrentSchema() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("project-records.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"""
        {
          "schemaVersion": 2,
          "records": [],
          "ignoredProjects": [],
          "runConfigurations": []
        }
        """#.utf8).write(to: fileURL)

        let document = try ProjectRecordStore(fileURL: fileURL).load()
        XCTAssertEqual(document.schemaVersion, ProjectRecordDocument.currentSchemaVersion)
    }

    @MainActor
    func testPublicRunConfigurationOperationsPersistFilterAndRollBackFailedSave() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let alpha = directory.appendingPathComponent("alpha")
        let beta = directory.appendingPathComponent("beta")
        let alphaScripts = alpha.appendingPathComponent("scripts")
        for project in [alphaScripts, beta] {
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        }
        let storageDirectory = directory.appendingPathComponent("storage")
        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        let fileURL = storageDirectory.appendingPathComponent("records.json")
        var document = ProjectRecordDocument()
        document.addDirect([alpha.path, beta.path])
        let store = ProjectRecordStore(fileURL: fileURL)
        try store.save(document)
        let model = ProjectsViewModel(store: store)

        let alphaRun = try XCTUnwrap(model.createRunConfiguration(
            projectID: try XCTUnwrap(model.records.first { $0.path == alpha.path }).id,
            name: "开发服务器",
            command: "  npm run dev\n",
            workingDirectory: "scripts"
        ))
        let betaRun = try XCTUnwrap(model.createRunConfiguration(
            projectID: try XCTUnwrap(model.records.first { $0.path == beta.path }).id,
            name: "测试",
            command: "swift test",
            workingDirectory: "."
        ))

        XCTAssertEqual(model.runConfigurations(projectID: try XCTUnwrap(model.records.first { $0.path == alpha.path }).id).map(\.id), [alphaRun.id])
        XCTAssertEqual(Set(model.runConfigurations().map(\.id)), [alphaRun.id, betaRun.id])
        XCTAssertEqual(alphaRun.command, "  npm run dev\n")
        XCTAssertTrue(model.updateRunConfiguration(
            alphaRun,
            name: "开发",
            command: "npm run start",
            workingDirectory: "scripts"
        ))
        let updated = try XCTUnwrap(model.runConfigurations(projectID: try XCTUnwrap(model.records.first { $0.path == alpha.path }).id).first)
        XCTAssertEqual(updated.id, alphaRun.id)
        XCTAssertEqual(updated.name, "开发")

        try FileManager.default.removeItem(at: alpha)
        XCTAssertTrue(model.updateRunConfiguration(
            updated,
            name: "开发（磁盘未挂载）",
            command: "npm run start -- --offline",
            workingDirectory: updated.workingDirectory
        ))
        let unavailableUpdated = try XCTUnwrap(model.runConfigurations(projectID: try XCTUnwrap(model.records.first { $0.path == alpha.path }).id).first)
        XCTAssertTrue(model.deleteSavedContent(configurationIDs: [betaRun.id], workspaceID: nil))
        XCTAssertEqual(try store.load().runConfigurations, [unavailableUpdated])

        try FileManager.default.createDirectory(at: alphaScripts, withIntermediateDirectories: true)
        let previousConfigurations = model.runConfigurations()
        try FileManager.default.removeItem(at: fileURL)
        try FileManager.default.removeItem(at: storageDirectory)
        try Data().write(to: storageDirectory)

        XCTAssertNil(model.createRunConfiguration(
            projectID: try XCTUnwrap(model.records.first { $0.path == alpha.path }).id,
            name: "不会保存",
            command: "false",
            workingDirectory: "."
        ))
        XCTAssertEqual(model.runConfigurations(), previousConfigurations)
        XCTAssertNotNil(model.operationError)
    }

    @MainActor
    func testRunConfigurationEnabledStateDefaultsToEnabledAndPersists() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("records.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"""
        {
          "schemaVersion": 3,
          "records": [],
          "ignoredProjects": [],
          "runConfigurations": [{
            "id": "run",
            "projectID": "project",
            "name": "开发服务器",
            "command": "npm run dev",
            "workingDirectory": ".",
            "sourceIdentity": null
          }],
          "trustedProjectRoots": []
        }
        """#.utf8).write(to: fileURL)
        let store = ProjectRecordStore(fileURL: fileURL)
        let model = ProjectsViewModel(store: store)
        let configuration = try XCTUnwrap(model.runConfigurations().first)

        XCTAssertTrue(configuration.isEnabled)
        XCTAssertTrue(model.setRunConfigurationEnabled(configuration, isEnabled: false))
        XCTAssertFalse(try XCTUnwrap(store.load().runConfigurations.first).isEnabled)
        XCTAssertTrue(model.setRunConfigurationEnabled(configuration, isEnabled: true))
        XCTAssertTrue(try XCTUnwrap(store.load().runConfigurations.first).isEnabled)
    }

    @MainActor
    func testRunConfigurationWebSettingsPersistAndLegacyDefaultsRemainSafe() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        let model = ProjectsViewModel(store: store)

        let created = try XCTUnwrap(model.createRunConfiguration(
            name: "网页服务", command: "npm run dev", workingDirectory: "",
            webURL: " https://localhost:3000 ", autoOpenWeb: true, autoOpenWebDelaySeconds: 90
        ))
        XCTAssertEqual(created.webURL, "https://localhost:3000")
        XCTAssertTrue(created.autoOpenWeb)
        XCTAssertEqual(created.autoOpenWebDelaySeconds, 60)

        let reloaded = try XCTUnwrap(store.load().runConfigurations.first)
        XCTAssertEqual(reloaded, created)
        XCTAssertNil(ProjectRunConfiguration(id: "legacy", name: "旧", command: "pwd", workingDirectory: "").webURL)
        XCTAssertFalse(ProjectRunConfiguration(id: "legacy", name: "旧", command: "pwd", workingDirectory: "").autoOpenWeb)
    }

    @MainActor
    func testRunConfigurationPreservesDirectoryIntentUntilExecution() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = directory.appendingPathComponent("project")
        let child = project.appendingPathComponent("Sources")
        let outside = directory.appendingPathComponent("outside")
        for item in [child, outside] {
            try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
        }
        try Data().write(to: project.appendingPathComponent("README.md"))
        try FileManager.default.createSymbolicLink(
            at: project.appendingPathComponent("inside-link"),
            withDestinationURL: child
        )
        try FileManager.default.createSymbolicLink(
            at: project.appendingPathComponent("escape-link"),
            withDestinationURL: outside
        )
        var document = ProjectRecordDocument()
        document.addDirect([project.path])
        try ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json")).save(document)
        let loadedModel = ProjectsViewModel(
            store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        )

        let rootRun = try XCTUnwrap(loadedModel.createRunConfiguration(
            projectID: try XCTUnwrap(loadedModel.records.first { $0.path == project.path }).id,
            name: "根目录",
            command: "true",
            workingDirectory: ""
        ))
        let childRun = try XCTUnwrap(loadedModel.createRunConfiguration(
            projectID: try XCTUnwrap(loadedModel.records.first { $0.path == project.path }).id,
            name: "子目录",
            command: "true",
            workingDirectory: "inside-link"
        ))

        XCTAssertEqual(rootRun.workingDirectory, "")
        XCTAssertEqual(childRun.workingDirectory, "inside-link")
        try FileManager.default.removeItem(at: project.appendingPathComponent("inside-link"))
        try FileManager.default.removeItem(at: child)
        try FileManager.default.createSymbolicLink(at: child, withDestinationURL: outside)
        XCTAssertTrue(loadedModel.updateRunConfiguration(
            childRun,
            name: "保留工作目录意图",
            command: "true",
            workingDirectory: childRun.workingDirectory
        ))
        for path in [
            outside.path,
            "../outside",
            "Sources/../Sources",
            "missing",
            "README.md",
            "escape-link",
        ] {
            XCTAssertNotNil(loadedModel.createRunConfiguration(
                projectID: try XCTUnwrap(loadedModel.records.first { $0.path == project.path }).id,
                name: path,
                command: "true",
                workingDirectory: path
            ))
        }
        XCTAssertEqual(loadedModel.runConfigurations().count, 8)
    }

    func testDirectProjectPathsResolveSymlinksAndDeduplicate() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("real-project")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let symlink = root.appendingPathComponent("link-project")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: target)

        let discovery = ProjectDiscovery()
        let canonical = discovery.canonicalPath(target)
        XCTAssertEqual(discovery.directProjectPaths([target, symlink]), [canonical])
    }

    @MainActor
    func testDirectAddRefreshesAvailabilityAndRepositoryStatesForAllRecords() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let existingURL = directory.appendingPathComponent("existing")
        let addedURL = directory.appendingPathComponent("added")
        let gitDir = addedURL.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: existingURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try Data("ref: refs/heads/develop\n".utf8).write(to: gitDir.appendingPathComponent("HEAD"))

        let fileURL = directory.appendingPathComponent("project-records.json")
        let store = ProjectRecordStore(fileURL: fileURL)
        let discovery = ProjectDiscovery()
        var document = ProjectRecordDocument()
        document.addDirect(discovery.directProjectPaths([existingURL]))
        try store.save(document)
        let model = ProjectsViewModel(store: store)

        model.addDirect([addedURL])
        for _ in 0 ..< 100 where model.isRefreshingProjects {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(model.records.map(\.availability), [.available, .available])
        let existingRecord = try XCTUnwrap(model.records.first { $0.path == discovery.canonicalPath(existingURL) })
        let addedRecord = try XCTUnwrap(model.records.first { $0.path == discovery.canonicalPath(addedURL) })
        XCTAssertEqual(model.repositoryState(for: existingRecord), .nonGit)
        XCTAssertEqual(model.repositoryState(for: addedRecord), .branch("develop"))

        // Unavailable directory updates availability and resets repository state to .unknown.
        try FileManager.default.removeItem(at: addedURL)
        model.refreshProjects()
        for _ in 0 ..< 100 where model.isRefreshingProjects {
            try await Task.sleep(for: .milliseconds(10))
        }
        let refreshedAdded = try XCTUnwrap(model.records.first { $0.id == addedRecord.id })
        XCTAssertTrue(refreshedAdded.availability.isUnavailable)
        XCTAssertEqual(model.repositoryState(for: refreshedAdded), .unknown)
    }

    @MainActor
    func testRemovingRecordWhileItRefreshesDoesNotLeakRepositoryState() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let model = ProjectsViewModel(
            store: ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        )

        model.addDirect([project])
        model.remove(try XCTUnwrap(model.records.first))
        for _ in 0 ..< 100 where model.isRefreshingProjects {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertTrue(model.repositoryStates.isEmpty)
        XCTAssertTrue(model.records.isEmpty)
    }

    @MainActor
    func testCorruptStorePausesViewModelMutationsUntilConfirmedRecreation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("project-records.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let corruptData = Data("broken".utf8)
        try corruptData.write(to: fileURL)
        let projectURL = directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectURL, withIntermediateDirectories: true)
        let model = ProjectsViewModel(store: ProjectRecordStore(fileURL: fileURL))

        model.addDirect([projectURL])

        XCTAssertTrue(model.mutationsArePaused)
        XCTAssertTrue(model.records.isEmpty)
        XCTAssertEqual(try Data(contentsOf: fileURL), corruptData)

        model.recreateStore()
        model.addDirect([projectURL])
        XCTAssertFalse(model.mutationsArePaused)
        XCTAssertEqual(model.records.count, 1)
    }

    @MainActor
    func testFailedBatchRemovalSaveRollsBackDocument() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("records.json")
        let store = ProjectRecordStore(fileURL: fileURL)
        var document = ProjectRecordDocument()
        document.addDirect(["/Projects/alpha", "/Projects/beta"])
        try store.save(document)
        let model = ProjectsViewModel(store: store)
        let previousDocument = model.document
        try FileManager.default.removeItem(at: directory)
        try Data().write(to: directory)

        let result = model.remove(projectIDs: [model.records[0].id])

        XCTAssertNil(result)
        XCTAssertEqual(model.document, previousDocument)
        XCTAssertNotNil(model.operationError)
    }

    @MainActor
    func testProjectSearchMatchesTitleAndPathWithoutChangingListOrder() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let alpha = directory.appendingPathComponent("Alpha")
        let beta = directory.appendingPathComponent("nested/beta")
        try FileManager.default.createDirectory(at: alpha, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: beta, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        var document = ProjectRecordDocument()
        document.addDirect([beta.path, alpha.path])
        try store.save(document)
        let model = ProjectsViewModel(store: store)

        model.refreshProjects()
        for _ in 0 ..< 100 where model.isRefreshingProjects {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(model.records(matching: "ALP").map(\.title), ["Alpha"])
        XCTAssertEqual(model.records(matching: "nested").map(\.title), ["beta"])
        XCTAssertEqual(model.records(matching: "beta nested").map(\.title), ["beta"])
        XCTAssertEqual(model.records(matching: "  nested   BETA ").map(\.title), ["beta"])
        XCTAssertTrue(model.records(matching: "Alpha nested").isEmpty)
        XCTAssertEqual(model.records(matching: "").map(\.title), ["Alpha", "beta"])
        _ = try XCTUnwrap(model.createWorkspace(name: "Other"))
        XCTAssertTrue(model.records(matching: "").isEmpty)
    }

    // MARK: - RunTileOrder

    private func tileConfiguration(_ id: String) -> ProjectRunConfiguration {
        ProjectRunConfiguration(id: id, name: id, command: "run", workingDirectory: ".")
    }

    func testRunTileOrderKeepsStoredOrderAndAppendsUnseenConfigurations() {
        let visible = [tileConfiguration("a"), tileConfiguration("b"), tileConfiguration("c"), tileConfiguration("d")]
        // "c" appears first via the stored order; "d" is not stored yet and is appended afterwards.
        let arranged = RunTileOrder.arrange(visible, storedOrder: ["c", "a", "stale"])
        XCTAssertEqual(arranged.map(\.id), ["c", "a", "b", "d"])
    }

    func testRunTileOrderMovingInsertsBeforeTargetInBothDirections() {
        XCTAssertEqual(RunTileOrder.moving("a", before: "c", in: ["a", "b", "c", "d"]), ["b", "a", "c", "d"])
        XCTAssertEqual(RunTileOrder.moving("d", before: "b", in: ["a", "b", "c", "d"]), ["a", "d", "b", "c"])
        XCTAssertEqual(RunTileOrder.moving("a", before: "a", in: ["a", "b"]), ["a", "b"])
        XCTAssertEqual(RunTileOrder.moving("x", before: "a", in: ["a", "b"]), ["a", "b"])
    }

    func testRunTileOrderMovingHonorsDropSide() {
        let order = ["a", "b", "c", "d"]
        XCTAssertEqual(RunTileOrder.moving("a", to: "c", after: false, in: order), ["b", "a", "c", "d"])
        XCTAssertEqual(RunTileOrder.moving("a", to: "c", after: true, in: order), ["b", "c", "a", "d"])
        XCTAssertEqual(RunTileOrder.moving("d", to: "b", after: true, in: order), ["a", "b", "d", "c"])
        // Dropping after the last card is how a card reaches the end.
        XCTAssertEqual(RunTileOrder.moving("a", to: "d", after: true, in: order), ["b", "c", "d", "a"])
    }

    func testRunTileOrderDeletionKeepsRemainingRelativeOrder() {
        let storedOrder = ["c", "a", "b"]
        // "a" is deleted: only the surviving configurations remain, in their previous relative order.
        let remaining = [tileConfiguration("b"), tileConfiguration("c")]
        XCTAssertEqual(RunTileOrder.arrange(remaining, storedOrder: storedOrder).map(\.id), ["c", "b"])
        XCTAssertEqual(RunTileOrder.pruning(storedOrder, to: ["b", "c"]), ["c", "b"])
    }

    @MainActor
    func testProjectEnvironmentInjectionPersistsTrimsAndClears() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectPath = directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectPath, withIntermediateDirectories: true)
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        var document = ProjectRecordDocument()
        document.addDirect([projectPath.path])
        try store.save(document)
        let model = ProjectsViewModel(store: store)
        let project = try XCTUnwrap(model.records.first { $0.path == projectPath.path })

        XCTAssertTrue(model.updateProjectEnvironmentInjection(project.id, command: "  source .env\n"))
        let saved = try XCTUnwrap(store.load().records.first)
        XCTAssertEqual(saved.environmentInjectionCommand, "source .env")
        XCTAssertEqual(saved.normalizedEnvironmentInjectionCommand, "source .env")

        XCTAssertTrue(model.updateProjectEnvironmentInjection(project.id, command: "   \n"))
        XCTAssertNil(try XCTUnwrap(store.load().records.first).environmentInjectionCommand)

        XCTAssertFalse(model.updateProjectEnvironmentInjection(project.id, command: "echo hi\u{0}"))
        XCTAssertNil(try XCTUnwrap(store.load().records.first).environmentInjectionCommand)
    }

    func testVersionEightDocumentWithoutEnvironmentInjectionDecodesAsUnset() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("records.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"""
        {
          "schemaVersion": 8,
          "records": [{
            "id": "project",
            "workspaceID": "default",
            "title": "App",
            "path": "/Projects/app",
            "firstDiscoveredAt": "1970-01-01T00:01:40Z",
            "lastDiscoveredAt": "1970-01-01T00:01:40Z",
            "isNew": false,
            "boundary": "manifest"
          }],
          "ignoredProjects": [],
          "runConfigurations": [],
          "workspaces": [{"id": "default", "name": "默认工作区"}],
          "selectedWorkspaceID": "default"
        }
        """#.utf8).write(to: fileURL)

        let document = try ProjectRecordStore(fileURL: fileURL).load()
        XCTAssertEqual(document.schemaVersion, ProjectRecordDocument.currentSchemaVersion)
        XCTAssertNil(document.records.first?.environmentInjectionCommand)
    }

    func testVersionNineAndTenDocumentsMigrateToElevenAndRejectFutureSchema() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("records.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"""
        {
          "schemaVersion": 9,
          "records": [{
            "id": "proj-v9",
            "workspaceID": "default",
            "title": "Portal",
            "path": "/Projects/portal",
            "firstDiscoveredAt": "1970-01-01T00:01:40Z",
            "lastDiscoveredAt": "1970-01-01T00:01:40Z",
            "isNew": true,
            "boundary": "git",
            "environmentInjectionCommand": "source .env.dev"
          }],
          "ignoredProjects": [{
            "path": "/Projects/ignored",
            "ignoredAt": "1970-01-01T00:01:40Z",
            "boundary": "manifest",
            "workspaceID": "default"
          }],
          "runConfigurations": [{
            "id": "cfg-v9",
            "workspaceID": "default",
            "projectID": "proj-v9",
            "name": "Web Dev",
            "command": "npm run dev",
            "workingDirectory": "/tmp",
            "webURL": "http://localhost:3000",
            "autoOpenWeb": false,
            "autoOpenWebDelaySeconds": 2,
            "sourceIdentity": "package.json#scripts.dev",
            "sourceProjectID": "proj-v9",
            "isEnabled": true
          }],
          "workspaces": [{"id": "default", "name": "默认工作区"}],
          "selectedWorkspaceID": "default"
        }
        """#.utf8).write(to: fileURL)

        let store = ProjectRecordStore(fileURL: fileURL)
        let migrated = try store.load()
        XCTAssertEqual(migrated.schemaVersion, 11)
        XCTAssertEqual(migrated.records.first?.id, "proj-v9")
        XCTAssertEqual(migrated.records.first?.environmentInjectionCommand, "source .env.dev")
        XCTAssertEqual(migrated.runConfigurations.first?.id, "cfg-v9")
        XCTAssertEqual(migrated.workspaces.first?.accounts, [])

        // Persisted file should be upgraded cleanly to schemaVersion 11 without deprecated keys.
        let persistedText = try String(contentsOf: fileURL, encoding: .utf8)
        for removedKey in ["ignoredProjects", "firstDiscoveredAt", "lastDiscoveredAt", "isNew", "boundary", "sourceIdentity", "sourceProjectID"] {
            XCTAssertFalse(persistedText.contains("\"\(removedKey)\""), "v11 文件不应包含废弃字段 \(removedKey)")
        }

        let reloaded = try store.load()
        XCTAssertEqual(reloaded.schemaVersion, 11)
        XCTAssertEqual(reloaded.workspaces.first?.accounts, [])

        // Clean v10 document migrates losslessly to v11 while preserving workspace accounts.
        let v10URL = directory.appendingPathComponent("v10.json")
        try Data(#"""
        {
          "schemaVersion": 10,
          "records": [{
            "id": "proj-v10",
            "workspaceID": "default",
            "title": "API",
            "path": "/Projects/api",
            "firstDiscoveredAt": "2026-01-01T00:00:00Z",
            "lastDiscoveredAt": "2026-01-02T00:00:00Z",
            "isNew": false,
            "boundary": "explicit",
            "environmentInjectionCommand": "source .env"
          }],
          "ignoredProjects": [],
          "runConfigurations": [],
          "workspaces": [{
            "id": "default",
            "name": "默认工作区",
            "accounts": [{
              "id": "acc-1",
              "label": "管理员",
              "username": "admin",
              "password": "secret",
              "isDefault": true
            }]
          }],
          "selectedWorkspaceID": "default"
        }
        """#.utf8).write(to: v10URL)
        let migratedV10 = try ProjectRecordStore(fileURL: v10URL).load()
        XCTAssertEqual(migratedV10.schemaVersion, 11)
        XCTAssertEqual(migratedV10.records.first?.title, "API")
        XCTAssertEqual(migratedV10.records.first?.environmentInjectionCommand, "source .env")
        XCTAssertEqual(migratedV10.workspaces.first?.accounts.first?.username, "admin")
        XCTAssertEqual(migratedV10.workspaces.first?.accounts.first?.password, "secret")
        XCTAssertFalse(try String(contentsOf: v10URL, encoding: .utf8).contains("\"ignoredProjects\""))

        // Future schema (v12) must be rejected with incompatibleSchema without overwriting.
        let futureURL = directory.appendingPathComponent("future.json")
        let futureBytes = Data(#"{"schemaVersion":12,"records":[],"runConfigurations":[],"workspaces":[],"selectedWorkspaceID":""}"#.utf8)
        try futureBytes.write(to: futureURL)
        XCTAssertThrowsError(try ProjectRecordStore(fileURL: futureURL).load()) { error in
            guard case ProjectRecordStoreError.incompatibleSchema(12) = error else {
                return XCTFail("期望 incompatibleSchema(12)，实际为 \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: futureURL), futureBytes)
    }

    func testLegacyVersionTenConfigurationAccountsLiftToWorkspaceAndRewriteCleanlyAsV11() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("devenv-legacy-v10-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("project-records.json")

        let legacyJSON = #"""
        {
          "schemaVersion": 10,
          "records": [],
          "ignoredProjects": [],
          "workspaces": [
            {"id": "ws-juhang", "name": "巨航"},
            {"id": "default", "name": "默认工作区"}
          ],
          "selectedWorkspaceID": "ws-juhang",
          "runConfigurations": [
            {
              "id": "cfg-backend",
              "workspaceID": "ws-juhang",
              "name": "巨航 web 后端",
              "command": "npm run dev",
              "workingDirectory": "/tmp",
              "webURL": "http://localhost:8080",
              "autoOpenWeb": false,
              "autoOpenWebDelaySeconds": 2,
              "isEnabled": true,
              "accounts": [
                {
                  "id": "acc-shared-id",
                  "label": "管理员",
                  "username": "juhang_admin",
                  "password": "  pass-123  ",
                  "note": "验证码 8888",
                  "isDefault": true
                }
              ]
            },
            {
              "id": "cfg-frontend",
              "workspaceID": "ws-juhang",
              "name": "巨航 web 前端",
              "command": "vite",
              "workingDirectory": "/tmp",
              "webURL": "http://localhost:5173",
              "autoOpenWeb": false,
              "autoOpenWebDelaySeconds": 2,
              "isEnabled": true,
              "accounts": [
                {
                  "id": "acc-shared-id",
                  "label": "普通用户",
                  "username": "juhang_user",
                  "password": "user-pass",
                  "loginURL": "http://localhost:5173/login",
                  "isDefault": true
                }
              ]
            },
            {
              "id": "cfg-default",
              "workspaceID": "default",
              "name": "Other",
              "command": "echo ok",
              "workingDirectory": "/tmp",
              "autoOpenWeb": false,
              "autoOpenWebDelaySeconds": 2,
              "isEnabled": true,
              "accounts": []
            }
          ]
        }
        """#
        try Data(legacyJSON.utf8).write(to: fileURL)

        let store = ProjectRecordStore(fileURL: fileURL)
        let migrated = try store.load()
        XCTAssertEqual(migrated.schemaVersion, 11)

        let juhang = try XCTUnwrap(migrated.workspaces.first(where: { $0.id == "ws-juhang" }))
        XCTAssertEqual(juhang.accounts.count, 2)
        XCTAssertEqual(juhang.accounts[0].id, "acc-shared-id")
        XCTAssertEqual(juhang.accounts[0].username, "juhang_admin")
        XCTAssertEqual(juhang.accounts[0].password, "  pass-123  ")
        XCTAssertNil(juhang.accounts[0].loginURL, "迁移不得强行把配置 webURL 回填到 account.loginURL")
        XCTAssertEqual(juhang.accounts[0].note, "验证码 8888")
        XCTAssertTrue(juhang.accounts[0].isDefault)

        XCTAssertNotEqual(juhang.accounts[1].id, "acc-shared-id", "跨配置合并时冲突 ID 必须重新生成")
        XCTAssertEqual(juhang.accounts[1].username, "juhang_user")
        XCTAssertEqual(juhang.accounts[1].loginURL, "http://localhost:5173/login")
        XCTAssertFalse(juhang.accounts[1].isDefault, "工作区内合并后最多保留 1 个默认账号")

        let defaultWS = try XCTUnwrap(migrated.workspaces.first(where: { $0.id == "default" }))
        XCTAssertTrue(defaultWS.accounts.isEmpty)

        // Verify disk file was atomically rewritten cleanly as v11 with workspace.accounts and without legacy keys.
        let persistedData = try Data(contentsOf: fileURL)
        let jsonObject = try XCTUnwrap(JSONSerialization.jsonObject(with: persistedData) as? [String: Any])
        XCTAssertEqual(jsonObject["schemaVersion"] as? Int, 11)
        XCTAssertNil(jsonObject["ignoredProjects"])
        let persistedConfigs = try XCTUnwrap(jsonObject["runConfigurations"] as? [[String: Any]])
        XCTAssertTrue(persistedConfigs.allSatisfy { $0["accounts"] == nil }, "回写后的运行配置不得再包含旧配置级 accounts 字段")
        let persistedWorkspaces = try XCTUnwrap(jsonObject["workspaces"] as? [[String: Any]])
        let persistedJuhang = try XCTUnwrap(persistedWorkspaces.first(where: { ($0["id"] as? String) == "ws-juhang" }))
        let persistedAccounts = try XCTUnwrap(persistedJuhang["accounts"] as? [[String: Any]])
        XCTAssertEqual(persistedAccounts.count, 2)

        var fileStat = stat()
        XCTAssertEqual(lstat(fileURL.path, &fileStat), 0)
        XCTAssertEqual(fileStat.st_mode & 0o777, 0o600)

        // Corrupt legacy v10 account must fail with .corrupt without overwriting original file.
        let corruptURL = directory.appendingPathComponent("corrupt-legacy-v10.json")
        let corruptBytes = Data(#"""
        {
          "schemaVersion": 10,
          "records": [],
          "ignoredProjects": [],
          "workspaces": [{"id": "default", "name": "默认工作区"}],
          "selectedWorkspaceID": "default",
          "runConfigurations": [{
            "id": "cfg-bad",
            "workspaceID": "default",
            "name": "Bad",
            "command": "echo ok",
            "workingDirectory": "/tmp",
            "accounts": [{"id": "acc-1", "username": "   ", "isDefault": false}]
          }]
        }
        """#.utf8)
        try corruptBytes.write(to: corruptURL)
        XCTAssertThrowsError(try ProjectRecordStore(fileURL: corruptURL).load())
        XCTAssertEqual(try Data(contentsOf: corruptURL), corruptBytes, "损坏的旧 v10 文件绝不得被覆写")
    }

    func testLegacyVersionTenLiftingDeduplicatesSameIDSameContentAndPreservesDifferentContent() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("devenv-legacy-dedup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("project-records.json")

        let legacyJSON = #"""
        {
          "schemaVersion": 10,
          "records": [],
          "ignoredProjects": [],
          "workspaces": [
            {
              "id": "ws-dedup",
              "name": "同ID去重",
              "accounts": [
                {
                  "id": "acc-same",
                  "label": "管理员",
                  "username": "admin@dedup.local",
                  "password": "same-password",
                  "loginURL": "http://localhost:3000/login",
                  "note": "验证码 1111",
                  "isDefault": false
                }
              ]
            },
            {
              "id": "ws-diff",
              "name": "同ID不同内容"
            }
          ],
          "selectedWorkspaceID": "ws-dedup",
          "runConfigurations": [
            {
              "id": "cfg-dedup-1",
              "workspaceID": "ws-dedup",
              "name": "Web 1",
              "command": "npm run dev",
              "workingDirectory": "/tmp",
              "accounts": [
                {
                  "id": "acc-same",
                  "label": "管理员",
                  "username": "admin@dedup.local",
                  "password": "same-password",
                  "loginURL": "http://localhost:3000/login",
                  "note": "验证码 1111",
                  "isDefault": true
                }
              ]
            },
            {
              "id": "cfg-dedup-2",
              "workspaceID": "ws-dedup",
              "name": "Web 2",
              "command": "npm run dev",
              "workingDirectory": "/tmp",
              "accounts": [
                {
                  "id": "acc-same",
                  "label": "管理员",
                  "username": "admin@dedup.local",
                  "password": "same-password",
                  "loginURL": "http://localhost:3000/login",
                  "note": "验证码 1111",
                  "isDefault": false
                }
              ]
            },
            {
              "id": "cfg-diff-1",
              "workspaceID": "ws-diff",
              "name": "Diff 1",
              "command": "npm run dev",
              "workingDirectory": "/tmp",
              "accounts": [
                {
                  "id": "acc-collide",
                  "label": "角色A",
                  "username": "user-a",
                  "password": "pass-a",
                  "isDefault": true
                }
              ]
            },
            {
              "id": "cfg-diff-2",
              "workspaceID": "ws-diff",
              "name": "Diff 2",
              "command": "npm run dev",
              "workingDirectory": "/tmp",
              "accounts": [
                {
                  "id": "acc-collide",
                  "label": "角色B",
                  "username": "user-b",
                  "password": "pass-b",
                  "isDefault": true
                }
              ]
            }
          ]
        }
        """#
        try Data(legacyJSON.utf8).write(to: fileURL)

        let migrated = try ProjectRecordStore(fileURL: fileURL).load()
        XCTAssertEqual(migrated.schemaVersion, 11)
        let wsDedup = try XCTUnwrap(migrated.workspaces.first(where: { $0.id == "ws-dedup" }))
        XCTAssertEqual(wsDedup.accounts.count, 1, "同 ID 同内容账号应去重仅保留 1 条")
        XCTAssertEqual(wsDedup.accounts[0].id, "acc-same")
        XCTAssertTrue(wsDedup.accounts[0].isDefault)

        let wsDiff = try XCTUnwrap(migrated.workspaces.first(where: { $0.id == "ws-diff" }))
        XCTAssertEqual(wsDiff.accounts.count, 2, "同 ID 不同内容账号应换新 ID 无损保留 2 条")
        XCTAssertEqual(wsDiff.accounts[0].id, "acc-collide")
        XCTAssertEqual(wsDiff.accounts[0].username, "user-a")
        XCTAssertTrue(wsDiff.accounts[0].isDefault)
        XCTAssertNotEqual(wsDiff.accounts[1].id, "acc-collide")
        XCTAssertEqual(wsDiff.accounts[1].username, "user-b")
        XCTAssertFalse(wsDiff.accounts[1].isDefault, "合并后工作区内最多保留 1 个默认账号")
    }

    func testStoreTightensDirectoryTo0700AndFilesAndBackupsTo0600() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("devenv-perm-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755]
        )
        let fileURL = directory.appendingPathComponent("project-records.json")
        let store = ProjectRecordStore(fileURL: fileURL)

        let account = WorkspaceAccount(
            label: "管理员",
            username: "admin@example.com",
            password: "  keep-spaces-pass  ",
            loginURL: "http://localhost:3000/admin/login",
            note: "验证码固定 123456",
            isDefault: true
        )
        let workspace = Workspace(id: Workspace.defaultWorkspace.id, name: Workspace.defaultWorkspace.name, accounts: [account])
        try store.save(ProjectRecordDocument(workspaces: [workspace], selectedWorkspaceID: workspace.id))

        var dirStat = stat()
        XCTAssertEqual(lstat(directory.path, &dirStat), 0)
        XCTAssertEqual(dirStat.st_mode & 0o777, 0o700, "数据目录权限必须收紧为 0700")

        var fileStat = stat()
        XCTAssertEqual(lstat(fileURL.path, &fileStat), 0)
        XCTAssertEqual(fileStat.st_mode & 0o777, 0o600, "project-records.json 权限必须收紧为 0600")

        // Widen permissions manually and verify load() tightens back to 0600.
        XCTAssertEqual(Darwin.chmod(fileURL.path, 0o644), 0)
        let loaded = try store.load()
        XCTAssertEqual(loaded.workspaces.first?.accounts.first?.password, "  keep-spaces-pass  ")
        XCTAssertEqual(lstat(fileURL.path, &fileStat), 0)
        XCTAssertEqual(fileStat.st_mode & 0o777, 0o600, "load() 应将已有数据文件收紧为 0600")

        // Verify recreatePreservingBackup() tightens both backup and recreated file to 0600.
        let backupURL = try XCTUnwrap(try store.recreatePreservingBackup())
        var backupStat = stat()
        XCTAssertEqual(lstat(backupURL.path, &backupStat), 0)
        XCTAssertEqual(backupStat.st_mode & 0o777, 0o600, "备份文件权限必须收紧为 0600")
        XCTAssertEqual(lstat(fileURL.path, &fileStat), 0)
        XCTAssertEqual(fileStat.st_mode & 0o777, 0o600, "重建后的文件权限必须为 0600")
    }

    @MainActor
    func testWorkspaceAccountNormalizationDefaultRuleMutationsAndMoveIsolation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ProjectRecordStore(fileURL: directory.appendingPathComponent("records.json"))
        let model = ProjectsViewModel(store: store)
        let defaultWSID = Workspace.defaultWorkspace.id

        // Multiple accounts marked isDefault -> only first keeps isDefault; whitespace trimmed except password; empty password -> nil.
        let acc1 = WorkspaceAccount(
            id: "acc-1",
            label: "  管理员  ",
            username: "  admin@test.com ",
            password: " secret-1 ",
            loginURL: "  http://localhost:3000/admin  ",
            note: "  租户码 demo ",
            isDefault: true
        )
        let acc2 = WorkspaceAccount(
            id: "acc-2",
            label: "   ",
            username: "13800138000",
            password: "",
            loginURL: "   ",
            note: "短信验证码固定 123456",
            isDefault: true
        )

        XCTAssertTrue(model.updateWorkspaceAccounts(defaultWSID, accounts: [acc1, acc2]))
        let savedAccounts = model.workspaceAccounts(workspaceID: defaultWSID)
        XCTAssertEqual(savedAccounts.count, 2)
        XCTAssertEqual(savedAccounts[0].label, "管理员")
        XCTAssertEqual(savedAccounts[0].username, "admin@test.com")
        XCTAssertEqual(savedAccounts[0].password, " secret-1 ")
        XCTAssertEqual(savedAccounts[0].loginURL, "http://localhost:3000/admin")
        XCTAssertEqual(savedAccounts[0].note, "租户码 demo")
        XCTAssertTrue(savedAccounts[0].isDefault)

        XCTAssertNil(savedAccounts[1].label)
        XCTAssertEqual(savedAccounts[1].displayTitle, "13800138000")
        XCTAssertNil(savedAccounts[1].password)
        XCTAssertFalse(savedAccounts[1].hasPassword)
        XCTAssertNil(savedAccounts[1].loginURL)
        XCTAssertFalse(savedAccounts[1].isDefault, "同一工作区内最多保留一个默认账号")
        XCTAssertEqual(model.currentWorkspace.preferredAccount?.id, "acc-1")

        // Setting a new default switches the unique default cleanly.
        XCTAssertTrue(model.setDefaultWorkspaceAccount(id: "acc-2", in: defaultWSID))
        XCTAssertEqual(model.currentWorkspace.preferredAccount?.id, "acc-2")
        XCTAssertFalse(model.workspaceAccounts(workspaceID: defaultWSID)[0].isDefault)
        XCTAssertTrue(model.workspaceAccounts(workspaceID: defaultWSID)[1].isDefault)

        // Upserting a new default account clears previous defaults.
        let acc3 = try XCTUnwrap(model.upsertWorkspaceAccount(
            WorkspaceAccount(id: "acc-3", label: "商家端", username: "merchant@test.com", password: "m1", isDefault: true),
            in: defaultWSID
        ))
        XCTAssertTrue(acc3.isDefault)
        XCTAssertEqual(model.workspaceAccounts(workspaceID: defaultWSID).filter(\.isDefault).map(\.id), ["acc-3"])

        // When no account is explicitly default, preferredAccount falls back to the first account.
        let noDefaultWorkspace = Workspace(
            id: "ws-fallback",
            name: "Fallback",
            accounts: [
                WorkspaceAccount(id: "first", username: "u1", isDefault: false),
                WorkspaceAccount(id: "second", username: "u2", isDefault: false),
            ]
        )
        XCTAssertEqual(noDefaultWorkspace.preferredAccount?.id, "first")

        // Invalid account (blank username or NUL byte) is rejected without mutating stored accounts.
        let beforeReject = model.workspaceAccounts(workspaceID: defaultWSID)
        XCTAssertFalse(model.updateWorkspaceAccounts(defaultWSID, accounts: [WorkspaceAccount(username: "   ")]))
        XCTAssertFalse(model.updateWorkspaceAccounts(defaultWSID, accounts: [WorkspaceAccount(username: "ok", password: "bad\u{0}pass")]))
        XCTAssertEqual(model.workspaceAccounts(workspaceID: defaultWSID), beforeReject)

        // Moving a run configuration to another workspace keeps accounts in their original workspace.
        let config = try XCTUnwrap(model.createRunConfiguration(
            name: "Portal",
            command: "npm run dev",
            workingDirectory: "/tmp",
            webURL: "http://localhost:3000"
        ))
        let secondWorkspace = try XCTUnwrap(model.createWorkspace(name: "Second", select: false))
        XCTAssertTrue(model.move(.configuration(config.id), to: secondWorkspace.id, includingRelated: false))
        XCTAssertEqual(model.workspaceAccounts(workspaceID: defaultWSID).count, 3)
        XCTAssertTrue(model.workspaceAccounts(workspaceID: secondWorkspace.id).isEmpty)

        // Deleting an account removes only that account.
        XCTAssertTrue(model.deleteWorkspaceAccount(id: "acc-3", in: defaultWSID))
        XCTAssertEqual(model.workspaceAccounts(workspaceID: defaultWSID).map(\.id), ["acc-1", "acc-2"])
    }

    // MARK: - DEC-006 Run Configuration Brand Inference

    func testRunConfigurationBrandInferenceFromCommandCoversAllSevenRuntimesAndFallbacks() {
        let cases: [(command: String, expectedID: String?, expectedAsset: String?)] = [
            ("npm run dev", "node", "RuntimeNodeLogo"),
            ("PORT=3000 NODE_ENV=development pnpm --filter web dev", "node", "RuntimeNodeLogo"),
            ("source .env && cd apps/web && vite --port 5173", "node", "RuntimeNodeLogo"),
            ("/opt/homebrew/bin/node20 server.js", "node", "RuntimeNodeLogo"),
            ("bun run dev", "node", "RuntimeNodeLogo"),
            ("yarn start", "node", "RuntimeNodeLogo"),
            ("uv run fastapi dev", "python", "RuntimePythonLogo"),
            (".venv/bin/uvicorn app.main:app --reload", "python", "RuntimePythonLogo"),
            ("dotenvx run -f .env.local -- python3.12 manage.py runserver", "python", "RuntimePythonLogo"),
            ("poetry run flask run", "python", "RuntimePythonLogo"),
            ("go run ./cmd/server", "go", "RuntimeGoLogo"),
            ("air -c .air.toml", "go", "RuntimeGoLogo"),
            ("./mvnw spring-boot:run", "java", "RuntimeJavaLogo"),
            ("./gradlew bootRun", "java", "RuntimeJavaLogo"),
            ("java -jar target/app.jar", "java", "RuntimeJavaLogo"),
            ("env RUST_LOG=debug cargo run --bin api", "rust", "RuntimeRustLogo"),
            ("bundle exec rails server -p 3000", "ruby", "RuntimeRubyLogo"),
            ("ruby3.3 app.rb", "ruby", "RuntimeRubyLogo"),
            ("openresty -p . -c nginx.conf", "lua", "RuntimeLuaLogo"),
            ("lua5.4 worker.lua", "lua", "RuntimeLuaLogo"),
            ("flutter run -d macos", "flutter", "RuntimeFlutterLogo"),
            ("swift run DevEnvCLI", "swift", "RuntimeSwiftLogo"),
            ("docker compose up", "docker", "RuntimeDockerLogo"),
            ("NODE_OPTIONS=--use-system-ca \\\nbun run dev -- --port 3061", "node", "RuntimeNodeLogo"),
            // Non-runtime or argument-only mentions must safely fall back to nil.
            ("redis-server --port 6379", nil, nil),
            ("echo node python cargo", nil, nil),
            ("   ", nil, nil),
        ]

        for entry in cases {
            XCTAssertEqual(
                devEnvRuntimeBrandID(forCommand: entry.command),
                entry.expectedID,
                "命令「\(entry.command)」推断结果不符合预期"
            )
            let config = ProjectRunConfiguration(
                name: "Test",
                command: entry.command,
                workingDirectory: "/tmp"
            )
            XCTAssertEqual(
                devEnvRunConfigurationBrand(config)?.assetName,
                entry.expectedAsset,
                "独立运行配置「\(entry.command)」品牌资产不符合预期"
            )
        }
    }

    func testProjectProfileInspectsStacksTopologiesAndCommandSuggestions() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("devenv-profile-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Node + Vite + Bun
        let viteDir = root.appendingPathComponent("vite-bun", isDirectory: true)
        try FileManager.default.createDirectory(at: viteDir, withIntermediateDirectories: true)
        try Data(#"{"dependencies":{"vite":"^6.0.0","vue":"^3.5.0"},"scripts":{"dev":"vite","build":"vite build"}}"#.utf8)
            .write(to: viteDir.appendingPathComponent("package.json"))
        try Data().write(to: viteDir.appendingPathComponent("bun.lock"))
        let viteProfile = ProjectProfile.inspect(projectRoot: viteDir.path)
        XCTAssertEqual(viteProfile.primaryRuntimeID, "node")
        XCTAssertEqual(viteProfile.packageManager, "Bun")
        XCTAssertTrue(viteProfile.frameworks.contains("Vite"))
        XCTAssertEqual(viteProfile.compactTags, ["Vite", "Vue"])
        XCTAssertEqual(viteProfile.suggestedCommands.first?.command, "bun run dev")

        // 2. Python + Flask + uv + ./scripts/dev_server.sh
        let pyDir = root.appendingPathComponent("flask-uv", isDirectory: true)
        let pyScripts = pyDir.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: pyScripts, withIntermediateDirectories: true)
        try Data("[project]\ndependencies = [\"flask>=3.0\"]\n".utf8)
            .write(to: pyDir.appendingPathComponent("pyproject.toml"))
        try Data().write(to: pyDir.appendingPathComponent("uv.lock"))
        try Data("#!/usr/bin/env bash\nuv run flask --app manage.py run\n".utf8)
            .write(to: pyScripts.appendingPathComponent("dev_server.sh"))
        try Data("from flask import Flask\n".utf8)
            .write(to: pyDir.appendingPathComponent("manage.py"))
        let pyProfile = ProjectProfile.inspect(projectRoot: pyDir.path)
        XCTAssertEqual(pyProfile.primaryRuntimeID, "python")
        XCTAssertEqual(pyProfile.packageManager, "uv")
        XCTAssertEqual(pyProfile.frameworks, ["Flask"])
        XCTAssertEqual(pyProfile.suggestedCommands.first?.command, "./scripts/dev_server.sh")

        // 3. 运行配置三级兜底：./scripts/dev_server.sh 通过 L2 脚本轻读识别为 python
        let scriptConfig = ProjectRunConfiguration(
            name: "API",
            command: "APP_PORT=3060 ./scripts/dev_server.sh",
            workingDirectory: "."
        )
        XCTAssertEqual(
            devEnvRuntimeBrandID(forConfiguration: scriptConfig, projectRoot: pyDir.path, projectProfile: nil),
            "python"
        )
        // L3: 命令本身无法识别、脚本不存在时，回退关联项目主运行时
        let unknownCmdConfig = ProjectRunConfiguration(
            name: "Custom",
            command: "custom-launcher --serve",
            workingDirectory: "."
        )
        XCTAssertEqual(
            devEnvRuntimeBrandID(forConfiguration: unknownCmdConfig, projectRoot: pyDir.path, projectProfile: pyProfile),
            "python"
        )

        // 4. Flutter
        let flutterDir = root.appendingPathComponent("flutter-app", isDirectory: true)
        try FileManager.default.createDirectory(at: flutterDir, withIntermediateDirectories: true)
        try Data("name: demo\ndependencies:\n  flutter:\n    sdk: flutter\n".utf8)
            .write(to: flutterDir.appendingPathComponent("pubspec.yaml"))
        let flutterProfile = ProjectProfile.inspect(projectRoot: flutterDir.path)
        XCTAssertEqual(flutterProfile.primaryRuntimeID, "flutter")
        XCTAssertEqual(flutterProfile.suggestedCommands.first?.command, "flutter run")

        // 5. 复合项目（根目录仅 Dockerfile，子目录含 backend + frontend）
        let multiDir = root.appendingPathComponent("personal-os", isDirectory: true)
        let backendDir = multiDir.appendingPathComponent("backend", isDirectory: true)
        let frontendDir = multiDir.appendingPathComponent("frontend", isDirectory: true)
        try FileManager.default.createDirectory(at: backendDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: frontendDir, withIntermediateDirectories: true)
        try Data("FROM alpine\n".utf8).write(to: multiDir.appendingPathComponent("Dockerfile"))
        try Data("fastapi\n".utf8).write(to: backendDir.appendingPathComponent("requirements.txt"))
        try Data(#"{"dependencies":{"next":"15.0.0"},"scripts":{"dev":"next dev"}}"#.utf8)
            .write(to: frontendDir.appendingPathComponent("package.json"))
        let multiProfile = ProjectProfile.inspect(projectRoot: multiDir.path)
        XCTAssertEqual(multiProfile.topology, .multiDirectory)
        XCTAssertEqual(multiProfile.subprojects.map(\.relativePath), ["backend", "frontend"])
        XCTAssertTrue(multiProfile.searchableTokens.contains("python"))
        XCTAssertTrue(multiProfile.searchableTokens.contains("node"))
    }
}
