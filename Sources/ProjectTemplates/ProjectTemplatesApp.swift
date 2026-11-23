import SwiftUI
import AppKit
import TemplateCore

private func launchArguments(for pid: pid_t) -> [String]? {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
    var bytes = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, u_int(mib.count), &bytes, &size, nil, 0) == 0 else { return nil }
    let argc = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
    guard argc > 0 else { return nil }
    var index = MemoryLayout<Int32>.size
    while index < size && bytes[index] != 0 { index += 1 }
    while index < size && bytes[index] == 0 { index += 1 }
    var result: [String] = []
    for _ in 0..<argc {
        guard index < size else { return nil }
        let end = bytes[index...].firstIndex(of: 0) ?? size
        result.append(String(decoding: bytes[index..<end], as: UTF8.self))
        index = end + 1
    }
    return result
}

private func dataRootArgument(_ arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: "--data-directory"), arguments.indices.contains(index + 1) else { return nil }
    return URL(fileURLWithPath: arguments[index + 1]).standardizedFileURL.path
}

/// SwiftUI names the main window and its split view for frame autosave, and AppKit then reads and writes those frames in
/// the standard defaults domain, which an isolated launch of the stable app shares with production. Clearing the names
/// once the window was up lost a race in Junior's real run, and SwiftUI also saves the frame by name when the app quits,
/// so an isolated launch refuses both before any window exists.
enum FrameAutosave {
    static func refuse() {
        swap(NSWindow.self, #selector(NSWindow.setFrameAutosaveName(_:)), #selector(NSWindow.refuseFrameAutosaveName(_:)))
        swap(NSWindow.self, #selector(NSWindow.saveFrame(usingName:)), #selector(NSWindow.refuseSaveFrame(usingName:)))
        swap(NSSplitView.self, #selector(setter: NSSplitView.autosaveName), #selector(NSSplitView.refuseAutosaveName(_:)))
    }
    private static func swap(_ type: AnyClass, _ original: Selector, _ replacement: Selector) {
        method_exchangeImplementations(class_getInstanceMethod(type, original)!, class_getInstanceMethod(type, replacement)!)
    }
}
extension NSWindow {
    @objc func refuseFrameAutosaveName(_ name: String) -> Bool { false }
    @objc func refuseSaveFrame(usingName name: String) {}
}
extension NSSplitView { @objc func refuseAutosaveName(_ name: String?) {} }

@main struct ContentTemplateApp: App {
    @Environment(\.openWindow) private var openWindow
    @StateObject private var model: AppModel
    @NSApplicationDelegateAdaptor(CreatorOSDelegate.self) private var delegate
    init() {
        // A check's copy (--agent-screen) hides every window before any exists, so none shows even for a frame.
        AgentScreen.install()
        _model = StateObject(wrappedValue: AppModel())
        // macOS restores the windows an app had when it quit; after Junior closed the window and quit, that was none,
        // so a relaunch from Spotlight showed nothing. Always open the main window instead; it keeps its own frame below.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
        if dataRootArgument(ProcessInfo.processInfo.arguments) != nil { FrameAutosave.refuse() }
        // A test run (--data-directory) stays out of the Dock and never takes focus unless --show is given.
        if Self.quietLaunch { NSApplication.shared.setActivationPolicy(.accessory) }
        // A launch by the command line or MCP (--headless) is a background service with no window or Dock tile.
        Headless.shared.start()
        // The bundle starts as an agent (LSUIElement), so a quiet or headless launch never shows a Dock tile, not even
        // for the moment before this init runs. Every other launch becomes the ordinary app here, before it finishes launching.
        if !Self.quietLaunch && !Headless.shared.active { NSApplication.shared.setActivationPolicy(.regular) }
        // A second launch should activate the running app, not open a second
        // writer over the same library. Test bundles use a separate identifier.
        // A copy that is still finishing its quit (saving the library) must not swallow the new launch: Junior's
        // relaunch from Spotlight used to activate that departing copy and exit, so nothing opened. Wait for it first.
        // A production launch also defers to a running pre-rename CreatorOS, which writes the same library.
        let isolated = dataRootArgument(ProcessInfo.processInfo.arguments) != nil
            || Bundle.main.bundleIdentifier == AppRuntime.alphaIdentifier || AppInfo.channel == "α"
        if let identifier = Bundle.main.bundleIdentifier,
           let existing = ([identifier] + (isolated ? [] : [AppRuntime.legacyIdentifier]))
            .flatMap(NSRunningApplication.runningApplications(withBundleIdentifier:))
            .first(where: { app in
                guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                      let args = launchArguments(for: app.processIdentifier) else { return false }
                return dataRootArgument(args) == dataRootArgument(ProcessInfo.processInfo.arguments)
            }) {
            // isTerminated only updates through the run loop, which is not running yet; ask the kernel instead.
            let pid = existing.processIdentifier
            func alive() -> Bool { kill(pid, 0) == 0 }
            let deadline = Date().addingTimeInterval(8)
            while alive() && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
            if alive() {
                if !ProcessInfo.processInfo.arguments.contains("--background"), !Self.quietLaunch { existing.activate(options: [.activateAllWindows]) }
                exit(0)
            }
        }
        Updates.shared.start()
    }
    /// An isolated run: no Dock tile, no activation, unless the launch asked for --show. An --agent-screen copy never has either.
    static var quietLaunch: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return AgentScreen.active || (dataRootArgument(arguments) != nil && !arguments.contains("--show"))
    }
    var body: some Scene {
        WindowGroup(AppInfo.label) {
            MainView().environmentObject(model).frame(minWidth: 1000, minHeight: 680)
                .background(HeadlessWindowHider())
                .onAppear {
                    delegate.model = model
                    let hidden = Self.quietLaunch || Headless.shared.active
                    NSApp.setActivationPolicy(hidden ? .accessory : .regular)
                    if !ProcessInfo.processInfo.arguments.contains("--background"), !hidden { NSApp.activate(ignoringOtherApps: true) }
                    // A library error waits, invisible, for someone to open CreatorOS and see it; quitting would mean an alert.
                    Headless.shared.canQuit = { model.storeUsable && !model.busy && model.writer == nil }
                    Headless.shared.onPromote = { model.objectWillChange.send() }
                    model.startControl(); model.refresh()
                    WindowSetup.apply(zoom: { model.zoom($0) }, reset: { model.zoomLevel = 0 })
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.adoptProjectsFromOtherMacs() }
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About \(AppInfo.name)") { openWindow(id: "about") }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Project…") { model.newProjectPresented = true }.keyboardShortcut("n")
                Divider()
                Button("Refresh Project") { model.refreshProject() }.keyboardShortcut("r")
                Button("Find Missing Projects") { model.relinkAll() }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(model.relinkBatchRunning)
                Button("Show Duplicates…") { model.duplicatesPresented = true }.disabled(model.duplicateGroups.isEmpty)
                Button("Check LucidLink Compatibility…") { model.checkCompatibility() }.disabled(model.busy)
                Divider()
                Button("Import Template…") { model.beginImport() }.keyboardShortcut("i").disabled(model.busy)
                Button("Add Existing Project…") { model.addExisting() }.disabled(model.busy)
            }
            SidebarCommands()
            ToolbarCommands()
            InspectorCommands()
            CommandGroup(after: .textEditing) {
                Button("Find") { AppModel.focusSearchField() }.keyboardShortcut("f")
            }
            CommandGroup(before: .sidebar) {
                ForEach(BrowserViewMode.allCases) { mode in
                    Toggle(mode.menuTitle, isOn: Binding(get: { model.activeViewMode == mode }, set: { if $0 { model.setActiveViewMode(mode) } }))
                        .keyboardShortcut(mode.shortcut, modifiers: .command)
                        .disabled(model.activeSurface == nil)
                }
                Divider()
                Button("Bigger Text") { model.zoom(1) }.keyboardShortcut("=", modifiers: .command)
                Button("Smaller Text") { model.zoom(-1) }.keyboardShortcut("-", modifiers: .command)
                Button("Actual Size") { model.zoomLevel = 0 }.keyboardShortcut("0", modifiers: .command)
                Divider()
            }
            // The same actions as a project's right-click menu, for the selected project, so their shortcuts work anywhere.
            CommandMenu("Project") {
                if let record = model.page == .pipeline ? model.library.projects.first(where: { $0.id == model.pipelineSelection }) : model.selectedRecord {
                    ProjectActions(record: record).environmentObject(model)
                } else { Button("No Project Selected") {}.disabled(true) }
            }
            CommandMenu("Go") {
                ForEach(Page.allCases) { page in
                    Button(page.rawValue) { model.page = page }.keyboardShortcut(KeyEquivalent(page.shortcut), modifiers: [.command, .shift])
                }
            }
            UpdateCommands()
        }
        // Settings is a standard window at standard size. It is not zoomed: the AppKit tab view inside a scaled
        // subtree drew in one place and took clicks in another, which is why nothing in Settings responded when zoomed.
        Settings {
            SettingsView().errorNotice().environmentObject(model)
        }
        .windowResizability(.contentSize)
        Window("About \(AppInfo.name)", id: "about") {
            AboutSettingsView().environmentObject(model)
        }
        .windowResizability(.contentSize)
    }
}

@MainActor final class CreatorOSDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    /// Closing the main window quits, like System Settings; MainView also covers an About window still being open.
    /// A windowless copy left running was what a Spotlight or Dock relaunch activated, with nothing to show.
    /// A headless copy's ordered-out window counts as closed to AppKit; that copy quits on its idle timer instead.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !Headless.shared.active }
    /// A Dock click, Spotlight or Finder launch while a headless copy runs: show its window instead of nothing.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard Headless.shared.active || Headless.shared.windowHidden else { return true }
        Headless.shared.reveal()
        return false
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        guard !model.busy else { model.error = "Wait for the current operation to finish or cancel it before quitting."; return .terminateCancel }
        Task {
            // Let the existing writer finish all queued snapshots; never race it with a second synchronous writer.
            // A save that never finishes must not leave a windowless process behind; after 15 seconds, ask.
            // (A task group would wait for the hung save too, so the first of two plain tasks decides.)
            let finished = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                let once = OnceFlag()
                Task { @MainActor in await model.saveTaskForWorkspace(); if once.take() { done.resume(returning: true) } }
                Task { @MainActor in try? await Task.sleep(for: .seconds(15)); if once.take() { done.resume(returning: false) } }
            }
            if finished && model.storeUsable { sender.reply(toApplicationShouldTerminate: true) }
            else {
                // A headless copy shows its window first, so the question has its app around it.
                Headless.shared.reveal()
                let alert = NSAlert()
                alert.messageText = finished ? "The latest library changes could not be saved." : "The library is still saving."
                alert.informativeText = "Quitting may discard unsaved changes. Your existing library remains on disk."
                alert.addButton(withTitle: "Keep Open"); alert.addButton(withTitle: "Quit Anyway")
                sender.reply(toApplicationShouldTerminate: alert.runModal() == .alertSecondButtonReturn)
            }
        }
        return .terminateLater
    }
}

/// macOS does not scale this interface's semantic fonts with Dynamic Type.
/// Scale layout and hit targets together, with horizontal scrolling at narrow
/// widths rather than clipping controls or shrinking the text back down.
struct ZoomedInterface<Content: View>: View {
    let scale: CGFloat
    let minimumWidth: CGFloat
    @ViewBuilder let content: () -> Content
    var body: some View {
        GeometryReader { geometry in
            let width = max(minimumWidth, geometry.size.width / scale)
            ScrollView(.horizontal) {
                content()
                    .frame(width: width, height: geometry.size.height / scale)
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: width * scale, height: geometry.size.height, alignment: .topLeading)
            }
        }
    }
}

/// Full screen and text zoom are keyboard habits. macOS 15 moved the system Enter Full Screen shortcut to the Globe key,
/// so the View menu item is given back its Control-Command-F equivalent here.
enum WindowSetup {
    private static var keyMonitor: Any?
    static func apply(zoom: @escaping (Int) -> Void, reset: @escaping () -> Void) {
        let args = ProcessInfo.processInfo.arguments
        for window in NSApp.windows where window.styleMask.contains(.titled) {
            window.collectionBehavior.insert(.fullScreenPrimary)
            // Reopen where it was last left: AppKit saves the frame under this name and restores it when set.
            if window.frameAutosaveName.isEmpty, !(window.identifier?.rawValue.contains("Settings") ?? false), !args.contains("--data-directory") {
                window.setFrameAutosaveName("CreatorOS Main Window")
            }
        }
        // Command with = + - 0 zooms from anywhere in the window, including while a text field has focus,
        // and Command-Shift-= (the + key) counts as Command-+. Handled here so the menu equivalents never double up.
        // Junior asked for Command on 3 September after first saying Control; Control-Command-F stays for full screen.
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.shift, .numericPad, .function])
                guard flags == .command else { return event }
                // Key codes cover every layout; the characters cover keyboards where = and - sit elsewhere.
                let characters = event.charactersIgnoringModifiers ?? ""
                switch (event.keyCode, characters) {
                case (24, _), (69, _), (_, "="), (_, "+"): zoom(1); return nil
                case (27, _), (78, _), (_, "-"), (_, "_"): zoom(-1); return nil
                case (29, _), (82, _), (_, "0"): reset(); return nil
                default: return event
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard let view = NSApp.mainMenu?.items.first(where: { $0.title == "View" })?.submenu else { return }
            for item in view.items where item.action == #selector(NSWindow.toggleFullScreen(_:)) {
                item.keyEquivalent = "f"
                item.keyEquivalentModifierMask = [.control, .command]
            }
        }
    }
}

struct MainView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        Group {
            // Pipeline is a board: it takes the whole width and shows a selected card in an inspector.
            // Projects and Templates keep the list-and-detail columns.
            if m.page == .pipeline {
                NavigationSplitView { sidebar } detail: {
                    workArea(minimumWidth: 480) { PipelineBoard() }
                        .inspector(isPresented: Binding(get: { m.pipelineSelectedRecord != nil }, set: { if !$0 { m.pipelineSelection = nil } })) {
                            ZoomedInterface(scale: m.uiScale, minimumWidth: 300) { PipelineInspector() }
                                .inspectorColumnWidth(min: 300, ideal: 340, max: 480)
                        }
                        .modifier(PipelinePageChrome())
                }
            } else if m.page == .socials {
                // Socials is a dashboard like the board: the whole width, no list column.
                NavigationSplitView { sidebar } detail: {
                    workArea(minimumWidth: 720) { SocialsPage(s: m.socials) }
                        .modifier(SocialsPageChrome(s: m.socials))
                }
            } else {
                NavigationSplitView { sidebar } content: {
                    ZoomedInterface(scale: m.uiScale, minimumWidth: 300) {
                        if m.page == .projects { ProjectList() } else { TemplateSetList() }
                    }
                    .navigationSplitViewColumnWidth(min: 360, ideal: max(360, 440 * m.uiScale), max: 600 * m.uiScale)
                } detail: {
                    workArea(minimumWidth: 360) {
                        if m.page == .projects { ProjectDetail() } else { TemplateSetDetail() }
                    }
                    .navigationSplitViewColumnWidth(min: 420, ideal: 640 * m.uiScale)
                }
            }
        }
        .navigationTitle(m.page.rawValue)
        .modifier(UndoContext())
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notice in
            guard !Headless.shared.active, let window = notice.object as? NSWindow,
                  window === Headless.shared.mainWindow else { return }
            NSApp.terminate(nil)
        }
        .disabled(!m.storeUsable)
        .overlay { if GridOverlay.enabled { GridOverlay() } }
        .modifier(MainSheets())
    }

    private var sidebar: some View {
            List(selection: $m.page) {
                ForEach(Page.allCases) { page in
                    // Size the row itself: scaling the AppKit-backed List would misplace its hit targets.
                    HStack(spacing: Space.sm * m.uiScale) {
                        Image(systemName: page.systemImage)
                            .accessibilityHidden(true)
                            .font(.system(size: (NSFont.preferredFont(forTextStyle: .body).pointSize + 2) * m.uiScale))
                            .frame(width: Space.xxl * m.uiScale)
                        Text(page.rawValue)
                            .font(.system(size: NSFont.preferredFont(forTextStyle: .body).pointSize * m.uiScale))
                    }
                        .padding(.vertical, Space.xs * m.uiScale)
                        .tag(page).help(page.hint)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 192, ideal: max(192, 216 * m.uiScale), max: 280 * m.uiScale)
    }

    /// The main work column: an error and the progress bar take their own rows above the page, so they never cover it.
    private func workArea<Content: View>(minimumWidth: CGFloat, @ViewBuilder _ page: @escaping () -> Content) -> some View {
        ZoomedInterface(scale: m.uiScale, minimumWidth: minimumWidth) {
            VStack(spacing: 0) {
                if (m.error != nil || m.canRetryUndo) && m.storeUsable { ErrorNotice().gridProbe("error-notice", area: "work-area", edge: nil) }
                if m.busy || !m.status.isEmpty {
                    HStack(spacing: Space.md) {
                        if m.busy { ProgressView(value: m.fraction).frame(width: 160) }
                        Text(m.status.isEmpty ? "Working…" : m.status).lineLimit(2).font(TypeStyle.caption).foregroundStyle(.secondary)
                        Spacer()
                        if m.busy { Button("Cancel") { m.cancellation.cancel() }.keyboardShortcut(.cancelAction).help("Stop the current operation") }
                    }.padding(.horizontal, Space.xl).padding(.vertical, Space.md).background(.bar)
                }
                page().frame(maxWidth: .infinity, maxHeight: .infinity).gridProbe("work-page", area: "work-area", edge: nil)
            }
            .gridArea("work-area", inset: 0)
        }
    }
}

/// The main window's alerts, sheets and confirmations, shared by both layouts.
private struct MainSheets: ViewModifier {
    @EnvironmentObject var m: AppModel
    func body(content: Content) -> some View {
        content
        // Only a failed library load/save blocks the whole app. Recoverable errors stay by the active work.
        .alert("Library changes are paused", isPresented: Binding(get: { !m.storeUsable && m.error != nil && !Headless.shared.active }, set: { if !$0 { m.error = nil } })) {
            Button("Keep Open", role: .cancel) { m.error = nil }
        } message: { Text((m.error ?? "") + "\nCheck that the library folder is available and writable, then reopen CreatorOS. Existing files have been retained.") }
        .sheet(isPresented: $m.newProjectPresented) { NewProjectSheet().errorNotice() }
        .sheet(isPresented: $m.importPresented) { ImportSheet().errorNotice() }
        .sheet(isPresented: Binding(get: { m.compatibilityPresented && !m.newProjectPresented }, set: { m.compatibilityPresented = $0 })) { CompatibilitySheet().errorNotice() }
        .sheet(item: $m.workspacePrompt) { WorkspaceSheet(record: $0).errorNotice() }
        .sheet(item: $m.renamePrompt) { record in RenameProjectSheet(record: record).errorNotice() }
        .sheet(item: $m.restoreIconsPrompt) { record in RestoreIconsSheet(record: record).errorNotice() }
        .sheet(item: $m.workspaceToBrowse) { record in
            VStack(alignment: .leading, spacing: Space.md) {
                HStack { Text(record.name).font(TypeStyle.title2); Spacer(); Button("Done") { m.workspaceToBrowse = nil }.help("Close this window") }
                Text("This is the idea's draft folder. Add notes and attachments by opening it in Finder. Start Project will copy this folder without merging another template.").font(TypeStyle.caption)
                Button("Open Workspace in Finder") { m.attempt { let root = try IdeaWorkspaceEngine.resolve(for: record); try m.runtime.requireWritable(root); NSWorkspace.shared.openOutsideChecks(root) } }
                    .help("Open the idea's draft folder in Finder")
                FolderBrowserHost(title: record.name, resolveRoot: { [runtime = m.runtime] in let url = try IdeaWorkspaceEngine.resolve(for: record); try runtime.requireWritable(url); return url })
            }.padding(Space.xl).frame(width: 820, height: 640).errorNotice()
        }
        .sheet(item: $m.workspaceCleanup) { record in
            VStack(alignment: .leading, spacing: Space.lg) {
                Text("Keep the old idea workspace?").font(TypeStyle.title2)
                Text("The project has been saved. Its original workspace remains at \(record.ideaWorkspace?.path ?? "").").textSelection(.enabled)
                Text("Keep Folder and Detach leaves both folders intact and removes the old workspace link from this project. You can then remove the project from the list independently.").font(TypeStyle.caption)
                HStack {
                    Button("Decide Later") { m.workspaceCleanup = nil }.help("Close this. You can review the old workspace later from the project's More menu.")
                    Button("Keep Folder and Detach") { m.keepAndDetachWorkspace(record) }.help("Keep both folders and stop linking the old workspace to this project")
                    Spacer()
                    Button("Review Bin Action…") { m.requestWorkspaceCleanup(record) }.help("Review moving only the old workspace to the recoverable Bin")
                }.disabled(m.busy)
            }.padding(Space.xxl).frame(width: 620).errorNotice()
        }
        .confirmationDialog(m.binIdea?.isPlanned == false ? "Put the old workspace in the Bin?" : "Bin this idea?", isPresented: Binding(get: { m.binIdea != nil }, set: { if !$0 { m.binIdea = nil } }), titleVisibility: .visible) {
            Button(m.confirmedWorkspaceURL == nil ? "Bin Idea" : "Move Its Draft Folder to Bin", role: .destructive) { m.confirmBinIdea() }
            Button("Cancel", role: .cancel) { m.binIdea = nil }
        } message: {
            Text(m.confirmedWorkspaceURL.map { "Only this draft folder will be moved to Finder's recoverable Bin: \($0.path)" } ?? "This idea has no workspace. Only its library record will be removed.")
        }
        .sheet(item: $m.newSetPrompt) { _ in NewSetSheet().errorNotice() }
        .sheet(item: $m.templateToBrowse) { record in
            VStack(alignment: .leading, spacing: Space.md) {
                HStack {
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text(record.name).font(TypeStyle.title2.weight(.semibold))
                        Text("Template files · \(record.mode.title)").font(TypeStyle.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Done") { m.finishedBrowsingTemplate() }.keyboardShortcut(.cancelAction).help("Close and refresh the New Project preview")
                }
                FolderBrowserHost(title: record.name, resolveRoot: { [store = m.store] in
                    let url = store.payload(record)
                    guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { throw AppFailure("The managed copy is missing from the template library.") }
                    return url
                }, managedTemplate: true, surface: .managedTemplate)
            }.padding(Space.xl).frame(width: 820, height: 640).errorNotice()
        }
    }
}

struct RestoreIconsSheet: View {
    @EnvironmentObject var m: AppModel
    let record: ProjectRecord
    @State private var format: String
    @State private var candidates: [IconRestoreCandidate] = []
    @State private var selectedSet: UUID?

    init(record: ProjectRecord) {
        self.record = record
        _format = State(initialValue: Library.formats.contains(record.format) ? record.format : "")
    }
    var selectedCandidate: IconRestoreCandidate? { candidates.first { $0.id == selectedSet } }
    var body: some View {
        VStack(alignment: .leading, spacing: Space.lg) {
            Text("Restore Folder Icons").font(TypeStyle.title2.weight(.semibold))
            Text("Choose a set for this operation. New Project's saved set stays unchanged.").font(TypeStyle.callout)
            Text(record.name).font(TypeStyle.caption).foregroundStyle(.secondary)
            if !Library.formats.contains(record.format) {
                Picker("Project format", selection: $format) {
                    Text("Choose a format…").tag("")
                    ForEach(m.library.presets) { Text($0.label).tag($0.format) }
                }.onChange(of: format) { refreshCandidates() }
            } else {
                LabeledContent("Format", value: m.label(for: format))
            }
            if Library.formats.contains(format) {
                Picker("Template set", selection: $selectedSet) {
                    Text("Choose a set…").tag(UUID?.none)
                    ForEach(candidates) { candidate in
                        Text(candidate.name + (candidate.available ? "" : " · layout mismatch"))
                            .tag(Optional(candidate.id)).disabled(!candidate.available)
                    }
                }
                if candidates.isEmpty { Text("No set has template files for this format.").foregroundStyle(.secondary) }
                if let reason = selectedCandidate?.reason { Text(reason).font(TypeStyle.caption).foregroundStyle(.orange).textSelection(.enabled) }
                ForEach(candidates.filter { !$0.available }) { candidate in
                    Text("\(candidate.name): \(candidate.reason ?? "layout mismatch")")
                        .font(TypeStyle.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Spacer()
            HStack {
                Button("Cancel") { m.restoreIconsPrompt = nil }.keyboardShortcut(.cancelAction).help("Close without changing any folder icons")
                Spacer()
                Button("Restore") {
                    guard let selectedSet else { return }
                    m.restoreIcons(record, format: format, setID: selectedSet)
                    m.restoreIconsPrompt = nil
                }.keyboardShortcut(.defaultAction)
                    .disabled(!Library.formats.contains(format) || selectedCandidate?.available != true || m.busy)
                    .help("Put the chosen set's folder icons back on this project")
            }
        }
        .padding(Space.xxl).frame(width: 520, height: 300)
        .onAppear { refreshCandidates() }
    }
    private func refreshCandidates() {
        candidates = m.iconRestoreCandidates(for: record, format: format)
        let available = candidates.filter(\.available)
        selectedSet = available.count == 1 ? available[0].id : nil
    }
}

struct ImportSheet: View {
    @EnvironmentObject var m: AppModel
    @State private var folder = ""
    @State private var selection: String?
    var body: some View {
        VStack(alignment: .leading, spacing: Space.lg) {
            Text(m.pendingAssignment == nil ? "Import a template" : "Import template files for \(m.label(for: m.pendingAssignment!.format)) in \(m.library.set(m.pendingAssignment!.setID)?.name ?? "")")
                .font(TypeStyle.title2.weight(.semibold))
            Text(m.importSource?.path ?? "").font(TypeStyle.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            TextField("Template name", text: $m.importName).textFieldStyle(.roundedBorder).accessibilityLabel("Template name")
                .help("The name this template has in CreatorOS. Your original folder keeps its name.")
            Picker("Import", selection: $m.importMode) { ForEach(ImportMode.allCases, id: \.self) { Text($0.title).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().onChange(of: m.importMode) { m.scanImport() }.disabled(m.busy)
                .accessibilityLabel("What to copy").help("Copy files and folders, or only the folder structure")
            if let plan = m.importPlan {
                Text("^[\(plan.visible.count) item](inflect: true) · \(ByteCountFormatter.string(fromByteCount: plan.bytes, countStyle: .file)) of file data, plus Finder metadata").font(TypeStyle.caption).foregroundStyle(.secondary)
                FileBrowserView(dataSource: PreviewDataSource(rendering: PreviewRenderer.render(structure: plan, fields: ProjectFields(number: "", format: "", title: ""))),
                                mode: .column, folder: $folder, selection: $selection, reloadKey: plan.entries.count)
                    .background(.background, in: RoundedRectangle(cornerRadius: Radius.md)).overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(.quaternary))
                if !plan.excluded.isEmpty {
                    DisclosureGroup("^[\(plan.excluded.count) excluded item](inflect: true)") {
                        ScrollView { Text(plan.excluded.joined(separator: "\n")).font(TypeStyle.caption).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 92)
                    }.font(TypeStyle.callout)
                }
            } else { Spacer(); ProgressView("Inspecting…").frame(maxWidth: .infinity); Spacer() }
            Text("Files and folders copies everything, so importing a folder with media is a deliberate choice. Folder structure only keeps directories and their icons. The original stays untouched.").font(TypeStyle.caption).foregroundStyle(.secondary)
            HStack {
                if m.busy { ProgressView(value: m.fraction).frame(width: 140); Text(m.status).font(TypeStyle.caption).lineLimit(1) }
                Spacer()
                Button(m.busy ? "Cancel Import" : "Cancel") { if m.busy { m.cancellation.cancel() } else { m.importPresented = false; m.pendingAssignment = nil } }.keyboardShortcut(.cancelAction)
                    .help(m.busy ? "Stop copying. Nothing is added." : "Close without importing")
                Button("Import Copy") { m.commitImport() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(m.busy || m.importPlan == nil || m.importName.isEmpty)
                    .help("Copy this template into CreatorOS. The original stays untouched.")
            }
        }.padding(Space.xxl).frame(width: 720, height: 620).interactiveDismissDisabled(m.busy)
    }
}

/// Main-actor flag that lets exactly one of two racing tasks resume a continuation.
@MainActor final class OnceFlag {
    private var taken = false
    func take() -> Bool { if taken { return false }; taken = true; return true }
}
