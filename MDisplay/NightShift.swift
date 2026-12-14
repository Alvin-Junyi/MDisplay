import SwiftUI

struct NightShiftState: Equatable {
    enum Schedule: Int, CaseIterable {
        case off, sun, custom
        var title: String {
            switch self {
            case .off: "Off"
            case .sun: "Sunset to Sunrise"
            case .custom: "Custom"
            }
        }
    }

    var enabled: Bool
    var strength: Int
    var schedule: Schedule
    var start: Int
    var end: Int
    let solar: Bool
    let available: Bool

    init?(_ values: [String: NSNumber]?) {
        guard let raw = values, let manual = raw["enabled"], let warmth = raw["strength"]?.intValue,
              (0...1000).contains(warmth), let mode = raw["mode"]?.intValue, let schedule = Schedule(rawValue: mode),
              let start = raw["start"]?.intValue, let end = raw["end"]?.intValue,
              (0..<1440).contains(start), (0..<1440).contains(end), let sun = raw["sun"], let available = raw["available"]
        else { return nil }
        enabled = manual.boolValue
        strength = warmth
        self.schedule = schedule
        self.start = start
        self.end = end
        solar = sun.boolValue
        self.available = available.boolValue
    }

    var values: [String: NSNumber] {
        ["enabled": NSNumber(value: enabled), "strength": NSNumber(value: strength),
         "mode": NSNumber(value: schedule.rawValue), "start": NSNumber(value: start), "end": NSNumber(value: end),
         "sun": NSNumber(value: solar), "available": NSNumber(value: available)]
    }

    var valid: Bool {
        available && (schedule != .sun || solar) && (0...1000).contains(strength) &&
        (schedule != .custom || (start != end && (0..<1440).contains(start) && (0..<1440).contains(end)))
    }

    func edits(from old: Self) -> [NightShiftEdit] {
        var edits: [NightShiftEdit] = []
        if schedule == .custom && (start != old.start || end != old.end) { edits.append(.hours(start, end)) }
        if schedule != old.schedule { edits.append(.mode(schedule)) }
        if strength != old.strength { edits.append(.strength(strength)) }
        // Switching the schedule can change the effective state. Only
        // override it if the person also changed the manual switch.
        if enabled != old.enabled { edits.append(.enabled(enabled)) }
        return edits
    }
}

enum NightShiftEdit: Equatable {
    case hours(Int, Int), mode(NightShiftState.Schedule), strength(Int), enabled(Bool)

    func matches(_ value: NightShiftState) -> Bool {
        switch self {
        case .hours(let start, let end): value.start == start && value.end == end
        case .mode(let mode): value.schedule == mode
        case .strength(let amount): abs(value.strength - amount) <= 1
        case .enabled(let on): value.enabled == on
        }
    }

    func inverse(_ old: NightShiftState) -> Self {
        switch self {
        case .hours: .hours(old.start, old.end)
        case .mode: .mode(old.schedule)
        case .strength: .strength(old.strength)
        case .enabled: .enabled(old.enabled)
        }
    }
}

@MainActor
protocol NightShiftDriver {
    func read() -> NightShiftState?
    func write(_ edit: NightShiftEdit, expecting: NightShiftState) -> Bool
}

struct MacNightShift: NightShiftDriver {
    func read() -> NightShiftState? { NightShiftState(MDReadNightShift()) }
    func write(_ edit: NightShiftEdit, expecting state: NightShiftState) -> Bool {
        let old = state.values
        switch edit {
        case .hours(let start, let end): return MDWriteNightShift(old, "hours", start, end)
        case .mode(let value): return MDWriteNightShift(old, "mode", value.rawValue, 0)
        case .strength(let amount): return MDWriteNightShift(old, "strength", amount, 0)
        case .enabled(let flag): return MDWriteNightShift(old, "enabled", flag ? 1 : 0, 0)
        }
    }
}

@MainActor
struct NightShiftTransaction {
    let driver: NightShiftDriver
    var delay: Duration = .milliseconds(110)

    private func settled(_ edit: NightShiftEdit) async -> NightShiftState? {
        for attempt in 0..<5 {
            if attempt > 0 && delay != .zero { try? await Task.sleep(for: delay) }
            if let actual = driver.read(), actual.available, edit.matches(actual) { return actual }
        }
        return nil
    }

    /// Do not resubmit an old schedule after an external change. If a later
    /// field fails, undo only the fields still at the value we observed.
    func apply(_ draft: NightShiftState, from old: NightShiftState) async -> Bool {
        guard old.available, draft.valid, draft.solar == old.solar, driver.read() == old else { return false }
        var prior = old
        var completed: [(undo: NightShiftEdit, result: NightShiftState)] = []
        let edits = draft.edits(from: old)
        for edit in edits where !edit.matches(prior) {
            guard driver.read() == prior else { return false }
            let accepted = driver.write(edit, expecting: prior)
            let actual = await settled(edit)
            if let actual { completed.append((edit.inverse(prior), actual)) }
            guard accepted, let actual else {
                var last = completed.last?.result
                for item in completed.reversed() {
                    guard let latest = last, latest == driver.read(),
                          item.undo.inverse(item.result).matches(latest),
                          driver.write(item.undo, expecting: latest),
                          let verified = await settled(item.undo) else { break }
                    last = verified
                }
                return false
            }
            prior = actual
        }
        guard let actual = driver.read(), actual.available else { return false }
        return edits.allSatisfy { $0.matches(actual) }
    }
}

struct NightShiftSheet: View {
    let driver: NightShiftDriver
    @Environment(\.dismiss) private var dismiss
    @State private var current: NightShiftState?
    @State private var draft: NightShiftState?
    @State private var saving = false
    @State private var failed = false

    @MainActor init(driver: NightShiftDriver? = nil) {
        let driver = driver ?? MacNightShift()
        self.driver = driver
        let value = driver.read()
        _current = State(initialValue: value)
        _draft = State(initialValue: value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Night Shift", systemImage: "moon.stars.fill").font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Text("Warmer colors apply across supported displays on this Mac.")
                .font(.callout).foregroundStyle(.supporting)
            if let current, current.available, let value = Binding($draft) {
                controls(value)
                    .displayGroup(inset: 12)
                    .disabled(saving)
                if failed {
                    Text("macOS didn’t confirm your changes. Review the refreshed settings before trying again.")
                        .foregroundStyle(.supporting).font(.callout)
                }
                HStack {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if saving { ProgressView().controlSize(.small) }
                    Button("Apply") { save(value.wrappedValue, from: current) }
                        .disabled(!value.wrappedValue.valid || value.wrappedValue.edits(from: current).isEmpty)
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("apply-night-shift")
                }.disabled(saving)
            } else {
                Text("Night Shift is unavailable for the current preset or macOS version.")
                HStack {
                    OpenDisplaysButton(title: "Open Night Shift in System Settings…", section: .nightShift)
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true).padding(22).frame(width: 430)
        .interactiveDismissDisabled(saving)
    }

    private func controls(_ state: Binding<NightShiftState>) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("Schedule")
                Spacer()
                Picker("Schedule", selection: state.schedule) {
                    ForEach(NightShiftState.Schedule.allCases, id: \.self) { item in
                        Text(item.title).tag(item).disabled(item == .sun && !state.wrappedValue.solar)
                    }
                }.labelsHidden().fixedSize().accessibilityIdentifier("night-shift-schedule")
            }
            if !state.wrappedValue.solar {
                Text("Sunset to Sunrise requires macOS Location Services for time zone and system customization.")
                    .font(.caption).foregroundStyle(.supporting)
            }
            if state.wrappedValue.schedule == .custom {
                HStack {
                    DatePicker("From", selection: clock(state.start), displayedComponents: [.hourAndMinute])
                    Spacer()
                    DatePicker("To", selection: clock(state.end), displayedComponents: [.hourAndMinute])
                }
                .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
                if state.wrappedValue.start == state.wrappedValue.end {
                    Label("Choose different start and end times.", systemImage: "exclamationmark.triangle").font(.callout)
                }
            }
            Divider()
            HStack {
                Text("Turn on now")
                Spacer()
                Toggle("Turn on now", isOn: state.enabled).toggleStyle(.switch).labelsHidden()
                    .accessibilityIdentifier("night-shift-enabled")
            }
            Text("Color temperature").font(.headline)
            Slider(value: Binding(get: { Double(state.wrappedValue.strength) }, set: { state.wrappedValue.strength = Int($0.rounded()) }),
                   in: 0...1000) { Text("Color temperature") }
                .labelsHidden().accessibilityIdentifier("night-shift-strength")
            HStack { Text("Less Warm"); Spacer(); Text("More Warm") }.font(.callout).foregroundStyle(.supporting)
        }
    }

    // A fixed, neutral day keeps wall-clock times stable across daylight saving transitions.
    private func clock(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(get: { Date(timeIntervalSinceReferenceDate: Double(minutes.wrappedValue * 60)) },
                set: { minutes.wrappedValue = (Int($0.timeIntervalSinceReferenceDate / 60) % 1440 + 1440) % 1440 })
    }

    private func save(_ value: NightShiftState, from prior: NightShiftState) {
        guard !saving else { return }
        saving = true
        Task { @MainActor in
            let accepted = await NightShiftTransaction(driver: driver).apply(value, from: prior)
            saving = false
            if accepted { dismiss() }
            else { current = driver.read(); draft = current; failed = true }
        }
    }
}
