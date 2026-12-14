import ColorSync
import CryptoKit
import CoreGraphics
import Foundation

/// Persist only a digest for displays that actually reached first-connection setup.
/// A display present when MDisplay opens is left alone for manual review.
@MainActor
final class FirstConnection {
    private let defaults: UserDefaults?
    private let key = "MDisplay.processedDisplays.v1"
    private var considered: Set<String>
    private var online: Set<Display.Identity>?
    private var pending: [Display.Identity] = []

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        considered = Set(defaults?.stringArray(forKey: key) ?? [])
    }

    static func fingerprint(_ display: Display) -> String? {
        let id = display.id
        guard !display.builtIn, !id.simulated, id.model != 0, id.vendor != 0 else { return nil }
        var identity = "\(id.vendor).\(id.model).\(id.serial)"
        if id.serial == 0 {
            // CGDirectDisplayID may be recycled, so it isn't a persistent identity.
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(id.number)?.takeRetainedValue() else { return nil }
            identity += "." + (CFUUIDCreateString(nil, uuid) as String)
        }
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func observe(_ displays: [Display], enabled: Bool, baseline: Bool = false) {
        let ids = Set(displays.map(\.id))
        defer { online = ids }
        guard enabled, !baseline, let online else { pending.removeAll(); return }
        pending.removeAll { !ids.contains($0) }
        for display in displays where !online.contains(display.id) && !display.builtIn && !display.id.simulated {
            pending.append(display.id)
        }
    }

    func next(in displays: [Display], restoring: Set<String> = [], allowNew: Bool = true) -> Display? {
        for id in pending {
            guard let screen = displays.first(where: { $0.id == id }), screen.restriction == nil,
                  let fingerprint = Self.fingerprint(screen),
                  (allowNew && !considered.contains(fingerprint)) || restoring.contains(fingerprint),
                  displays.filter({ $0.id.vendor == id.vendor && $0.id.model == id.model && $0.id.serial == id.serial }).count == 1,
                  Advisor.recommend(for: screen) != nil else { continue }
            return screen
        }
        return nil
    }

    func markHandled(_ screen: Display) {
        pending.removeAll { $0 == screen.id }
        guard let token = Self.fingerprint(screen) else { return }
        considered.insert(token)
        defaults?.set(considered.sorted(), forKey: key)
    }

    func forget(_ token: String) {
        considered.remove(token)
        defaults?.set(considered.sorted(), forKey: key)
    }
}
