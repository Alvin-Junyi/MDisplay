import Foundation
import ColorSync
import CoreGraphics

enum DisplayRotation: Int, CaseIterable, Hashable, Codable {
    case standard = 0, right = 90, inverted = 180, left = 270

    var label: String { self == .standard ? "Standard" : "\(rawValue)°" }
    var swapsAxes: Bool { self == .right || self == .left }

    static func read(_ id: Display.Identity) -> Self? {
        guard id.isCurrentExternal else { return nil }
        let degrees = CGDisplayRotation(id.number)
        guard degrees.isFinite, let value = Int(exactly: degrees) else { return nil }
        return Self(rawValue: (value % 360 + 360) % 360)
    }

    // Optional SkyLight entry point. macOS only publishes a read API for the
    // angle. Never issue a registry probe or persist a display override.
    private typealias Rotate = @convention(c) (CGDirectDisplayID, Int32) -> Int32
    private static let rotate: Rotate? = {
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL),
              let symbol = dlsym(library, "SLSSetDisplayRotation") else { return nil }
        return unsafeBitCast(symbol, to: Rotate.self)
    }()
    static var available: Bool { rotate != nil }

    static func set(_ rotation: Self, on id: Display.Identity, expecting previous: Self) throws {
        guard previous != rotation, let rotate, read(id) == previous else { throw DisplayFailure.changed }
        guard rotate(id.number, Int32(rotation.rawValue)) == 0 else { throw DisplayFailure.rejected }
    }
}

extension Mode {
    /// Rotation re-enumerates the CG mode IDs. This value is a description for
    /// matching only. The actual write always uses a freshly enumerated ID.
    func oriented(from start: DisplayRotation?, to end: DisplayRotation?) -> Mode {
        guard let start, let end, start.swapsAxes != end.swapsAxes else { return self }
        return Mode(id: id, width: height, height: width, pixelsWide: pixelsHigh, pixelsHigh: pixelsWide,
                    hz: hz, isDefault: isDefault, isNative: isNative, allowed: allowed, adaptive: adaptive)
    }
}

struct DisplayColorProfile: Identifiable, Hashable {
    let id: String
    let name: String
    let url: URL?
    var factory: Bool { id == "factory" }
}

struct DisplayProfiles: Equatable {
    let active: DisplayColorProfile
    let options: [DisplayColorProfile]
}

/// Use ColorSync's registered display UUID. No ICC file is installed, copied,
/// edited or deleted. Only the default profile for this user is changed.
enum DisplayColorSync {
    private static var deviceClass: CFString { kColorSyncDisplayDeviceClass.takeUnretainedValue() }
    private static var defaultID: String { kColorSyncDeviceDefaultProfileID.takeUnretainedValue() as String }

    private static func canonical(_ url: URL) -> URL { url.standardizedFileURL }

    private final class Profiles { var items = [DisplayColorProfile]() }

    static func installed() -> [DisplayColorProfile] {
        let result = Profiles()
        // The system cache includes printers, cameras, abstract profiles and
        // profiles generated for unrelated displays. Never offer these by name.
        ColorSyncIterateInstalledProfiles({ row, context in
            guard let row, let context else { return true }
            let value = row as NSDictionary
            guard let kind = value[kColorSyncProfileClass.takeUnretainedValue()] as? String, kind == "mntr",
                  let space = value[kColorSyncProfileColorSpace.takeUnretainedValue()] as? String,
                  space.trimmingCharacters(in: .whitespaces) == "RGB",
                  (value[kColorSyncProfileIsValid.takeUnretainedValue()] as? Bool) != false,
                  let url = value[kColorSyncProfileURL.takeUnretainedValue()] as? URL, url.isFileURL,
                  let name = value[kColorSyncProfileDescription.takeUnretainedValue()] as? String,
                  !name.isEmpty, name.count < 256,
                  let digest = value[kColorSyncProfileMD5Digest.takeUnretainedValue()] as? Data,
                  digest.count == 16 else { return true }
            let key = digest.map { String(format: "%02x", $0) }.joined()
            Unmanaged<Profiles>.fromOpaque(context).takeUnretainedValue().items.append(
                DisplayColorProfile(id: key, name: name, url: DisplayColorSync.canonical(url)))
            return true
        }, nil, Unmanaged.passUnretained(result).toOpaque(), nil)
        return result.items
    }

    static func read(_ id: Display.Identity, installed: [DisplayColorProfile], builtIn: Bool = false) -> DisplayProfiles? {
        guard builtIn ? id.isCurrentPanel : id.isCurrentExternal,
              let uuid = CGDisplayCreateUUIDFromDisplayID(id.number)?.takeRetainedValue(),
              CGDisplayGetDisplayIDFromUUID(uuid) == id.number,
              let device = ColorSyncDeviceCopyDeviceInfo(deviceClass, uuid)?.takeRetainedValue() as NSDictionary?,
              let factories = device[kColorSyncFactoryProfiles.takeUnretainedValue()] as? NSDictionary,
              let key = factories[defaultID] as? String, let description = factories[key] as? NSDictionary,
              let raw = description[kColorSyncDeviceProfileURL.takeUnretainedValue()] as? URL, raw.isFileURL,
              let profile = ColorSyncProfileCreateWithDisplayID(id.number)?.takeRetainedValue(),
              let currentURL = ColorSyncProfileGetURL(profile, nil)?.takeUnretainedValue() as URL? else { return nil }
        let factoryURL = canonical(raw)
        let activeURL = canonical(currentURL)
        guard let factoryProfile = ColorSyncProfileCreateWithURL(factoryURL as CFURL, nil)?.takeRetainedValue(),
              let name = ColorSyncProfileCopyDescriptionString(factoryProfile)?.takeRetainedValue() as String?,
              !name.isEmpty else { return nil }
        let factory = DisplayColorProfile(id: "factory", name: name, url: factoryURL)
        var seen = Set<String>()
        var options = installed.filter { item in
            guard let url = item.url, url != factoryURL else { return false }
            if url != activeURL && url.pathComponents.contains("Displays") { return false }
            return true
        }.sorted { a, b in
            if a.url == activeURL { return b.url != activeURL }
            if b.url == activeURL { return false }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }.filter { seen.insert($0.id).inserted }
        options.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        options.append(factory)
        guard let active = options.first(where: { $0.url == activeURL }),
              builtIn ? id.isCurrentPanel : id.isCurrentExternal else { return nil }
        return DisplayProfiles(active: active, options: options)
    }

    static func set(_ target: DisplayColorProfile, on id: Display.Identity, expecting previous: DisplayColorProfile,
                    builtIn: Bool = false) throws {
        guard target != previous, builtIn ? id.isCurrentPanel : id.isCurrentExternal,
              let profiles = read(id, installed: installed(), builtIn: builtIn), profiles.active == previous, profiles.options.contains(target),
              let uuid = CGDisplayCreateUUIDFromDisplayID(id.number)?.takeRetainedValue(),
              CGDisplayGetDisplayIDFromUUID(uuid) == id.number, let url = target.url,
              url.isFileURL, ColorSyncProfileCreateWithURL(url as CFURL, nil)?.takeRetainedValue() != nil,
              builtIn ? id.isCurrentPanel : id.isCurrentExternal else { throw DisplayFailure.changed }
        let value: Any = target.factory ? NSNull() : url as NSURL
        guard ColorSyncDeviceSetCustomProfiles(deviceClass, uuid, [defaultID: value] as CFDictionary) else {
            throw DisplayFailure.rejected
        }
    }
}
