import AppKit
import Combine

@MainActor
final class DisplayStore: ObservableObject {
    struct ColorChange {
        let catalog: OutputCatalog
        let proposed: OutputFormat
        let mode: Mode?
        let port: DisplayLink.Connection?
        let timing: SignalTiming?
        let hdr: Bool?

        func sameOutput(_ screen: Display?) -> Bool {
            guard let screen, screen.id == catalog.display, screen.canConfigure,
                  screen.link?.connection == port, screen.hdr == hdr,
                  screen.current?.id == mode?.id else { return false }
            if let mode, screen.current?.sameSettings(as: mode) != true { return false }
            if let timing, screen.link?.now != timing { return false }
            return true
        }
    }

    struct Preview {
        enum Change {
            case desktop(Mode, Mode)
            case combined(CombinedOutput)
            case output(OutputChange)
            case role(DisplayRolePreview)
            case mirror(MirrorOutputChange)
            case panel(PanelPreview)
            case hdr(previous: Bool)
            case format(ColorChange)
        }
        let id: Display.Identity
        let change: Change
        let deadline: TimeInterval
        var title: String {
            switch change {
            case .desktop: return "Desktop preview"
            case .output, .combined: return "Display preview"
            case .role: return "Arrangement preview"
            case .mirror: return "Mirror output preview"
            case .panel: return "Built-in display preview"
            case .hdr: return "HDR preview"
            case .format: return "Signal preview"
            }
        }
    }

    @Published var navigationHistory = DisplayHistory()
    @Published private(set) var displays: [Display] = [] {
        didSet {
            optionCache = nil
            if oldValue.map(\.id) != displays.map(\.id) {
                navigationHistory.removeDisconnected(displays)
            }
            levels.synchronize(displays)
        }
    }
    // A live brightness drag may redraw Output at the display refresh rate.
    // Reuse this scan's timing/desktop intersection only for presentation.
    // The Apply transaction always rebuilds it from the live connection.
    private var optionCache: (id: Display.Identity, color: OutputFormat?, choices: OutputOptions?, desktop: DesktopOptions?)?
    func outputMenu(for display: Display) -> OutputMenu? {
        guard selection == display.id else { return nil }
        let color = canCombineLinkEdits ? stagedFormat : nil
        if optionCache?.id != display.id || optionCache?.color != color {
            optionCache = (display.id, color, OutputOptions(display: display),
                           DesktopOptions(display: display, preserving: color))
        }
        let choices = optionCache?.choices?.selecting(pendingOutput?.requested)
        let staged = pendingOutput?.desktop ?? manual.flatMap { mode in
            optionCache?.desktop?.entries.first { $0.mode == mode }
        }
        return OutputMenu(physical: choices, desktop: optionCache?.desktop?.selecting(staged))
    }

    /// Both the current desktop and the proposed one must enumerate the
    /// desired color. Rotation and profile changes require their own readback.
    var canCombineLinkEdits: Bool {
        guard let screen = selected, let link = screen.link, let formats,
              screen.restriction == nil, formats.display == screen.id, formats.source == .windowServer,
              link.physical?.writable != true, link.windowServerSignal == formats,
              pendingOutput?.turns != true, pendingOutput?.changesProfile != true,
              manual == nil, stagedHDR == nil else { return false }
        return pendingOutput == nil || pendingOutput?.desktop != nil
    }

    var colorsForDraft: [OutputFormat] {
        guard let formats, formats.display == selection else { return [] }
        guard let change = pendingOutput else { return formats.options }
        guard canCombineLinkEdits, let desktop = change.desktop, let link = selected?.link else { return [] }
        return formats.options.filter { link.offers($0, on: desktop.mode) }
    }

    @Published private(set) var selection: Display.Identity?
    @Published private(set) var preview: Preview?
    @Published private(set) var seconds = 0
    @Published private(set) var busy: String?
    var brightness: BrightnessReading? { selection.flatMap { levels[$0].reading } }
    let levels: DisplayBrightness
    @Published private(set) var formats: OutputCatalog?
    @Published private(set) var capabilities: MonitorCapabilities?
    @Published private(set) var confirmed = false
    @Published private(set) var overview = true
    @Published private(set) var showingSettings = false
    @Published private(set) var rackOverride: Bool?
    @Published var portAssignments: [Display.Identity: Int] = [:]
    @Published var cableLabels: [Display.Identity: String] = [:]
    var presentPreview: (() -> Void)?
    @Published var autoSetup: Bool {
        didSet {
            settings?.set(autoSetup, forKey: "MDisplay.autoSetup")
            nextSetup?.cancel()
            nextSetup = nil
            first.observe(displays, enabled: true, baseline: true)
        }
    }
    @Published private(set) var pendingOutput: OutputChange?
    @Published private(set) var pendingRole: DisplayRoleChange?
    @Published var arrangementSession: ArrangementSession?
    private var proposedArrangement: DisplayRoleChange?
    @Published private(set) var pendingMirror: MirrorOutputChange?
    @Published private(set) var pendingPanel: PanelChange?
    private var beforeDolby: [Display.Identity: OutputSelection] = [:]
    @Published var manual: Mode?
    @Published private(set) var stagedFormat: OutputFormat?
    @Published private(set) var stagedHDR: Bool?
    @Published var message: String?

    var computer: MacProfile {
        let detected = service.computer
        if detected.identifier == "Mac14,8", let rackOverride {
            return MacProfile.identify(detected.identifier, product: rackOverride ? "Mac Pro Rack" : "Mac Pro", soc: detected.chip)
        }
        return detected
    }
    let preferences: DisplayPreferences
    private let backlight: BacklightDriver
    lazy var keys = BrightnessKeys(preferences: preferences, driver: backlight,
                                   feedback: LevelHUD(preferences: preferences, store: self))
    private let settings: UserDefaults?
    private let first: FirstConnection
    private var nextSetup: Task<Void, Never>?
    private var followWithColor: Display.Identity?
    private var restorePlan: RememberedDisplay?
    private var workflow = UUID()
    private var useBaseline = true
    private let service: DisplayService
    private let monitor: MonitorHardware
    private let controls: MonitorControlDriver
    private let output: OutputService
    private var updates = Set<AnyCancellable>()
    private var timer: Task<Void, Never>?
    private let clock: () -> TimeInterval
    private let setupDelay: Duration
    private let signalDelay: Duration
    private var negotiatingSignal = false
    private var closing = false
    private var terminating = false
    private var quitCallback: (() -> Void)?

    init(live: DisplayService, observe: Bool = true, signalService: OutputService? = nil,
         defaults: UserDefaults? = nil, backlight: BacklightDriver? = nil, setupDelay: Duration = .milliseconds(1400),
         signalDelay: Duration = .milliseconds(850), controls: MonitorControlDriver? = nil,
         clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.service = live
        self.setupDelay = setupDelay
        self.signalDelay = signalDelay
        let preferences = defaults ?? (observe ? UserDefaults.standard : nil)
        settings = preferences
        self.preferences = DisplayPreferences(preferences)
        let monitor = MonitorHardware()
        self.monitor = monitor
        self.controls = controls ?? monitor
        let driver = backlight ?? LiveBacklight(monitor: monitor)
        self.backlight = driver
        self.levels = DisplayBrightness(driver: driver, preferences: self.preferences, live: observe || backlight != nil)
        first = FirstConnection(defaults: preferences)
        autoSetup = preferences?.object(forKey: "MDisplay.autoSetup") as? Bool ?? true
        rackOverride = preferences?.object(forKey: "MDisplay.macProRack") as? Bool
        self.output = signalService ?? NativeOutput()
        self.clock = clock
        self.preferences.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &updates)
        self.levels.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &updates)
        if observe {
            self.preferences.bindAppearance(to: .shared).store(in: &updates)
        }
        refresh()
        guard observe || backlight != nil else { return }
        keys.screens = { [weak self] in
            guard let self, !self.locked, !self.levels.isSliding else { return [] }
            return self.displays
        }
        keys.onReading = { [weak self] reading in
            guard let self else { return }
            self.levels.receive(reading)
        }
        keys.nativePanel = { [weak self] screens in
            guard let self else { return nil }
            let system = screens.filter { self.levels[$0.id].reading?.method == .system }
            guard system.count == 1, let panel = system.first, panel.builtIn else { return nil }
            return panel.id
        }
        guard observe else { return }
        keys.connect()
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .filter { ($0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier == ProcessInfo.processInfo.processIdentifier }
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.keys.update()
                if !self.locked, (self.selected?.builtIn == true || self.overview), !self.levels.isSliding {
                    self.refresh()
                }
            }
            .store(in: &updates)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .debounce(for: .milliseconds(450), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &updates)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.resetBaseline()
                self?.rescan()
                self?.keys.suspended = false
            }
            .store(in: &updates)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.keys.suspended = true
                self?.levels.cancelSlides()
                self?.resetBaseline()
                self?.cancelChanges()
            }
            .store(in: &updates)
    }

    var locked: Bool { busy != nil || preview != nil }
    var selected: Display? { displays.first(where: { $0.id == selection }) }
    var suggestion: Suggestion? {
        guard let selected else { return nil }
        if let manual, selected.choices.contains(manual) {
            return Suggestion(mode: manual, reason: "You selected this desktop mode from the list for this connection.")
        }
        return Advisor.recommend(for: selected)
    }

    var bestSetupActive: Bool {
        if let screen = selected, let options = OutputOptions(display: screen) {
            return !hasOutputEdits && options.active == options.recommended
        }
        guard manual == nil, let screen = selected, let current = screen.current,
              let suggested = suggestion, current.sameSettings(as: suggested.mode),
              let formats, formats.display == screen.id else { return false }
        return formats.active == formats.best
    }

    private func focus(_ id: Display.Identity?) {
        workflow = UUID()
        restorePlan = nil
        selection = id
        pendingMirror = nil
        pendingOutput = nil
        pendingRole = nil
        pendingPanel = nil
        manual = nil
        stagedFormat = nil
        stagedHDR = nil
        formats = selected?.link?.signal
        capabilities = selected?.link?.advertised
        followWithColor = nil
    }

    func select(_ id: Display.Identity?, preservingEdits: Bool = false) {
        guard !locked, let id, displays.contains(where: { $0.id == id }) else { return }
        cancelArrangement()
        // Returning from Overview or Settings can resume the draft for this screen.
        // A new display or an explicit restore still starts with a fresh selection.
        if !preservingEdits || selection != id || !hasOutputEdits { focus(id) }
        overview = false
        showingSettings = false
        message = nil
    }

    func showOverview() {
        guard !locked else { return }
        overview = true
        showingSettings = false
        message = nil
    }

    func showSettings() {
        guard !locked else { return }
        cancelArrangement()
        overview = false
        showingSettings = true
        message = nil
    }

    func forget(_ id: String) {
        first.forget(id)
        preferences.forget(id)
    }

    /// Explicitly capture an already-connected display without altering its output.
    @discardableResult
    func saveCurrent(_ id: Display.Identity) -> Bool {
        guard !locked, !levels.isSliding else { return false }
        refresh()
        guard let screen = displays.first(where: { $0.id == id }), screen.restriction == nil,
              let mode = screen.current, preferences.remember, preferences.record(screen)?.remember == true else { return false }
        first.markHandled(screen)
        preferences.save(screen) { profile in
            profile.mode = SavedMode(mode)
            profile.hdr = screen.hdr
            profile.verifiedOutput = OutputOptions(display: screen) != nil
            profile.rotation = screen.rotation
            profile.profileID = screen.profiles?.active.id
            profile.signal = screen.currentColor.map(SavedSignal.init)
            if let brightness, brightness.display == screen.id { profile.brightness = brightness.level.percent }
        }
        return preferences.saved(screen) != nil
    }

    func chooseRack(_ rack: Bool) {
        guard !locked, computer.identifier == "Mac14,8" else { return }
        rackOverride = rack
        settings?.set(rack, forKey: "MDisplay.macProRack")
        refresh()
    }

    private func resetBaseline() {
        nextSetup?.cancel()
        nextSetup = nil
        useBaseline = true
    }

    func rescan() {
        refresh()
        levels.refreshAll(force: true)
    }

    func refresh() {
        // The OS briefly removes a display while renegotiating a color format. Reconcile
        // the screen list after the operation reads the same physical display back.
        guard !negotiatingSignal else { return }
        do {
            let previous = displays
            let old = selected
            var fresh = try service.scan()
            if computer.identifier == "Mac14,8" {
                for index in fresh.indices {
                    if let port = fresh[index].link?.port {
                        fresh[index].link?.port = computer.sockets.first { $0.id == port.id }
                    }
                }
            }
            if let pending = preview {
                let active = fresh.first { $0.id == pending.id }
                let matches: Bool
                var requiresIndependentScreen = true
                switch pending.change {
                case .desktop(_, let mode):
                    matches = active?.current?.id == mode.id && active?.current?.sameSettings(as: mode) == true
                case .output(let change):
                    matches = change.matches(active, proposed: true)
                case .role(let role):
                    requiresIndependentScreen = false
                    matches = DisplayLayout(fresh) == role.observed
                case .mirror(let change):
                    requiresIndependentScreen = false
                    matches = change.current(fresh) == change.proposed
                case .panel(let panel):
                    requiresIndependentScreen = false
                    matches = active.flatMap(PanelState.init) == panel.confirmed
                case .combined(let pair):
                    let catalog = active?.link?.catalog(from: pair.source)
                    matches = pair.matches(active) && catalog?.source == pair.source && catalog?.active == pair.signal
                case .hdr(let oldState):
                    matches = active?.hdr == !oldState
                case .format(let change):
                    let current = active?.link?.catalog(from: change.catalog.source)
                    matches = change.sameOutput(active) && current?.active == change.proposed
                }
                if (!requiresIndependentScreen || active?.canConfigure == true) && matches {
                    confirmed = true
                } else if !confirmed && (active == nil || pending.deadline - clock() > 12) {
                    // A timing change may temporarily remove a display from the online list.
                    // Keep the same selection and the rollback timer while the link settles.
                    return
                } else {
                    finish()
                    updateConnections(fresh)
                    displays = fresh
                    message = "Preview ended because the display or active settings changed. Check the current settings."
                    focus(active?.id ?? displays.first?.id)
                    return
                }
            }
            updateConnections(fresh)
            displays = fresh
            if selected == nil || (!locked && !hasOutputEdits && selected?.builtIn == true && previous.allSatisfy(\.builtIn)) {
                if selection != displays.first?.id { focus(displays.first?.id) }
            }
            if selected?.current != old?.current || selected?.hdr != old?.hdr || selected?.canConfigure != true ||
               selected?.link?.connection != old?.link?.connection ||
               selected?.link?.advertised != old?.link?.advertised {
                capabilities = nil
                if preview == nil { formats = nil }
            }
            if let manual, selected?.choices.contains(manual) != true { self.manual = nil }
            if formats?.source == .system || formats?.source == .windowServer || selected?.link?.signal != nil {
                formats = selected?.link?.signal
            }
            if preview == nil {
                if selected?.link?.connection != old?.link?.connection { stagedHDR = nil }
                if selected?.current != old?.current || selected?.link?.connection != old?.link?.connection {
                    manual = nil
                    stagedFormat = nil
                }
                if selected?.hdr != old?.hdr { stagedHDR = nil; stagedFormat = nil }
                normalizeEdits()
            }
            if !showingSettings && !overview && old != nil && old?.id != selection && !fresh.contains(where: { $0.id == old?.id }) {
                overview = true
            }
            if let advertised = selected?.link?.advertised { capabilities = advertised }
            scheduleSetup()
        } catch {
            if preview == nil { displays = []; focus(nil) }
            confirmed = false
            message = error.localizedDescription
        }
    }

    /// A transient blank during mode negotiation must not count as unplugging.
    /// Session-only cable annotations leave with the connection, not the Overview page.
    private func updateConnections(_ fresh: [Display]) {
        for old in displays where !old.builtIn {
            let new = fresh.first { $0.id == old.id }
            if new == nil || new?.link?.connection != old.link?.connection {
                portAssignments.removeValue(forKey: old.id)
                cableLabels.removeValue(forKey: old.id)
                beforeDolby.removeValue(forKey: old.id)
            }
        }
        preferences.register(fresh)
        first.observe(fresh, enabled: true, baseline: useBaseline)
        useBaseline = false
    }

    private var setupCandidate: Display? {
        first.next(in: displays, restoring: preferences.restorable, allowNew: autoSetup)
    }

    /// Let the operating system finish negotiating the cable before selecting a mode.
    private func scheduleSetup() {
        guard !terminating, !closing, !locked, nextSetup == nil, let candidate = setupCandidate else { return }
        nextSetup = Task { [weak self, setupDelay] in
            do { try await Task.sleep(for: setupDelay) } catch { return }
            guard let self else { return }
            if self.levels.isSliding || self.keys.adjusting || self.hasOutputEdits || self.arrangementSession != nil {
                // An incoming connection must not discard a pending edit or
                // interrupt a live slider by selecting a different screen.
                self.nextSetup = nil
                self.scheduleSetup()
                return
            }
            self.refresh()
            self.nextSetup = nil
            guard !self.closing, !self.locked, let ready = self.setupCandidate else { return }
            guard ready.id == candidate.id, ready.current == candidate.current, ready.link == candidate.link else {
                self.scheduleSetup()
                return
            }
            self.select(ready.id)
            if let saved = self.preferences.saved(ready) {
                self.first.markHandled(ready)
                self.resumeSettings(saved, on: ready.id)
            } else {
                self.useBest()
            }
            self.scheduleSetup()
        }
    }

    func useBest() {
        guard !locked, !levels.isSliding, let screen = selected, screen.restriction == nil,
              let best = Advisor.recommend(for: screen)?.mode, let current = screen.current else { return }
        first.markHandled(screen)
        discardEdits()
        if let options = OutputOptions(display: screen) {
            guard let next = options.recommended else {
                message = "No verified recommendation for the current dynamic range."
                return
            }
            if next == options.active {
                preferences.save(screen) {
                    $0.mode = SavedMode(current)
                    $0.signal = SavedSignal(next.signal.format)
                    $0.hdr = screen.hdr
                    $0.rotation = screen.rotation
                    $0.verifiedOutput = true
                }
                message = "Using the recommended output."
            } else if let change = OutputChange(display: screen, to: next) {
                queueOutput(change, on: screen)
            }
            return
        }
        if !best.sameSettings(as: current) {
            followWithColor = screen.id
            tryMode()
            if preview == nil { followWithColor = nil }
        } else {
            preferences.save(screen) { $0.mode = SavedMode(current) }
            checkBestSignal(on: screen.id)
        }
    }

    private func checkBestSignal(on id: Display.Identity) {
        let token = workflow
        Task { [weak self] in
            guard let self, self.workflow == token, self.selection == id, !self.locked else { return }
            await self.inspectFormats()
            guard self.workflow == token, self.selection == id, !self.locked, !self.closing else { return }
            if self.selected?.canUseColorCatalog == true, let catalog = self.formats {
                if catalog.best != catalog.active, self.selected?.link?.needsReview(catalog.best) == true {
                    self.message = "The driver flags this color depth. To try it, select the recommended format manually and click Apply."
                    self.presentPreview?()
                } else if catalog.best != catalog.active { await self.tryFormat(catalog.best) }
                else {
                    if let screen = self.selected { self.preferences.save(screen) { $0.signal = SavedSignal(catalog.active) } }
                    self.message = "Using the best available desktop and signal."
                }
            } else if self.message == nil {
                self.message = "Best desktop in use. macOS manages color because the active format couldn’t be verified."
            }
        }
    }

    /// New profiles restore one verified physical setup. Older profiles and
    /// connections without complete timings retain the staged fallback.
    func resumeSettings(_ saved: RememberedDisplay, on id: Display.Identity) {
        guard !locked, !levels.isSliding, let screen = selected, screen.id == id, screen.restriction == nil,
              saved.id == FirstConnection.fingerprint(screen), preferences.saved(screen) != nil else { return }
        var remaining = saved
        if let angle = saved.rotation, screen.rotation != angle && !screen.rotatable {
            message = "The saved rotation is unavailable on this connection."
            return
        }
        let profile = screen.profiles?.options.first { $0.id == saved.profileID }
        if saved.profileID != nil && profile == nil {
            message = "The saved ColorSync profile is unavailable. Choose an installed profile in Output."
            return
        }
        if saved.verifiedOutput == true {
            guard let mode = saved.mode, let signal = saved.signal, let options = OutputOptions(display: screen) else {
                message = "The saved physical output can’t be verified on this connection. Settings are unchanged."
                return
            }
            let desktop = mode.match(screen, rotation: saved.rotation)
            let matching = options.entries.filter {
                $0.mode == desktop && SavedSignal($0.signal.format) == signal &&
                (saved.hdr == nil || saved.hdr == $0.signal.hdr)
            }
            guard matching.count == 1, let entry = matching.first else {
                message = "This connection doesn’t offer the saved output combination. Review Output before applying."
                return
            }
            remaining.verifiedOutput = nil
            remaining.mode = nil
            remaining.hdr = nil
            remaining.signal = nil
            remaining.rotation = nil
            remaining.profileID = nil
            if let change = OutputChange(display: screen, to: entry, rotation: saved.rotation, profile: profile) {
                queueOutput(change, on: screen, remaining: remaining)
                return
            }
        } else if saved.signal?.dynamicRange == "Dolby Vision" {
            message = "The saved Dolby Vision configuration is unavailable. The current settings are unchanged."
            return
        } else if let savedMode = saved.mode, savedMode.adaptive != nil {
            // A reconnected driver may still enumerate an old adaptive ID
            // after its new timing list has lost that refresh rate. Use the
            // same intersection and read-back as a manual Output change.
            guard let mode = savedMode.match(screen, rotation: saved.rotation),
                  let list = DesktopOptions(display: screen),
                  let choice = list.entries.first(where: { $0.mode == mode }) else {
                message = "This connection doesn’t offer the saved variable refresh rate."
                return
            }
            remaining.mode = nil
            remaining.rotation = nil
            remaining.profileID = nil
            if let change = OutputChange(display: screen, to: nil, rotation: saved.rotation,
                                         profile: profile, desktop: choice) {
                guard change.valid(on: screen) else {
                    message = "Review the variable refresh rate in Output for this connection."
                    return
                }
                queueOutput(change, on: screen, remaining: remaining)
                return
            }
        } else if saved.rotation != nil || profile != nil {
            remaining.rotation = nil
            remaining.profileID = nil
            if let change = OutputChange(display: screen, to: nil, rotation: saved.rotation, profile: profile) {
                queueOutput(change, on: screen, remaining: remaining)
                return
            }
        }
        if let mode = remaining.mode {
            guard let target = mode.match(screen) else {
                message = "This connection doesn’t offer the saved desktop. Review the best available mode."
                return
            }
            remaining.mode = nil
            if screen.current?.sameSettings(as: target) != true {
                manual = target
                tryMode()
                if preview != nil { restorePlan = remaining }
                return
            }
        }
        if let state = remaining.hdr {
            guard let active = screen.hdr else { message = "The saved HDR switch is unavailable on this connection."; return }
            remaining.hdr = nil
            if active != state {
                tryHDR()
                if preview != nil { restorePlan = remaining }
                return
            }
        }
        let token = workflow
        Task { [weak self] in
            guard let self, self.workflow == token, self.selection == id, !self.locked else { return }
            if let signal = remaining.signal {
                await self.inspectFormats()
                guard self.workflow == token, self.selection == id else { return }
                // QuartzCore may start reporting a physical catalog after a
                // reconnect. A remembered per-desktop choice still belongs to
                // its original provider and must resolve on this exact mode.
                if let list = self.formats, signal.match(list) == nil,
                   let alternate = self.selected?.link?.windowServerSignal,
                   alternate.display == id, alternate.source == .windowServer,
                   alternate.active.sameColor(as: list.active), signal.match(alternate) != nil {
                    self.formats = alternate
                }
                guard let list = self.formats, let mode = signal.match(list) else {
                    self.message = "The saved signal isn’t available. The current signal was left in place."
                    return
                }
                remaining.signal = nil
                if list.active != mode {
                    guard self.selected?.link?.needsReview(mode) != true else {
                        self.message = "The driver flags this color depth. Select the saved format and click Apply to try it."
                        if !self.closing { self.presentPreview?() }
                        return
                    }
                    await self.tryFormat(mode)
                    if self.preview != nil { self.restorePlan = remaining }
                    return
                }
            }
            if let brightness = remaining.brightness {
                await self.levels.probe(id, force: true)?.value
                guard self.workflow == token, self.selection == id, !self.locked else { return }
                let entry = self.levels[id]
                guard let previous = entry.reading, entry.blocked == nil, entry.error == nil else {
                    self.message = "Couldn’t restore brightness. " + entry.label
                    self.scheduleSetup()
                    return
                }
                let restored = await self.commitBrightness(brightness, expecting: previous)
                guard self.workflow == token, self.selection == id else { return }
                guard restored else {
                    self.message = "Couldn’t restore brightness. " +
                        (self.levels[id].error ?? BrightnessError.changed.localizedDescription)
                    self.scheduleSetup()
                    return
                }
            }
            self.message = "Saved settings checked for this connection."
            self.scheduleSetup()
        }
    }

    private func begin(_ change: Preview.Change, on id: Display.Identity) {
        switch change {
        case .role: pendingRole = nil
        case .mirror: pendingMirror = nil
        case .panel: pendingPanel = nil
        case .output:
            pendingOutput = nil
            manual = nil
            stagedFormat = nil
            stagedHDR = nil
        case .desktop, .combined: manual = nil; stagedFormat = nil; pendingOutput = nil
        case .format: stagedFormat = nil
        case .hdr: stagedHDR = nil; stagedFormat = nil
        }
        preview = Preview(id: id, change: change, deadline: clock() + 15)
        seconds = 15
        confirmed = false
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                self?.tick()
            }
        }
        refresh()
        if preview != nil && !closing { presentPreview?() }
    }

    func tryMode() {
        guard !locked, !levels.isSliding, let screen = selected, screen.restriction == nil,
              let original = screen.current, let target = suggestion?.mode,
              screen.choices.contains(target), !target.sameSettings(as: original) else { return }
        first.markHandled(screen)
        message = nil
        formats = nil
        do {
            try service.set(target, on: screen.id, expecting: original)
            begin(.desktop(original, target), on: screen.id)
        } catch {
            message = error.localizedDescription
            refresh()
        }
    }

    func tryHDR() {
        guard !locked, !levels.isSliding, let screen = selected, screen.canConfigure, let state = screen.hdr else { return }
        first.markHandled(screen)
        message = nil
        formats = nil
        do {
            try service.changeHDR(on: screen.id, from: state)
            begin(.hdr(previous: state), on: screen.id)
        } catch {
            message = error.localizedDescription
            refresh()
        }
    }

    func tick() {
        guard let preview else { return }
        let remaining = max(0, Int(ceil(preview.deadline - clock())))
        if remaining != seconds {
            seconds = remaining
            if !confirmed && remaining > 0 { refresh() }
        }
        if remaining == 0 { revert() }
    }

    func keep() {
        tick()
        guard preview != nil, confirmed else { return }
        refresh()
        guard let pending = preview, confirmed else { return }
        let checkColor = followWithColor == pending.id
        let next = restorePlan
        if case .mirror = pending.change {
            finish()
            message = "Mirror resolution kept for this connection."
            scheduleSetup()
            return
        }
        if case .panel = pending.change {
            finish()
            message = "Built-in settings kept. macOS may restore the previous desktop when MDisplay quits."
            scheduleSetup()
            return
        }
        if case .role = pending.change {
            // Arrangement is scoped to this desktop. A remembered monitor
            // must never start mirroring the user's windows automatically.
            finish()
            message = "Arrangement kept until MDisplay quits."
            scheduleSetup()
            return
        }
        if let screen = selected {
            preferences.save(screen) { record in
                record.verifiedOutput = nil
                switch pending.change {
                case .desktop(_, let mode):
                    record.mode = SavedMode(mode)
                    if next == nil { record.signal = nil }
                case .output(let change):
                    record.verifiedOutput = change.controlsSignal
                    record.mode = SavedMode(change.after.mode)
                    record.signal = change.after.signal.map { SavedSignal($0.format) }
                    record.hdr = change.after.hdr
                    record.rotation = change.after.rotation
                    if change.changesProfile { record.profileID = change.after.profile?.id }
                case .combined(let pair):
                    record.mode = SavedMode(pair.mode)
                    record.signal = SavedSignal(pair.signal)
                case .hdr(let old):
                    record.hdr = !old
                    if next == nil { record.signal = nil }
                case .role, .mirror, .panel: break
                case .format(let change):
                    record.signal = SavedSignal(change.proposed)
                    if change.catalog.source == .windowServer, let mode = change.mode {
                        record.mode = SavedMode(mode)
                        record.hdr = change.hdr
                    }
                }
            }
        }
        finish()
        if let next { resumeSettings(next, on: pending.id); return }
        if checkColor {
            checkBestSignal(on: pending.id)
            return
        }
        switch pending.change {
        case .desktop, .combined, .output:
            message = "Kept until MDisplay quits. macOS then restores its saved desktop."
        default:
            message = "Setting kept. macOS or your display may retain it after MDisplay quits."
        }
        scheduleSetup()
    }

    func revert() {
        guard let pending = preview else { return }
        finish()
        do {
            let verified: Bool
            switch pending.change {
            case .panel(let preview):
                busy = "Restoring built-in display settings…"
                negotiatingSignal = true
                Task {
                    let transaction = PanelTransaction(service: service, change: preview.change, delay: signalDelay)
                    let restored = await transaction.restore(from: preview.confirmed)
                    negotiatingSignal = false
                    refresh()
                    message = restored ? "Previous settings restored." : "Check the built-in display in System Settings."
                    completeOperation()
                }
                return
            case .mirror(let change):
                busy = "Restoring mirror resolution…"
                negotiatingSignal = true
                Task {
                    let transaction = MirrorTransaction(service: service, change: change, delay: signalDelay)
                    let restored = await transaction.restore()
                    negotiatingSignal = false
                    refresh()
                    message = restored ? "Previous mirror resolution restored." : FormatError.verify.localizedDescription
                    completeOperation()
                }
                return
            case .role(let role):
                busy = "Restoring the display arrangement…"
                negotiatingSignal = true
                Task {
                    let transaction = DisplayRoleTransaction(service: service, change: role.change, delay: signalDelay)
                    let restored = await transaction.restore(from: role.observed)
                    negotiatingSignal = false
                    refresh()
                    message = restored ? "Previous arrangement restored." : ArrangementFailure.unconfirmed.localizedDescription
                    completeOperation()
                }
                return
            case .desktop(let original, let proposed):
                try service.set(original, on: pending.id, expecting: proposed)
                refresh()
                verified = selected?.id == pending.id && selected?.current?.sameSettings(as: original) == true
            case .output(let change):
                busy = "Restoring display settings…"
                negotiatingSignal = true
                Task {
                    let transaction = OutputTransaction(service: service, change: change, delay: signalDelay)
                    let restored = await transaction.restore()
                    negotiatingSignal = false
                    refresh()
                    let current = displays.first { $0.id == change.id }
                    message = restored || change.matches(current, proposed: false)
                        ? "Previous settings restored." : restorationWarning(change.id, port: change.connection)
                    completeOperation()
                }
                return
            case .combined(let pair):
                busy = "Restoring display settings…"
                negotiatingSignal = true
                Task {
                    let restored = await restoreCombined(pair)
                    negotiatingSignal = false
                    refresh()
                    message = restored ? "Previous settings restored." : restorationWarning(pair.id, port: pair.port)
                    completeOperation()
                }
                return
            case .hdr(let previous):
                try service.changeHDR(on: pending.id, from: !previous)
                refresh()
                verified = selected?.id == pending.id && selected?.hdr == previous
            case .format(let change):
                busy = "Restoring signal…"
                negotiatingSignal = true
                Task { await restoreFormat(change) }
                return
            }
            message = verified ? "Previous settings restored." : "Couldn’t verify the restored settings. Check Displays in System Settings."
        } catch {
            refresh()
            message = "Couldn’t restore this preview. Check Displays in System Settings. " + error.localizedDescription
        }
    }

    private func finish() {
        followWithColor = nil
        restorePlan = nil
        timer?.cancel()
        timer = nil
        preview = nil
        seconds = 0
        confirmed = false
    }

    func cancelChanges() {
        cancelArrangement()
        workflow = UUID()
        nextSetup?.cancel()
        nextSetup = nil
        closing = busy != nil
        revert()
    }

    func prepareToQuit(_ completion: @escaping () -> Void) -> Bool {
        terminating = true
        cancelChanges()
        let pending = levels.finishSlides()
        guard busy != nil || !pending.isEmpty else { return false }
        let finish: () -> Void = {
            if pending.isEmpty { completion(); return }
            Task { @MainActor in
                for worker in pending { await worker.value }
                completion()
            }
        }
        if busy == nil { finish() } else { quitCallback = finish }
        return true
    }

    private func completeOperation() {
        busy = nil
        if closing {
            closing = false
            revert()
        }
        if busy == nil {
            let done = quitCallback
            quitCallback = nil
            if let done { done() } else { scheduleSetup() }
        }
    }

    var canReadMonitor: Bool {
        guard let selected, selected.canConfigure else { return false }
        let id = selected.id
        return MonitorHardware.available && id.vendor != 0 && id.model != 0 &&
            displays.filter { $0.id.vendor == id.vendor && $0.id.model == id.model && $0.id.serial == id.serial }.count == 1
    }

    private func supportsControls(_ id: Display.Identity) -> Bool {
        guard let screen = selected, id == screen.id, screen.canConfigure, !screen.hdrActive,
              !terminating, !closing, !levels.isSliding, !keys.adjusting else { return false }
        return canReadMonitor || (id.simulated && !(controls is MonitorHardware))
    }

    func detectControls(for id: Display.Identity) async throws -> [MonitorReading] {
        guard !locked, supportsControls(id) else { throw MonitorError.unavailable }
        let token = workflow
        let readings = try await controls.discover(id)
        try Task.checkCancellation()
        guard !locked, token == workflow, supportsControls(id), Set(readings.map(\.port)).count <= 1,
              Set(readings.map(\.feature)).count == readings.count, readings.allSatisfy({
                $0.display == id && $0.feature.valid(current: $0.level.current, maximum: $0.level.maximum)
              }) else { throw MonitorError.changed }
        return readings
    }

    func setControl(_ target: UInt16, expecting prior: MonitorReading) async throws -> MonitorReading {
        guard !locked, supportsControls(prior.display),
              prior.feature.valid(current: target, maximum: prior.level.maximum) else { throw MonitorError.changed }
        let token = workflow
        busy = "Checking " + prior.feature.title.lowercased() + "…"
        defer { completeOperation() }
        do {
            let fresh = try await controls.adjust(target, expecting: prior)
            guard token == workflow, supportsControls(prior.display),
                  fresh.display == prior.display, fresh.port == prior.port, fresh.feature == prior.feature,
                  fresh.level.current == target, fresh.level.maximum == prior.level.maximum else {
                throw MonitorError.unconfirmed
            }
            return fresh
        } catch is BrightnessError {
            throw MonitorError.unconfirmed
        }
    }

    var canProbeBrightness: Bool {
        guard let selected else { return false }
        return levels[selected.id].blocked == nil
    }

    func report(for screen: Display) -> String {
        var result = screen.report
        guard screen.id == selection else { return result }
        if let brightness, brightness.display == screen.id {
            result += "\nLast brightness reading: \(Int(brightness.level.percent.rounded()))%"
        }
        if let capabilities = capabilities ?? screen.link?.advertised {
            result += "\nMonitor advertises: " + capabilities.colorSummary + "\nHDR metadata: " + capabilities.videoSummary
        }
        if let active = screen.currentColor {
            result += "\nLast reported signal: " + active.label
        } else if screen.canUseColorCatalog, let formats, formats.display == screen.id {
            result += "\nLast reported signal: " + formats.active.label
        }
        return result
    }

    /// The menu and Output share a stream without locking the slider while it moves.
    @discardableResult
    func slideBrightness(_ percent: Double, expecting reading: BrightnessReading, release: Bool) -> Bool {
        guard !terminating, !locked, !keys.adjusting, !closing else {
            if release { levels.finishSlide(reading.display) }
            return false
        }
        return levels.slide(percent, expecting: reading, release: release)
    }

    /// A single restore targets its own display, independent of the window's selection.
    @discardableResult
    func commitBrightness(_ level: Double, expecting reading: BrightnessReading) async -> Bool {
        guard !terminating, !locked, !keys.adjusting, !levels.isSliding,
              displays.contains(where: { $0.id == reading.display }) else { return false }
        busy = "Adjusting brightness…"
        defer { completeOperation() }
        return await levels.set(level, expecting: reading)
    }

    func adjustBrightness(to percent: Double? = nil) async {
        guard !locked, canProbeBrightness, let screen = selected else { return }
        if let percent {
            guard let previous = brightness, previous.display == screen.id else { return }
            if !(await commitBrightness(percent, expecting: previous)) {
                message = levels[screen.id].error ?? BrightnessError.changed.localizedDescription
            }
        } else {
            await levels.probe(screen.id, force: true)?.value
        }
    }

    func inspectFormats() async {
        guard !locked, !levels.isSliding, let screen = selected, screen.canConfigure else { return }
        busy = "Reading output formats…"
        message = nil
        formats = nil
        capabilities = nil
        defer { normalizeEdits(); completeOperation() }
        do {
            if let cached = screen.link?.advertised {
                capabilities = cached
            } else if canReadMonitor {
                let advertised = await monitor.capabilities(screen.id)
                guard selected?.id == screen.id, selected?.canConfigure == true,
                      selected?.current == screen.current, selected?.hdr == screen.hdr,
                      selected?.link?.connection == screen.link?.connection else {
                    throw FormatError.changed
                }
                capabilities = advertised
            }
            let result = try await output.read(screen.id)
            guard result.display == screen.id, selected?.canConfigure == true,
                  selected?.id == screen.id, selected?.current == screen.current,
                  selected?.hdr == screen.hdr, selected?.link?.connection == screen.link?.connection,
                  selected?.canUseColorCatalog == true else { throw FormatError.changed }
            formats = result
        } catch FormatError.missing {
            if capabilities == nil {
                message = "macOS didn’t provide a usable signal list. Try a direct cable or another refresh rate."
            }
        } catch { message = error.localizedDescription }
    }

    func tryFormat(_ target: OutputFormat) async {
        guard !locked, !levels.isSliding, let catalog = formats, let screen = selected, screen.canConfigure,
              screen.canUseColorCatalog, screen.id == catalog.display,
              catalog.options.contains(target), target != catalog.active else { return }
        let id = screen.id
        let change = ColorChange(catalog: catalog, proposed: target, mode: screen.current,
                                 port: screen.link?.connection, timing: screen.link?.now, hdr: screen.hdr)
        busy = "Verifying output…"
        first.markHandled(screen)
        message = nil
        negotiatingSignal = true
        defer { completeOperation() }
        do {
            if catalog.source == .windowServer {
                let fresh = try service.scan().first { $0.id == id }
                guard change.sameOutput(fresh), let current = fresh?.link?.catalog(from: .windowServer),
                      current.active == catalog.active, current.options.contains(target) else {
                    negotiatingSignal = false
                    refresh()
                    message = FormatError.changed.localizedDescription
                    return
                }
            }
            try await output.switchTo(target, from: catalog)
            let check = try await readSignal(id, using: catalog.source, expecting: target)
            guard selection == id, selected?.canConfigure == true, check.display == id,
                  check.active == target, check.options.contains(catalog.active) else { throw FormatError.verify }
            formats = check
            negotiatingSignal = false
            begin(.format(change), on: id)
        } catch {
            // A driver timeout can occur after the display changed. Only restore if the exact
            // requested format is active, and the old format is still in the compatible list.
            let detail = error.localizedDescription
            let restored = await recoverFormat(catalog.active, proposed: target, id: id, source: catalog.source, change: change)
            negotiatingSignal = false
            refresh()
            message = restored ? "Signal preview cancelled. " + detail : FormatError.verify.localizedDescription
        }
    }

    /// Give a direct link up to three short read-only checks to settle. Never retry a write
    /// and never fall back to a different provider during verification or recovery.
    private func readSignal(_ id: Display.Identity, using source: OutputCatalog.Source,
                            expecting target: OutputFormat? = nil) async throws -> OutputCatalog {
        let attempts = source == .simulation ? 1 : 3
        for attempt in 0..<attempts {
            if !id.simulated && (target != nil || attempt > 0) { try await Task.sleep(for: signalDelay) }
            do {
                let current = try await output.read(id, using: source)
                guard current.display == id, current.source == source else { throw FormatError.changed }
                if target == nil || current.active == target { return current }
            } catch {
                if attempt == attempts - 1 { throw error }
            }
        }
        throw FormatError.verify
    }

    private func recoverFormat(_ original: OutputFormat, proposed: OutputFormat, id: Display.Identity,
                               source: OutputCatalog.Source, change: ColorChange? = nil) async -> Bool {
        do {
            let current = try await readSignal(id, using: source)
            guard selection == id, selected?.canConfigure == true, current.display == id else { throw FormatError.changed }
            if let change, source == .windowServer {
                let fresh = try service.scan().first { $0.id == id }
                guard change.sameOutput(fresh), fresh?.link?.catalog(from: source)?.active == current.active else {
                    throw FormatError.changed
                }
            }
            if current.active == original { formats = current; return true }
            guard current.active == proposed, current.options.contains(original) else { throw FormatError.changed }
            try await output.switchTo(original, from: current)
            let check = try await readSignal(id, using: source, expecting: original)
            guard selection == id, check.display == id, check.active == original else { throw FormatError.verify }
            formats = check
            return true
        } catch { formats = nil; return false }
    }

    private func restoreFormat(_ change: ColorChange) async {
        let restored = await recoverFormat(change.catalog.active, proposed: change.proposed,
                                           id: change.catalog.display, source: change.catalog.source, change: change)
        negotiatingSignal = false
        refresh()
        message = restored ? "Previous signal restored." : FormatError.verify.localizedDescription
        completeOperation()
    }
}

/// The menus edit a proposal. Reverting a proposal is deliberately independent
/// of reverting a live preview, which must talk to the original display.
extension DisplayStore {
    var hasOutputEdits: Bool { pendingRole != nil || hasModeEdits }

    var hasModeEdits: Bool {
        guard let screen = selected else { return false }
        if pendingOutput != nil || pendingPanel != nil || pendingMirror != nil { return true }
        if let manual, screen.current?.sameSettings(as: manual) == false { return true }
        if let stagedHDR, stagedHDR != screen.hdr { return true }
        return stagedFormat != nil && stagedFormat != formats?.active
    }

    func stagePanel(_ edit: PanelEdit, on id: Display.Identity) {
        guard !locked, pendingRole == nil, let screen = selected, screen.id == id,
              let original = PanelState(screen) else { return }
        let state = pendingPanel?.target ?? original
        guard state.accepts(edit, on: screen) else { return }
        let target = state.editing(edit, original: original)
        let change = PanelChange(before: original, target: target)
        guard target == original || change.valid(on: screen) else { return }
        pendingPanel = target == original ? nil : change
        message = nil
    }

    private func applyPanel(_ change: PanelChange, screen: Display) async {
        guard change.valid(on: screen) else { return }
        let token = workflow
        busy = "Checking built-in display settings…"
        negotiatingSignal = true
        message = nil
        defer { completeOperation() }
        let operation = PanelTransaction(service: service, change: change, delay: signalDelay)
        let result = await operation.apply { self.workflow == token && !self.closing && !self.terminating }
        negotiatingSignal = false
        switch result {
        case .verified(let state):
            let summary = change.summary(on: screen, mac: computer)
            begin(.panel(PanelPreview(change: change, confirmed: state, summary: summary)), on: screen.id)
        case .failed(let restored):
            refresh()
            message = restored ? "Couldn’t confirm that combination. Review the current settings." :
                "Couldn’t verify recovery. Check the built-in display in System Settings."
        }
    }

    func stageRole(_ role: DisplayRole, on id: Display.Identity) {
        guard !locked, !hasModeEdits, id == selection,
              let menu = DisplayRoleMenu(displays, for: id), menu.choices.contains(role) else { return }
        pendingRole = menu.change(to: role)
        message = nil
    }

    func stageMirror(_ signal: SystemSignal, on id: Display.Identity) {
        guard !locked, pendingRole == nil, id == selection,
              let menu = MirrorOutputOptions(displays, for: id),
              signal == menu.active || menu.targets.contains(signal) else { return }
        pendingMirror = MirrorOutputChange(menu, target: signal)
        message = nil
    }

    private func applyMirror(_ change: MirrorOutputChange) async {
        guard change.valid(displays) else { normalizeEdits(); return }
        let token = workflow
        let transaction = MirrorTransaction(service: service, change: change, delay: signalDelay)
        busy = "Checking mirror resolution…"
        negotiatingSignal = true
        message = nil
        defer { completeOperation() }
        let result = await transaction.apply()
        pendingMirror = nil
        let restored: Bool
        switch result {
        case .verified:
            if token == workflow && !closing && !terminating {
                negotiatingSignal = false
                begin(.mirror(change), on: change.id)
                return
            }
            restored = await transaction.restore()
        case .failed(let back): restored = back
        }
        negotiatingSignal = false
        refresh()
        message = restored ? "The mirror resolution wasn’t applied. The previous signal is active." : FormatError.verify.localizedDescription
    }

    func openArrangement() {
        guard overview, !locked, !hasOutputEdits, arrangementSession == nil, proposedArrangement == nil,
              ArrangementSettings.available(displays) else { return }
        guard let layout = DisplayLayout(displays) else {
            message = "macOS didn’t provide an editable layout. Check mirrored or inactive displays."
            return
        }
        // Use the last scan, without polling the display hardware while opening.
        arrangementSession = ArrangementSession(layout: layout)
    }

    func proposeArrangement(_ change: DisplayRoleChange, from session: ArrangementSession) {
        guard session.id == arrangementSession?.id, change.before == session.layout, change.positionsOnly else { return }
        proposedArrangement = change
    }

    private func cancelArrangement() {
        proposedArrangement = nil
        if arrangementSession != nil { arrangementSession = nil }
    }

    // Wait until the editor has actually closed before presenting a confirmation.
    func arrangementDismissed() {
        guard let change = proposedArrangement else { return }
        proposedArrangement = nil
        let token = workflow
        Task { [weak self] in
            guard let self, self.workflow == token, self.arrangementSession == nil else { return }
            await self.applyArrangement(change)
        }
    }

    func applyArrangement(_ change: DisplayRoleChange) async {
        guard !locked, !closing, !terminating, !levels.isSliding, !keys.adjusting,
              !hasOutputEdits, overview, change.positionsOnly, change.before == DisplayLayout(displays),
              let verified = change.before.rearranging(to: change.target),
              let screen = displays.first(where: { $0.id == verified.id }) else {
            message = "The layout changed or another adjustment is in progress. Open Arrange again."
            return
        }
        await applyRole(verified, screen: screen)
    }

    private func applyRole(_ change: DisplayRoleChange, screen: Display) async {
        guard !hasModeEdits, screen.id == change.id,
              DisplayLayout(displays) == change.before else { return }
        let token = workflow
        first.markHandled(screen)
        busy = "Checking display arrangement…"
        negotiatingSignal = true
        message = nil
        defer { completeOperation() }
        let transaction = DisplayRoleTransaction(service: service, change: change, delay: signalDelay)
        do {
            let role = try await transaction.apply()
            if token != workflow || closing || terminating {
                let restored = await transaction.restore(from: role.observed)
                negotiatingSignal = false
                refresh()
                if !restored { message = ArrangementFailure.unconfirmed.localizedDescription }
                return
            }
            negotiatingSignal = false
            begin(.role(role), on: change.id)
        } catch {
            negotiatingSignal = false
            refresh()
            message = error.localizedDescription
        }
    }

    func stageMenu(_ target: OutputTarget?, on id: Display.Identity) {
        guard !locked, pendingRole == nil, stagedFormat == nil || canCombineLinkEdits, stagedHDR == nil,
              let target, let screen = selected, screen.id == id, screen.restriction == nil else { return }
        switch target {
        case .signal(let value):
            guard stagedFormat == nil else { return }
            stageOutput(value, on: id)
        case .desktop(let value):
            guard let list = DesktopOptions(display: screen, preserving: stagedFormat),
                  list.entries.contains(value) else { return }
            let physical = OutputOptions(display: screen)
            if let physical {
                if value == list.active {
                    stageOutput(physical.active, on: id)
                    return
                }
                guard OutputMenu(physical: physical, desktop: list.selecting(value))?.selection == target else { return }
            }
            pendingOutput = OutputChange(display: screen, to: nil, rotation: pendingOutput?.after.rotation,
                                         profile: pendingOutput?.after.profile, desktop: value)
            manual = nil
            message = nil
        }
    }

    func stageOutput(_ target: OutputSelection?, on id: Display.Identity) {
        guard !locked, pendingRole == nil, let target, let screen = selected, screen.id == id,
              let options = OutputOptions(display: screen, pending: pendingOutput?.requested),
              options.entries.contains(target) else { return }
        if target.signal.dolby && !options.selection.signal.dolby {
            beforeDolby[id] = options.selection
        }
        pendingOutput = OutputChange(display: screen, to: target, rotation: pendingOutput?.after.rotation,
                                     profile: pendingOutput?.after.profile)
        manual = nil
        stagedFormat = nil
        stagedHDR = nil
        message = nil
    }

    func stageAppearance(rotation: DisplayRotation? = nil, profile: DisplayColorProfile? = nil,
                         on id: Display.Identity) {
        guard !locked, pendingRole == nil, let screen = selected, screen.id == id, screen.restriction == nil,
              manual == nil, stagedFormat == nil, stagedHDR == nil else { return }
        if rotation != nil && (!screen.rotatable || screen.rotation == nil) { return }
        if let profile, screen.profiles?.options.contains(profile) != true { return }
        pendingOutput = OutputChange(display: screen, to: pendingOutput?.requested,
                                     rotation: rotation ?? pendingOutput?.after.rotation,
                                     profile: profile ?? pendingOutput?.after.profile, desktop: pendingOutput?.desktop)
        message = nil
    }

    func stageDolby(_ enabled: Bool, on id: Display.Identity) {
        guard !locked, let screen = selected, screen.id == id,
              let options = OutputOptions(display: screen, pending: pendingOutput?.requested),
              options.canSwitchDolby else { return }
        stageOutput(options.changingDolby(enabled, returningTo: beforeDolby[id]), on: id)
    }

    /// If the driver hides physical modes, the desktop and current-format
    /// pickers remain available. HDR then requires a separate preview because
    /// there is no verified HDR format list to intersect with those edits.
    func stageDesktop(_ mode: Mode) {
        guard !locked, pendingRole == nil, pendingOutput == nil, stagedHDR == nil, let screen = selected, screen.restriction == nil, screen.choices.contains(mode) else { return }
        manual = screen.current?.sameSettings(as: mode) == true ? nil : mode
        message = nil
    }

    func stageFormat(_ format: OutputFormat) {
        guard !locked, pendingRole == nil, stagedHDR == nil, let catalog = formats, colorsForDraft.contains(format),
              selected?.restriction == nil, selected?.canUseColorCatalog == true else { return }
        stagedFormat = format == catalog.active ? nil : format
        message = nil
    }

    func stageHDR(_ enabled: Bool) {
        guard !locked, pendingRole == nil, pendingOutput == nil, manual == nil, stagedFormat == nil, let screen = selected,
              screen.hasIndependentHDR, let current = screen.hdr else { return }
        stagedHDR = current == enabled ? nil : enabled
        message = nil
    }

    private func normalizeEdits() {
        if let pendingMirror, pendingMirror.id != selection || !pendingMirror.valid(displays) {
            self.pendingMirror = nil
            message = "The mirror source or connection changed. Choose the resolution again."
        }
        if let pendingPanel, selected.map(pendingPanel.valid) != true {
            self.pendingPanel = nil
            message = "The built-in settings changed. Review the current settings again."
        }
        if let pendingRole, pendingRole.id != selection || pendingRole.before != DisplayLayout(displays) {
            self.pendingRole = nil
            message = "The arrangement changed. Choose how to use this display again."
        }
        if (manual != nil || (stagedFormat != nil && formats?.source != .windowServer) || stagedHDR != nil),
           let screen = selected, outputMenu(for: screen)?.physical != nil {
            manual = nil
            stagedFormat = nil
            stagedHDR = nil
        }
        if let pendingOutput, selected.map(pendingOutput.valid) != true {
            self.pendingOutput = nil
            stagedFormat = nil
            message = "The connection changed. Review the available output settings again."
        }
        if let manual, selected?.current?.sameSettings(as: manual) == true { self.manual = nil }
        if let value = stagedFormat, value == formats?.active || !colorsForDraft.contains(value) ||
           selected?.canUseColorCatalog != true {
            if pendingOutput != nil {
                pendingOutput = nil
                message = "The selected format is no longer available. Review both settings again."
            }
            stagedFormat = nil
        }
        if stagedHDR == selected?.hdr || selected?.hasIndependentHDR != true { stagedHDR = nil }
    }

    func discardEdits() {
        guard !locked else { return }
        pendingRole = nil
        pendingMirror = nil
        pendingPanel = nil
        pendingOutput = nil
        manual = nil
        stagedFormat = nil
        stagedHDR = nil
        message = nil
    }

    func applyEdits(on id: Display.Identity) async {
        guard !locked, !closing, !terminating, !levels.isSliding, !keys.adjusting,
              let screen = selected, screen.id == id,
              hasOutputEdits else { return }
        if let change = pendingRole {
            await applyRole(change, screen: screen)
            return
        }
        if let change = pendingMirror {
            await applyMirror(change)
            return
        }
        if let change = pendingPanel {
            await applyPanel(change, screen: screen)
            return
        }
        guard screen.canConfigure else { return }
        if let change = pendingOutput {
            guard change.valid(on: screen) else { return }
            if let desired = stagedFormat {
                guard canCombineLinkEdits, let catalog = formats, colorsForDraft.contains(desired),
                      let entry = change.desktop, let prior = screen.current else { return }
                await applyCombined(screen: screen, prior: prior, mode: entry.mode, catalog: catalog,
                                    desired: desired, desktop: entry)
                return
            }
            await applyOutput(change, screen: screen)
            return
        }
        if stagedHDR != nil {
            guard screen.hasIndependentHDR, manual == nil, stagedFormat == nil else { return }
            tryHDR()
            return
        }
        guard screen.restriction == nil, let prior = screen.current else { return }
        if let mode = manual, !screen.choices.contains(mode) { return }
        if let signal = stagedFormat {
            guard screen.canUseColorCatalog, let catalog = formats, catalog.display == id, catalog.options.contains(signal),
                  signal != catalog.active else { return }
            if let mode = manual, !prior.sameSettings(as: mode) {
                await applyCombined(screen: screen, prior: prior, mode: mode, catalog: catalog, desired: signal)
            } else {
                await tryFormat(signal)
            }
        } else if let mode = manual, !prior.sameSettings(as: mode) {
            tryMode()
        }
    }

    private func queueOutput(_ change: OutputChange, on screen: Display, remaining: RememberedDisplay? = nil) {
        if let signal = change.after.signal, change.before.signal != signal, screen.link?.needsReview(signal) == true {
            pendingOutput = change
            message = "The driver flags this color depth. Review the selection and click Apply to try it."
            presentPreview?()
            return
        }
        let token = workflow
        busy = "Preparing display settings…"
        Task {
            guard token == workflow, !closing, !terminating, selection == screen.id, !levels.isSliding,
                  !keys.adjusting else { completeOperation(); return }
            await applyOutput(change, screen: screen, remaining: remaining)
        }
    }

    private func applyOutput(_ change: OutputChange, screen: Display, remaining: RememberedDisplay? = nil) async {
        let token = workflow
        first.markHandled(screen)
        busy = "Checking the selected output…"
        negotiatingSignal = true
        message = nil
        defer { completeOperation() }
        let transaction = OutputTransaction(service: service, change: change, delay: signalDelay)
        let result = await transaction.apply { self.workflow == token && !self.closing && !self.terminating }
        negotiatingSignal = false
        switch result {
        case .verified:
            begin(.output(change), on: change.id)
            if preview != nil { restorePlan = remaining }
        case .failed(let reason, let restored):
            refresh()
            if restored {
                message = "Couldn’t apply this combination. " + reason
            } else if change.matches(displays.first { $0.id == change.id }, proposed: false) {
                message = "The preview couldn’t be confirmed. Your previous settings are active again."
            } else {
                message = restorationWarning(change.id, port: change.connection)
            }
        }
    }

    /// Only use the post-recovery scan. Never describe the draft or a
    /// replacement display as if it were the active signal on the old port.
    private func restorationWarning(_ id: Display.Identity, port: DisplayLink.Connection?) -> String {
        let prefix = "Couldn’t confirm the previous settings. "
        let action = " Check Displays in System Settings."
        guard let current = displays.first(where: { $0.id == id }), current.canConfigure,
              current.link?.connection == port else {
            return prefix + "The original display connection is unavailable." + action
        }
        if let signal = current.verifiedSignal, let mode = current.current {
            let rate = OutputSelection(mode: mode, signal: signal).rate.label
            return prefix + "macOS reports " + signal.resolution.label + " · " + rate + " · " + signal.format.label + "." + action
        }
        if let hdr = current.hdr {
            return prefix + "macOS reports HDR " + (hdr ? "on" : "off") + ". The signal is unconfirmed." + action
        }
        return prefix + "macOS hasn’t reported the active signal." + action
    }

    /// A desktop change can renegotiate HDMI/DP timing. Resolve the selected
    /// color properties again against that link, never reuse an old mode ID.
    struct CombinedOutput {
        let id: Display.Identity
        let port: DisplayLink.Connection?
        let hdr: Bool?
        let original: Mode
        let mode: Mode
        let originalSignal: OutputFormat
        let intermediate: OutputFormat
        let signal: OutputFormat
        let source: OutputCatalog.Source
        var desktop: DesktopSelection? = nil
        var originalDesktop: DesktopSelection? = nil

        func matches(_ screen: Display?) -> Bool {
            guard let screen, screen.id == id, screen.canConfigure, screen.link?.connection == port,
                  screen.hdr == hdr, let active = screen.current,
                  desktop?.matchesTiming(screen.link?.now) != false else { return false }
            return active.id == mode.id && active.sameSettings(as: mode)
        }

        static func matching(_ desired: OutputFormat, in catalog: OutputCatalog) -> OutputFormat? {
            let candidates = catalog.options.filter {
                $0.timing == catalog.active.timing && $0.dynamicRange == catalog.active.dynamicRange &&
                $0.sameColor(as: desired)
            }
            return candidates.count == 1 ? candidates.first : nil
        }
    }

    private func applyCombined(screen: Display, prior: Mode, mode: Mode,
                               catalog: OutputCatalog, desired: OutputFormat, desktop: DesktopSelection? = nil) async {
        let id = screen.id
        let token = workflow
        let original = desktop == nil ? nil : DesktopOptions(display: screen)?.active
        first.markHandled(screen)
        busy = "Applying display settings…"
        message = nil
        negotiatingSignal = true
        var desktopChanged = false
        var combined: CombinedOutput?
        defer { completeOperation() }
        do {
            let initial = try await readSignal(id, using: catalog.source)
            guard token == workflow, initial.active == catalog.active, initial.options.contains(desired),
                  let actual = try service.scan().first(where: { $0.id == id }), actual.canConfigure,
                  actual.link?.connection == screen.link?.connection, actual.hdr == screen.hdr else { throw FormatError.changed }
            if let desktop {
                guard catalog.source == .windowServer, let original,
                      let list = DesktopOptions(display: actual, preserving: desired),
                      list.active == original, list.entries.contains(desktop),
                      actual.link?.windowServerSignal?.active == initial.active,
                      actual.link?.windowServerSignal?.options.contains(desired) == true else { throw FormatError.changed }
            }
            desktopChanged = true
            try service.set(mode, on: id, expecting: prior)
            let link = try await settledLink(id: id, mode: mode, hdr: screen.hdr, port: screen.link?.connection,
                                             source: catalog.source, desktop: desktop)
            guard token == workflow, let target = CombinedOutput.matching(desired, in: link) else {
                throw FormatError.unknown
            }
            let pair = CombinedOutput(id: id, port: screen.link?.connection, hdr: screen.hdr, original: prior, mode: mode,
                                      originalSignal: initial.active, intermediate: link.active,
                                      signal: target, source: catalog.source, desktop: desktop, originalDesktop: original)
            combined = pair
            if target != link.active { try await output.switchTo(target, from: link) }
            let verified = try await readSignal(id, using: catalog.source, expecting: target)
            guard token == workflow, verified.active == target, verified.options.contains(link.active),
                  pair.matches(try service.scan().first { $0.id == id }) else { throw FormatError.verify }
            formats = verified
            negotiatingSignal = false
            begin(.combined(pair), on: id)
        } catch {
            let restored: Bool
            if let combined {
                restored = await restoreCombined(combined)
            } else if desktopChanged {
                restored = await restoreDesktop(on: id, from: mode, to: prior, port: screen.link?.connection,
                                                hdr: screen.hdr, signal: catalog.active, source: catalog.source, desktop: original)
            } else {
                restored = true
            }
            negotiatingSignal = false
            refresh()
            message = restored ? "Couldn’t apply these settings together. " + error.localizedDescription :
                restorationWarning(id, port: screen.link?.connection)
        }
    }

    /// A link can briefly disappear while a new mode is negotiated. Only retry reads.
    private func settledLink(id: Display.Identity, mode: Mode, hdr: Bool?, port: DisplayLink.Connection?,
                             source: OutputCatalog.Source, desktop: DesktopSelection? = nil) async throws -> OutputCatalog {
        for _ in 0..<(id.simulated ? 1 : 3) {
            if !id.simulated { try await Task.sleep(for: signalDelay) }
            guard selection == id, let current = try service.scan().first(where: { $0.id == id }),
                  current.canConfigure, current.current?.id == mode.id, current.current?.sameSettings(as: mode) == true,
                  current.hdr == hdr, current.link?.connection == port,
                  desktop?.matchesTiming(current.link?.now) != false else { continue }
            if let catalog = try? await readSignal(id, using: source),
               source != .windowServer || current.link?.catalog(from: source)?.active == catalog.active { return catalog }
        }
        throw FormatError.verify
    }

    private func restoreDesktop(on id: Display.Identity, from proposed: Mode, to prior: Mode,
                                port: DisplayLink.Connection?, hdr: Bool?, signal: OutputFormat,
                                source: OutputCatalog.Source, desktop: DesktopSelection? = nil) async -> Bool {
        do {
            guard selection == id, let current = try service.scan().first(where: { $0.id == id }),
                  current.link?.connection == port, current.canConfigure, current.hdr == hdr else { return false }
            let needsRestore = current.current?.id != prior.id || current.current?.sameSettings(as: prior) != true
            if needsRestore {
                try service.set(prior, on: id, expecting: proposed)
            }
            let verified = try await settledLink(id: id, mode: prior, hdr: hdr, port: port, source: source, desktop: desktop)
            formats = verified
            if SavedSignal(verified.active) == SavedSignal(signal) { return true }
            // Restoring the desktop can renegotiate a different default color.
            // Only correct our own transition, on the original timing and port.
            guard needsRestore, let original = SavedSignal(signal).match(verified),
                  source == .simulation || original == signal, selection == id,
                  let screen = try service.scan().first(where: { $0.id == id }), screen.canConfigure,
                  screen.link?.connection == port, screen.hdr == hdr, screen.current?.id == prior.id,
                  screen.current?.sameSettings(as: prior) == true else { return false }
            try await output.switchTo(original, from: verified)
            let final = try await readSignal(id, using: source, expecting: original)
            formats = final
            return final.active == original
        } catch { return false }
    }

    private func restoreCombined(_ pair: CombinedOutput) async -> Bool {
        // Restore in reverse order. A third-party change or unplug is never
        // permission to write to a different display or a different timing.
        guard selection == pair.id, let current = try? service.scan().first(where: { $0.id == pair.id }),
              pair.matches(current) else { return false }
        if pair.intermediate == pair.signal {
            guard let actual = try? await readSignal(pair.id, using: pair.source),
                  actual.active == pair.signal else { return false }
        } else {
            guard await recoverFormat(pair.intermediate, proposed: pair.signal, id: pair.id,
                                      source: pair.source) else { return false }
        }
        return await restoreDesktop(on: pair.id, from: pair.mode, to: pair.original, port: pair.port,
                                    hdr: pair.hdr, signal: pair.originalSignal, source: pair.source, desktop: pair.originalDesktop)
    }
}
