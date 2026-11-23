import SwiftUI
import AppKit
import TemplateCore

extension AppModel {
    var selectedRecord: ProjectRecord? { library.projects.first { $0.id == selectedProject } }
    var filteredProjects: [ProjectRecord] {
        library.projects.filter {
            !$0.isPlanned && !hiddenLocations.contains($0.location.key) &&
            (formatFilter == "All formats" || $0.format == formatFilter) &&
            !excludedStages.contains(effectiveStage($0)) &&
            (search.isEmpty || $0.searchableText.localizedCaseInsensitiveContains(search) || deepMatches.contains($0.id))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedDescending }
    }
    /// Projects for the current board, planned ideas included, with the same format, location and search filters.
    var pipelineProjects: [ProjectRecord] {
        library.projects.filter {
            pipelineKind.includes(format: $0.format) && ($0.isPlanned || !hiddenLocations.contains($0.location.key)) &&
            (formatFilter == "All formats" || $0.format == formatFilter) &&
            (search.isEmpty || $0.searchableText.localizedCaseInsensitiveContains(search) || deepMatches.contains($0.id))
        }
    }
    /// A folder's existence is not evidence that its content was published.
    func effectiveStage(_ record: ProjectRecord) -> String {
        record.stage ?? (record.isPlanned ? library.stageList.first : "Unclassified") ?? "Unclassified"
    }
    /// Every stage across both boards, plus any stage a record still carries that is no longer configured.
    var visibleStages: [String] {
        let configured = library.allStages
        return configured + Set(library.projects.map(effectiveStage).filter { !configured.contains($0) }).sorted()
    }
    /// Columns of the current board: its configured stages, then any orphaned stage its records still use.
    var boardStages: [String] {
        let configured = library.stages(for: pipelineKind)
        let orphans = Set(library.projects.filter { pipelineKind.includes(format: $0.format) }.map(effectiveStage).filter { !configured.contains($0) })
        return configured + orphans.sorted()
    }
    /// Where one record can be moved: its own board's stages, keeping its current stage in the list if that is no longer configured.
    func moveTargets(for record: ProjectRecord) -> [String] {
        let configured = library.stages(for: PipelineKind.of(format: record.format))
        let current = effectiveStage(record)
        return configured.contains(current) ? configured : configured + [current]
    }
    func projects(in stage: String) -> [ProjectRecord] {
        let list = pipelineProjects.filter { effectiveStage($0) == stage }
        return list.sorted { a, b in
            if a.isPlanned != b.isPlanned { return a.isPlanned }
            return (a.numberValue ?? -1) > (b.numberValue ?? -1)
        }
    }
    /// Availability only. Nothing is indexed and the library is not saved.
    func inspectProject(_ record: ProjectRecord, findMoved: Bool = false) {
        Task { await inspect(record, findMoved: findMoved) }
    }
    /// The same check, awaitable. A newer inspection supersedes an older one's stored result, not its returned one.
    @discardableResult
    func inspect(_ record: ProjectRecord, findMoved: Bool = false, quietRelink: Bool = true) async -> ProjectInspection {
        inspectionRevision += 1; let revision = inspectionRevision
        let id = record.id
        let result = await Task.detached(priority: .userInitiated) { Catalogue.availability(record) }.value
        if inspectionRevision == revision { inspections[id] = result }
        if findMoved && !result.available && !record.isPlanned && inspectionRevision == revision { await searchForMoved(record, quietly: quietRelink) }
        return result
    }
    func selectProject() {
        guard let record = selectedRecord else { return }
        inspectProject(record, findMoved: true)
    }
    func scanLocation(_ url: URL? = nil) {
        guard let url = url ?? folderPanel(title: "Choose a folder containing projects") else { return }
        do { try runtime.requireWritable(url) } catch { self.error = error.localizedDescription; return }
        discoverProjects(root: url) { if case .success(let result) = $0 { self.showDiscovery(result) } }
    }
    func rescanLocation(_ location: CatalogueLocation) {
        discoverProjects(root: nil, saved: location, label: "Checking saved location") { if case .success(let result) = $0 { self.showDiscovery(result) } }
    }
    private func showDiscovery(_ result: DiscoveryResult) {
        discovery = result; discoverySelection = Set(result.projects.map(\.id)); discoveryPresented = true
    }
    /// Looks through a folder, or a saved location, for projects without moving anything. The sheet and control share it.
    func discoverProjects(root: URL?, saved: CatalogueLocation? = nil, label: String = "Looking for projects without moving files",
                          onFinish: @escaping (Result<DiscoveryResult, Error>) -> Void) {
        run(label, cancelNote: "Nothing was registered.") { token, progress in
            try Catalogue.discover(root: root ?? saved!.resolve(), cancellation: token, progress: progress)
        } completion: { onFinish(.success($0)) } failure: { onFinish(.failure(AppFailure($0))) }
    }
    func registerDiscovery() {
        guard let discovery else { return }
        attempt { try registerDiscovered(discovery, selecting: discoverySelection); discoveryPresented = false }
    }
    /// Registers the chosen discovered projects (all by default) and remembers the scanned location. Nothing on disk changes.
    func registerDiscovered(_ discovery: DiscoveryResult, selecting chosen: Set<UUID>? = nil) throws {
        try mutate { lib in
            lib.projects = Catalogue.merge(discovery.projects.filter { chosen?.contains($0.id) ?? true }, into: lib.projects)
            var locations = lib.locations ?? []
            if let index = locations.firstIndex(where: { $0.path == discovery.location.path }) { locations[index] = discovery.location }
            else { locations.append(discovery.location) }
            lib.locations = locations
        }
    }
    /// Each Mac keeps its own list, and iCloud carries a project folder made on another Mac but not its `Icon\r` files.
    /// When CreatorOS comes forward, add new folders in each format's destination, take their stage from the Finder tag
    /// the other Mac wrote, and put their folder icons back. Folders already listed are never touched.
    func adoptProjectsFromOtherMacs() {
        guard storeUsable, !busy, writer == nil, !runtime.isIsolated else { return }
        let roots = Set(library.presets.map(\.destination).filter { !$0.isEmpty && FileManager.default.fileExists(atPath: $0) })
        guard !roots.isEmpty else { return }
        run("Checking for projects from your other Macs", cancelNote: "Nothing was added.") { token, _ in
            roots.flatMap { root -> [(ProjectRecord, [String])] in
                guard let found = try? Catalogue.discover(root: URL(fileURLWithPath: root), cancellation: token) else { return [] }
                return found.projects.map { ($0, ((try? FinderTags.read(URL(fileURLWithPath: $0.path))) ?? []).map(\.name)) }
            }
        } completion: { found in
            var seen = Set(self.library.projects.map(\.path))
            let fresh = found.compactMap { item -> ProjectRecord? in
                var record = item.0
                guard seen.insert(record.path).inserted else { return nil }
                record.stage = item.1.first { self.library.stages(for: .of(format: record.format)).contains($0) }
                return record
            }
            if !fresh.isEmpty { self.status = "Added \(fresh.count) project\(fresh.count == 1 ? "" : "s") from your other Macs" }
            guard !fresh.isEmpty else { return }
            do { try self.mutate { $0.projects = Catalogue.merge(fresh, into: $0.projects) } }
            catch { self.error = error.localizedDescription; return }
            // After this run gives up the writer slot, restore icons one project at a time.
            Task { @MainActor in self.restoreMissingIcons(fresh) }
        }
    }
    private func restoreMissingIcons(_ records: [ProjectRecord]) {
        guard let record = records.first else { return }
        let rest = Array(records.dropFirst())
        let hasIcon = FileManager.default.fileExists(atPath: record.path + "/Icon\r")
        guard !hasIcon, let set = iconRestoreCandidates(for: record, format: record.format).first(where: \.available) else { return restoreMissingIcons(rest) }
        restoreIcons(record, format: record.format, setID: set.id) { _ in self.restoreMissingIcons(rest) }
    }
    func addExisting() {
        guard let url = folderPanel(title: "Add an existing project") else { return }
        do { try runtime.requireWritable(url) } catch { self.error = error.localizedDescription; return }
        registerExisting(url)
    }
    /// Registers one project folder made outside the app. Returns the library's record for it, new or already there.
    func registerExisting(_ url: URL, format: String? = nil, onFinish: ((Result<ProjectRecord, Error>) -> Void)? = nil) {
        run("Registering existing project", cancelNote: "Nothing was registered.") { token, _ in
            try token.check()
            return try ProjectRecord(url: url, format: format ?? Catalogue.inferredFormat(url))
        } completion: { record in
            do {
                try self.mutate { $0.projects = Catalogue.merge([record], into: $0.projects) }
                if let saved = self.library.projects.first(where: { $0.path == record.path }) { onFinish?(.success(saved)) }
                else { onFinish?(.failure(AppFailure("The project was not registered."))) }
            } catch { self.error = error.localizedDescription; onFinish?(.failure(error)) }
        } failure: { onFinish?(.failure(AppFailure($0))) }
    }
    func locate(_ record: ProjectRecord) {
        guard let url = folderPanel(title: "Locate \(record.name)") else { return }
        attempt { if let updated = try relocate(record, to: url) { inspectProject(updated) } }
    }
    func projectFolderForAction(_ record: ProjectRecord) throws -> URL {
        guard !record.isPlanned, !hiddenLocations.contains(record.location.key) else { throw ControlFailure(code: "location_hidden", message: "Choose a project on a ticked location.") }
        guard mountedLocations.contains(record.location.key) else { throw ControlFailure(code: "unavailable", message: "Connect the project's drive first.") }
        let url = try record.resolve()
        try runtime.requireWritable(url)
        guard FileManager.default.fileExists(atPath: url.path) else { throw ControlFailure(code: "unavailable", message: "Folder is unavailable. Use Locate Folder.") }
        return url
    }
    func open(_ record: ProjectRecord) {
        attempt {
            let url = try projectFolderForAction(record)
            if !NSWorkspace.shared.openOutsideChecks(url) { throw AppFailure("Finder could not open this folder.") }
        }
    }
    func removeLocation(_ location: CatalogueLocation) {
        let index = (library.locations ?? []).firstIndex { $0.id == location.id }
        attempt {
            try forgetLocation(location)
            if let index { registerLocationUndo(location, index: index, restoring: true, manager: undoManager) }
        }
    }
    func forgetLocation(_ location: CatalogueLocation) throws { try mutate { $0.locations = ($0.locations ?? []).filter { $0.id != location.id } } }
}
