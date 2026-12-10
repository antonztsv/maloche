import Foundation
import OSLog
import Observation

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "maloche", category: "model")

/// Shows the panel under the menu bar icon; the model decides what is in it.
@MainActor
public protocol PanelPresenter: AnyObject {
    var isVisible: Bool { get }
    var isKey: Bool { get }
    /// Shows fresh content; without focus the active app keeps the keyboard.
    func show(focus: Bool)
    /// Moves the visible panel along, its content and focus stay.
    func update()
    func focus()
    func hide()
    /// An action did not go through, the panel keeps its content.
    func signalFailure()
    /// Opens the settings window, after the panel closed.
    func showSettings()
    /// Opens the Manage Activities window after the panel closed, with the activity selected when one is given.
    func showManageActivities(selecting activityId: Int64?)
}

public enum PanelContent: Equatable, Sendable {
    case checkIn(CheckIn)
    /// Back after being away, the answer covers the span.
    case awayReturn(span: DateInterval, prefill: Int64, usualEnd: Date? = nil)
    /// Back from a break, the answer runs from the end of the span.
    case breakReturn(span: DateInterval, prefill: Int64?, usualEnd: Date? = nil)
    case dashboard(DashboardDay)

    /// A question to the user, as opposed to the dashboard views.
    public var isPrompt: Bool {
        switch self {
        case .checkIn, .awayReturn, .breakReturn: true
        case .dashboard: false
        }
    }
}

/// The one button left of Log, for an action that books nothing.
public enum PromptAction: Equatable, Sendable {
    case startBreak, notWorking, stillOnBreak, doneForToday
}

extension PanelContent {
    /// Break in a check-in, Not working instead before the day began; on a return Still on break, after the usual end
    /// Done for today.
    public func secondaryAction(mode: TrackerMode) -> PromptAction? {
        switch self {
        case .checkIn(let checkIn):
            if case .start = checkIn.usual { return .notWorking }
            return mode == .off ? nil : .startBreak
        case .awayReturn(_, _, let usualEnd): return usualEnd == nil ? nil : .doneForToday
        case .breakReturn(_, _, let usualEnd): return usualEnd == nil ? .stillOnBreak : .doneForToday
        case .dashboard: return nil
        }
    }
}

/// A day and its blocks as the dashboard shows them.
public struct DashboardDay: Equatable, Sendable {
    public var period: Period
    public var blocks: [Block]

    public init(period: Period, blocks: [Block]) {
        self.period = period
        self.blocks = blocks
    }
}

/// What the Now row of the dashboard shows.
public enum NowRow: Equatable, Sendable {
    case activity(id: Int64)
    case onBreak
    case off
    /// After Done for today, until Keep tracking.
    case doneForToday
    /// No answer yet, the row stays hidden.
    case none
}

public struct CheckIn: Equatable, Sendable {
    public enum Mode: Equatable, Sendable {
        /// Asked by the tracker, the answer covers the span.
        case timed
        /// Opened by hand, the answer starts now.
        case manual
    }

    public var mode: Mode
    /// Since the last answer when timed, since the current activity runs when opened by hand; before the first
    /// answer of a day since the first time not booked yet.
    public var span: DateInterval?
    /// What the answer books, without the absences in the span.
    public var duration: TimeInterval
    public var prefill: Int64?
    /// The span is longer than one interval, the check-in offers the split view.
    public var canSplit: Bool
    public var usual: UsualHint?

    public init(
        mode: Mode, span: DateInterval?, duration: TimeInterval? = nil, prefill: Int64?, canSplit: Bool = false,
        usual: UsualHint? = nil
    ) {
        self.mode = mode
        self.span = span
        self.duration = duration ?? span?.duration ?? 0
        self.prefill = prefill
        self.canSplit = canSplit
        self.usual = usual
    }
}

/// Runs the tracker against the database, keeps its state on disk and tells the panel what to show.
@MainActor @Observable
public final class AppModel {
    public let database: AppDatabase
    public let builtIns: BuiltInActivities
    // ticks change the tracker every few seconds, views observe only the published values below
    @ObservationIgnored public private(set) var tracker: Tracker
    public private(set) var mode: TrackerMode = .off
    public private(set) var currentActivity: Int64?
    public private(set) var schedule = WorkSchedule.standard
    public private(set) var catalog = Catalog()
    public private(set) var panel: PanelContent?
    /// As stored and shown in the settings window.
    public private(set) var settings: AppSettings
    /// The newest backup in the backup folder.
    public private(set) var lastBackup: Date?
    /// Set while the latest backup did not go through.
    public private(set) var backupFailedAt: Date?
    @ObservationIgnored public weak var presenter: (any PanelPresenter)?
    public let calendar: Calendar
    @ObservationIgnored private let clock: any WallClock
    @ObservationIgnored private let stateURL: URL?
    @ObservationIgnored private var savedState: (state: TrackerState, at: Date)?
    /// The dashboard a prompt replaced, the panel goes back to it once the prompt is answered.
    @ObservationIgnored private var returnTo: Period?
    @ObservationIgnored private let settingsStore: (any SettingsStore)?
    @ObservationIgnored private let adjustTracker: (inout TrackerSettings) -> Void
    @ObservationIgnored private let defaultBackupFolder: URL?
    /// The day the tracker last learned the usual day for, nil after a change to the entries.
    @ObservationIgnored private var learnedOn: Date?

    /// Settings come from the store, `adjustTracker` overrides them for the tracker only and is never stored.
    /// `backups` is the backup folder unless the settings name one; without either nothing is backed up.
    /// `builtInNames` names Break and Private in the catalog and the database reserves them, it stores its own names.
    public init(
        database: AppDatabase, stateURL: URL?, settingsStore: (any SettingsStore)? = nil, backups: URL? = nil,
        adjustTracker: @escaping (inout TrackerSettings) -> Void = { _ in }, builtInNames: [ActivityKind: String] = [:],
        clock: any WallClock = SystemWallClock(), calendar: Calendar = .autoupdatingCurrent
    ) throws {
        var database = database
        database.builtInNames = builtInNames
        self.database = database
        self.stateURL = stateURL
        self.clock = clock
        self.calendar = calendar
        self.settingsStore = settingsStore
        self.adjustTracker = adjustTracker
        defaultBackupFolder = backups
        let settings = settingsStore.map(AppSettings.load) ?? AppSettings()
        self.settings = settings
        builtIns = BuiltInActivities(
            breakId: try database.builtIn(.break).id!, privateId: try database.builtIn(.private).id!)
        var trackerSettings = settings.tracker
        adjustTracker(&trackerSettings)
        tracker = Tracker(
            settings: trackerSettings, calendar: calendar, builtIns: builtIns, state: Self.loadState(from: stateURL))
        reloadCatalog()
        publish()
        lastBackup = backupFolder.flatMap { Backup.all(in: $0, calendar: calendar).last?.date }
    }

    public var now: Date { clock.now }

    public func send(_ event: TrackerEvent) {
        learnUsualDayIfDue()
        apply(tracker.handle(event, now: clock.now))
        publish()
        if case .systemAway = event { saveState() } else { saveStateIfDue() }
        switch event {
        case .tick, .appLaunched: backUpIfDue()
        default: break
        }
    }

    private func publish() {
        if mode != tracker.mode { mode = tracker.mode }
        if currentActivity != tracker.currentActivity { currentActivity = tracker.currentActivity }
        if schedule != tracker.settings.schedule { schedule = tracker.settings.schedule }
    }

    public func apply(_ effects: [TrackerEffect]) {
        var booked = false
        for effect in effects {
            switch effect {
            case .book(let block):
                do {
                    try database.insert(block: block)
                    booked = true
                } catch {
                    logger.error("booking failed: \(String(describing: error), privacy: .private)")
                    presenter?.signalFailure()
                }
            case .showCheckIn(let prompt):
                present(
                    .checkIn(
                        CheckIn(
                            mode: .timed, span: prompt.span, duration: prompt.duration, prefill: prompt.prefill,
                            canSplit: prompt.canSplit, usual: prompt.usual)))
            case .showAwayReturn(let span, let prefill, let usualEnd):
                present(.awayReturn(span: span, prefill: prefill, usualEnd: usualEnd))
            case .showBreakReturn(let span, let prefill, let usualEnd):
                present(.breakReturn(span: span, prefill: prefill, usualEnd: usualEnd))
            case .hidePrompt:
                if panel?.isPrompt == true { endPrompt() }
            }
        }
        guard booked else { return }
        reloadCatalog()
        if case .dashboard(let day) = panel { showDashboard(day.period) }
    }

    public var nowRow: NowRow {
        switch mode {
        case .onBreak: .onBreak
        case .off:
            tracker.state.phase == .waiting && tracker.state.doneDay == calendar.startOfDay(for: now)
                ? .doneForToday : .off
        case .tracking, .continuing: currentActivity.map { .activity(id: $0) } ?? .none
        }
    }

    /// The activity "Continue without asking" keeps logging, nil before the first answer and during a break.
    public var activityToContinue: Int64? {
        mode == .onBreak ? nil : currentActivity
    }

    /// Today's dashboard, or focus or close the visible panel.
    public func statusItemClicked() {
        reveal(.statusItem) { showDashboard(today) }
    }

    /// A click outside closes what the user opened (dashboard, check-in by hand) without booking;
    /// prompts the app showed by itself stay.
    public func panelLostFocus() {
        switch panel {
        case .dashboard: break
        case .checkIn(let checkIn) where checkIn.mode == .manual: break
        default: return
        }
        hidePanel()
    }

    public func shortcut(_ action: ShortcutAction) {
        guard let presenter else { return }
        switch action {
        case .openCheckIn:
            if !(presenter.isVisible && panel?.isPrompt == true) { checkIn() }
            if presenter.isVisible { presenter.focus() } else { presenter.show(focus: true) }
        case .toggleBreak:
            switch tracker.mode {
            case .tracking, .continuing: startBreak()
            case .onBreak:
                send(.openedDuringBreak)
                presenter.focus()
            case .off: break
            }
        case .openDashboard:
            // a visible prompt stays, closing it would answer it
            reveal(.shortcut) { showDashboard(today) }
        }
    }

    /// The Now row and Check In Now: the check-in by hand, during a break the break return.
    public func checkIn() {
        if tracker.mode == .onBreak {
            send(.openedDuringBreak)
        } else {
            reloadCatalog()
            let now = clock.now
            let spans =
                tracker.unbooked(until: now)
                ?? tracker.runningSince.map { [DateInterval(start: min($0, now), end: now)] }
            let span = spans.map { DateInterval(start: $0[0].start, end: now) }
            let duration = spans?.reduce(0) { $0 + $1.duration }
            let late = tracker.lateHint
            showPrompt(
                .checkIn(
                    CheckIn(
                        mode: .manual, span: span, duration: duration, prefill: late == nil ? tracker.prefill : nil,
                        usual: late)))
        }
    }

    /// Paging through the days.
    public func showDashboard(_ period: Period) {
        if let day = day(period) { panel = .dashboard(day) }
        returnTo = nil
    }

    // MARK: More menu, every action closes the panel and an open prompt counts as dismissed

    public func doneForToday() {
        fromMenu(.doneForToday)
    }

    public func continueWithoutAsking(for duration: TimeInterval?) {
        guard let id = activityToContinue else { return }
        fromMenu(.continueWithoutAsking(id, for: duration))
    }

    public func stopContinuing() {
        fromMenu(.stopContinuing)
    }

    /// For the given seconds, or until the app restarts when nil.
    public func turnOff(for duration: TimeInterval?) {
        fromMenu(.turnOff(for: duration))
    }

    public func turnOn() {
        fromMenu(tracker.state.phase == .waiting ? .keepTracking : .turnOn)
    }

    /// The Keep tracking button of the Now row after Done for today, after Turn off or outside the plan.
    public func keepTracking() {
        act(tracker.state.phase == .waiting ? .keepTracking : .turnOn)
    }

    private func fromMenu(_ event: TrackerEvent) {
        dismiss()
        send(event)
        hidePanel()
    }

    public func openSettings() {
        dismiss()
        hidePanel()
        presenter?.showSettings()
    }

    /// Stores the settings and applies them from the next tick, the running span stays.
    public func update(_ settings: AppSettings) {
        guard settings != self.settings else { return }
        let folderChanged = settings.backup.folder != self.settings.backup.folder
        self.settings = settings
        if folderChanged {
            lastBackup = backupFolder.flatMap { Backup.all(in: $0, calendar: calendar).last?.date }
            backupFailedAt = nil
        }
        var trackerSettings = settings.tracker
        adjustTracker(&trackerSettings)
        tracker.settings = trackerSettings
        publish()
        if let settingsStore { settings.save(to: settingsStore) }
    }

    public func startBreak() {
        act(.startBreak)
    }

    /// The button left of Log; Not working and Still on break close the prompt like Escape.
    public func perform(_ action: PromptAction) {
        switch action {
        case .startBreak: startBreak()
        case .notWorking:
            // ends the late use also for a check-in opened by hand, which closing alone leaves running
            panel = nil
            send(.checkInDismissed)
            endPrompt()
        case .stillOnBreak: close()
        case .doneForToday: act(.dayEndedWhenAway)
        }
    }

    /// Escape: a prompt goes back to the dashboard it replaced, anything else closes.
    public func close() {
        dismiss()
        endPrompt()
    }

    /// A prompt closed without an answer: a timed one counts as dismissed, the away return as Break once the day has
    /// an answer, the break return as still on break.
    private func dismiss() {
        let closed = panel
        // without a prompt in the panel, the one the tracker ends does not close it
        panel = nil
        switch closed {
        case .checkIn(let checkIn) where checkIn.mode == .timed: send(.checkInDismissed)
        case .awayReturn: send(.awayDismissed)
        case .breakReturn: send(.stillOnBreak)
        default: break
        }
    }

    /// A timed prompt books its span, one opened by hand switches now and closes the panel, a return answers for the
    /// time away.
    public func log(_ choice: CheckInList.Choice) {
        guard let content = panel, content.isPrompt, let id = resolve(choice) else { return }
        logger.info("answered the panel with \(id)")
        switch content {
        case .checkIn(let checkIn) where checkIn.mode == .timed: act(.checkInAnswered(id))
        case .checkIn:
            // a switch by hand closes the panel, an ignored one keeps the way back to the dashboard
            let back = returnTo
            returnTo = nil
            act(.switchActivity(id))
            if panel != nil { returnTo = back }
        case .awayReturn:
            act(.awayAnswered(id == builtIns.breakId ? .break : id == builtIns.privateId ? .private : .activity(id)))
        case .breakReturn: act(.breakReturnAnswered(id))
        case .dashboard: break
        }
        reloadCatalog()
    }

    /// Books the parts of a timed span, the last part runs on.
    public func log(_ split: SplitDraft) {
        guard case .checkIn(let checkIn) = panel, checkIn.mode == .timed else { return }
        guard let choices = split.choices else {
            presenter?.signalFailure()
            return
        }
        let ids = choices.compactMap(resolve)
        guard ids.count == choices.count else { return }
        act(.checkInSplit(dividers: split.dividers, activities: ids))
        reloadCatalog()
    }

    /// A read tool call from an AI client, with data only while the settings allow it.
    public func answer(_ request: ToolRequest) -> ToolResult {
        ReadCommands.answer(
            request, database: database, rounding: settings.rounding, allowed: settings.allowsAIClients,
            calendar: calendar)
    }

    /// The same for a request line from the socket.
    public func answer(line: Data) -> Data {
        ReadCommands.answer(
            line: line, database: database, rounding: settings.rounding, allowed: settings.allowsAIClients,
            calendar: calendar)
    }

    // MARK: Backup

    public var backupFolder: URL? {
        settings.backup.folder.map { URL(filePath: $0, directoryHint: .isDirectory) } ?? defaultBackupFolder
    }

    /// From "Back Up Now", a failure shows in the settings.
    public func backUpNow() {
        try? backUp()
    }

    /// Backs up the current data first, then replaces it with the backup; tracking continues from the next input.
    public func restore(_ backup: RestorableBackup) throws {
        try backUp()
        try database.restore(backup)
        learnedOn = nil
        hidePanel()
        reloadCatalog()
        tracker.restored(activities: Set(catalog.activities.compactMap(\.id)))
        publish()
        saveState()
    }

    /// Once a day; a backup that did not go through is tried again after an hour.
    private func backUpIfDue() {
        guard settings.backup.automatic, backupFolder != nil else { return }
        // a backup dated ahead, e.g. after a clock change, does not hold back the next one
        if let last = lastBackup, (0..<24 * 3600).contains(now.timeIntervalSince(last)) { return }
        if let failed = backupFailedAt, now.timeIntervalSince(failed) < 3600 { return }
        try? backUp()
    }

    private func backUp() throws {
        do {
            guard let folder = backupFolder else { throw CocoaError(.fileNoSuchFile) }
            lastBackup = try database.backUp(to: folder, at: now, keep: settings.backup.keep, calendar: calendar).date
            backupFailedAt = nil
        } catch {
            logger.error("backup failed: \(String(describing: error), privacy: .private)")
            backupFailedAt = now
            throw error
        }
    }

    // MARK: Manage Activities

    /// From the more menu, or from a row or block of the day with its activity.
    public func openManageActivities(selecting activityId: Int64? = nil) {
        dismiss()
        hidePanel()
        presenter?.showManageActivities(selecting: activityId)
    }

    /// A change to activities, projects or customers; the catalog and the shown day follow it.
    public func manage(_ change: (AppDatabase) throws -> Void) throws {
        try change(database)
        learnedOn = nil
        reloadCatalog()
        if case .dashboard(let day) = panel { showDashboard(day.period) }
    }

    /// Books the activities' time to the target and deletes them; a merged running activity runs on as the target.
    public func merge(_ ids: [Int64], into target: Int64) throws {
        try manage { try $0.mergeActivities(ids, into: target) }
        tracker.replaceActivities(Set(ids), with: target)
        publish()
        saveState()
    }

    /// Deletes the activities with all their time; a deleted running activity ends without booking.
    public func delete(_ ids: [Int64]) throws {
        try manage { try $0.deleteActivities(ids) }
        tracker.deleted(activities: Set(ids), at: now)
        publish()
        saveState()
    }

    /// One entry of the day timeline; the span stays empty, the running entry is refused.
    public func deleteEntry(activityId: Int64, in interval: DateInterval) throws {
        if tracker.runningEntry?.contains(activityId: activityId, interval: interval) == true {
            throw MalocheError.runningEntry
        }
        try manage { try $0.deleteEntry(activityId: activityId, in: interval) }
    }

    /// The window's sidebar and table, with the work of the current calendar month.
    public func activityOverview() throws -> ActivityOverview {
        let month = Period(.month, containing: now, calendar: calendar)
        let summary = Reports.summary(
            of: month, blocks: try database.blocks(in: month.interval), activities: catalog.activities,
            projects: catalog.projects, customers: catalog.customers, calendar: calendar)
        return ActivityOverview(catalog: catalog, thisMonth: summary.activities)
    }

    /// Uses the customer of that name or creates it.
    public func createCustomer(name: String) throws -> Customer {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw MalocheError.emptyName }
        let existing = try database.customers().first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        let customer = try existing ?? database.createCustomer(name: name)
        reloadCatalog()
        return customer
    }

    /// Uses the customer of that name or creates it, an empty customer name means none; the same for its project.
    public func createProject(name: String, customerName: String) throws -> Project {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw MalocheError.emptyName }
        let customerName = customerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let customerId = customerName.isEmpty ? nil : try createCustomer(name: customerName).id
        let existing = try database.projects().first {
            $0.customerId == customerId && $0.name.caseInsensitiveCompare(name) == .orderedSame
        }
        let project = try existing ?? database.createProject(name: name, customerId: customerId)
        reloadCatalog()
        return project
    }

    /// A new name creates the activity in its project, with its customer or at the top level unless one there has it, e.g. after an earlier
    /// part of a split; an archived activity comes back, one merged away since the prompt showed is refused.
    private func resolve(_ choice: CheckInList.Choice) -> Int64? {
        do {
            let activities = try database.activities()
            let activity =
                switch choice {
                case .existing(let id): activities.first { $0.id == id }
                case .create(let name, let projectId, let customerId):
                    try Suggestions.exactMatch(
                        for: name, in: activities.filter { ($0.projectId, $0.customerId) == (projectId, customerId) })
                        ?? database.createActivity(name: name, projectId: projectId, customerId: customerId)
                }
            guard let activity, let id = activity.id else {
                presenter?.signalFailure()
                return nil
            }
            if activity.archived { try database.setArchived(false, activities: [id]) }
            return id
        } catch {
            logger.error("choosing an activity failed: \(String(describing: error), privacy: .private)")
            presenter?.signalFailure()
            return nil
        }
    }

    /// A prompt from the tracker shows without taking the focus.
    private func present(_ content: PanelContent) {
        reloadCatalog()
        showPrompt(content)
        reveal(.timer) {}
    }

    private func showPrompt(_ content: PanelContent) {
        if case .dashboard(let day) = panel { returnTo = day.period }
        panel = content
    }

    /// Shows, focuses or closes the panel; `content` fills it when it opens.
    private func reveal(_ trigger: PanelFocus.Trigger, content: () -> Void) {
        guard let presenter else { return }
        switch PanelFocus.action(for: trigger, visible: presenter.isVisible, key: presenter.isKey) {
        case .show(let focus):
            content()
            if panel != nil { presenter.show(focus: focus) }
        case .update: presenter.update()
        case .focus: presenter.focus()
        case .close:
            dismiss()
            hidePanel()
        }
    }

    /// A user action: a dashboard stays and shows it, a prompt counts as answered and goes back to its dashboard or closes.
    /// An action the tracker ignores keeps the panel and signals it.
    private func act(_ event: TrackerEvent) {
        let content = panel
        var unchanged = tracker.state
        // without a prompt in the panel, the one the tracker ends does not close it
        if content?.isPrompt == true { panel = nil }
        send(event)
        // every user action counts as input, also one the tracker ignores
        unchanged.lastInput = tracker.state.lastInput
        guard tracker.state != unchanged else {
            panel = content
            presenter?.signalFailure()
            return
        }
        switch content {
        case .dashboard(let day): showDashboard(day.period)
        case nil: break
        case .some: endPrompt()
        }
    }

    /// Back to the dashboard the prompt replaced, else the panel closes.
    private func endPrompt() {
        if let back = returnTo { showDashboard(back) } else { hidePanel() }
    }

    private var today: Period { Period(.day, containing: now, calendar: calendar) }

    /// Once a day and after a change to the entries, from the four weeks before today.
    private func learnUsualDayIfDue() {
        let today = calendar.startOfDay(for: clock.now)
        guard learnedOn != today, let start = calendar.date(byAdding: .day, value: -UsualDay.days, to: today) else {
            return
        }
        do {
            let blocks = try database.blocks(in: DateInterval(start: start, end: today))
            tracker.usual = UsualDay.learn(from: blocks, today: today, calendar: calendar)
            learnedOn = today
        } catch {
            logger.error("learning the usual day failed: \(String(describing: error), privacy: .private)")
        }
    }

    private func day(_ period: Period) -> DashboardDay? {
        do {
            return DashboardDay(period: period, blocks: try database.blocks(in: period.interval))
        } catch {
            logger.error("loading the dashboard failed: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    private func hidePanel() {
        panel = nil
        returnTo = nil
        presenter?.hide()
    }

    private func reloadCatalog() {
        do {
            let today = calendar.dateInterval(of: .day, for: clock.now) ?? DateInterval(start: clock.now, duration: 0)
            let activities = try database.activities().map { activity in
                var activity = activity
                activity.name = database.builtInNames[activity.kind] ?? activity.name
                return activity
            }
            catalog = Catalog(
                activities: activities, projects: try database.projects(),
                customers: try database.customers(), todayBlocks: try database.blocks(in: today))
        } catch {
            logger.error("loading the catalog failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// Writes the tracker state now, e.g. before the app quits.
    public func saveState() {
        guard let stateURL else { return }
        do {
            try JSONEncoder().encode(tracker.state).write(to: stateURL, options: .atomic)
            savedState = (tracker.state, now)
        } catch {
            logger.error("saving the tracker state failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// Any change at once, one only in the last tick and input at most once a minute.
    private func saveStateIfDue() {
        if let saved = savedState {
            guard saved.state != tracker.state else { return }
            var ticked = saved.state
            ticked.lastTick = tracker.state.lastTick
            ticked.lastInput = tracker.state.lastInput
            if ticked == tracker.state, (0..<60).contains(now.timeIntervalSince(saved.at)) { return }
        }
        saveState()
    }

    private static func loadState(from url: URL?) -> TrackerState {
        guard let url, let data = try? Data(contentsOf: url) else { return TrackerState() }
        do {
            return try JSONDecoder().decode(TrackerState.self, from: data)
        } catch {
            logger.error("tracker state unreadable, starting fresh: \(String(describing: error), privacy: .private)")
            return TrackerState()
        }
    }
}
