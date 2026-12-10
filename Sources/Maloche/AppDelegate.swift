import AppKit
import MalocheCore
import OSLog

let appLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "maloche", category: "app")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var model: AppModel?
    private var panelController: CheckInPanelController?
    private var presence: PresenceMonitor?
    private var shortcuts: GlobalShortcuts?
    private var settingsWindow: SettingsWindowController?
    private var manageWindow: ManageActivitiesWindowController?
    private var welcomeWindow: WelcomeWindowController?
    private var iconMode: TrackerMode?
    private var session: AnyObject?
    private var updater: Updater?
    private var readServer: SocketServer?

    /// The release and the dev build keep apart database and socket.
    nonisolated static let bundleIdentifier = Bundle.main.bundleIdentifier ?? "io.github.antonztsv.maloche.dev"

    func applicationDidFinishLaunching(_ notification: Notification) {
        let info = Bundle.main.infoDictionary ?? [:]
        appLog.notice(
            "launched \(info["CFBundleShortVersionString"] as? String ?? "?", privacy: .public) build \(info["CFBundleVersion"] as? String ?? "?", privacy: .public) from \(Bundle.main.bundlePath, privacy: .private)"
        )
        #if DEBUG
            if let directory = Screenshots.outputDirectory {
                do {
                    try Screenshots.renderAll(to: directory)
                } catch {
                    FileHandle.standardError.write(Data("screenshots failed: \(error)\n".utf8))
                    exit(1)
                }
                NSApp.terminate(nil)
                return
            }
        #endif
        let model: AppModel
        do {
            model = try Self.makeModel()
        } catch {
            NSAlert(error: error).runModal()
            NSApp.terminate(nil)
            return
        }
        let controller = CheckInPanelController(model: model)
        model.presenter = controller

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if #available(macOS 27, *) {
            let session = StatusItemSession(model: model, controller: controller)
            item.expandedInterfaceDelegate = session
            self.session = session
        } else {
            item.button?.target = self
            item.button?.action = #selector(statusItemClicked)
        }
        statusItem = item
        controller.statusItem = item
        self.model = model
        panelController = controller
        showMode()
        showInDock()

        model.send(.appLaunched)
        startReadServer(model)
        presence = PresenceMonitor(model: model)
        presence?.start()

        let shortcuts = GlobalShortcuts { [weak model] in model?.shortcut($0) }
        self.shortcuts = shortcuts
        registerShortcuts()
        let updater = Updater(model: model)
        self.updater = updater
        let settingsWindow = SettingsWindowController(model: model, checkForUpdates: updater.map { $0.checkNow }) {
            [weak shortcuts] in shortcuts?.isPaused = $0
        }
        controller.onShowSettings = { settingsWindow.show() }
        self.settingsWindow = settingsWindow
        let manageWindow = ManageActivitiesWindowController(model: model)
        controller.onShowManageActivities = { manageWindow.show(selecting: $0) }
        self.manageWindow = manageWindow

        var skipsWelcome = false
        #if DEBUG
            skipsWelcome = CommandLine.arguments.contains { $0.hasPrefix("-Debug") }
        #endif
        if model.welcomeDue && !skipsWelcome {
            let welcomeWindow = WelcomeWindowController(model: model, showsUpdates: updater != nil)
            self.welcomeWindow = welcomeWindow
            welcomeWindow.show()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model?.saveState()
        readServer?.stop()
    }

    /// Answers `maloche mcp` on the socket of this bundle; the settings decide whether data goes out.
    private func startReadServer(_ model: AppModel) {
        let server = SocketServer(path: SocketPath.path(bundleIdentifier: Self.bundleIdentifier)) { [model] line in
            DispatchQueue.main.sync { MainActor.assumeIsolated { model.answer(line: line) } }
        }
        do {
            try server.start()
            readServer = server
        } catch {
            appLog.error("read socket not started: \(String(describing: error), privacy: .public)")
        }
    }

    /// The hotkeys follow the settings.
    private func registerShortcuts() {
        guard let model, let shortcuts else { return }
        let wanted = withObservationTracking {
            model.settings.shortcuts
        } onChange: {
            Task { @MainActor in self.registerShortcuts() }
        }
        let failed = shortcuts.register(wanted)
        if !failed.isEmpty {
            appLog.error(
                "shortcuts not registered: \(failed.map(\.rawValue).sorted().joined(separator: ", "), privacy: .public)"
            )
        }
    }

    /// The menu bar icon follows the tracker mode.
    private func showMode() {
        guard let model else { return }
        let mode = withObservationTracking {
            model.mode
        } onChange: {
            Task { @MainActor in self.showMode() }
        }
        guard mode != iconMode else { return }
        iconMode = mode
        statusItem?.button?.image = MenuBarIcon.image(for: mode)
    }

    /// The Dock icon follows the setting.
    private func showInDock() {
        guard let model else { return }
        NSWindow.showInDock = withObservationTracking {
            model.settings.showInDock
        } onChange: {
            Task { @MainActor in self.showInDock() }
        }
        NSWindow.updateActivationPolicy()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        model?.statusItemClicked()
        return false
    }

    @objc func showSettings() {
        settingsWindow?.show()
    }

    @objc private func statusItemClicked() {
        model?.statusItemClicked()
    }

    private static func makeModel() throws -> AppModel {
        let url = try AppDatabase.defaultURL(bundleIdentifier: bundleIdentifier)
        return try AppModel(
            database: .open(at: url), stateURL: url.deletingLastPathComponent().appending(path: "tracker-state.json"),
            settingsStore: UserDefaults.standard,
            backups: url.deletingLastPathComponent().appending(path: "Backups", directoryHint: .isDirectory),
            adjustTracker: { settings in
                #if DEBUG
                    // manual testing, e.g. `open "maloche Dev.app" --args -DebugCheckInInterval 60 -DebugIdleThreshold 120`
                    let defaults = UserDefaults.standard
                    if defaults.double(forKey: "DebugCheckInInterval") > 0 {
                        settings.checkInInterval = defaults.double(forKey: "DebugCheckInInterval")
                    }
                    if defaults.double(forKey: "DebugIdleThreshold") > 0 {
                        settings.awayThreshold = defaults.double(forKey: "DebugIdleThreshold")
                    }
                #endif
            }, builtInNames: AppModel.localizedBuiltInNames)
    }
}

/// On macOS 27 the panel opened by the icon is an expanded interface session, the menu bar shows the pill while it lasts.
@available(macOS 27, *)
@MainActor
final class StatusItemSession: NSObject, @MainActor NSStatusItemExpandedInterfaceDelegate {
    private let model: AppModel
    private weak var controller: CheckInPanelController?

    init(model: AppModel, controller: CheckInPanelController) {
        self.model = model
        self.controller = controller
    }

    func statusItem(_ statusItem: NSStatusItem, didBegin session: NSStatusItemExpandedInterfaceSession) {
        model.statusItemClicked()
        if controller?.isVisible != true { session.cancel() }
    }

    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) {
        model.panelLostFocus()
    }
}

extension AppModel {
    /// Break and Private in the language of the app.
    static var localizedBuiltInNames: [ActivityKind: String] {
        [.break: String(localized: "Break"), .private: String(localized: "Private")]
    }
}
