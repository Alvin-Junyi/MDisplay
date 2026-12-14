import Foundation

/// The physical connection is separate from the Core Graphics desktop mode.
/// Only use verified, compatible modes for this timing. Never send arbitrary mode IDs.
struct OutputFormat: Hashable, Identifiable {
    let id: String
    let timing: String
    let encoding: String
    let bits: Int
    let dynamicRange: String
    let range: String
    let chroma: String

    var colorLabel: String { [encoding, chroma, "\(bits)-bit", range].filter { !$0.isEmpty }.joined(separator: " · ") }
    var label: String { dynamicRange.isEmpty ? colorLabel : colorLabel + " · " + dynamicRange }
    var fullDetail: Bool { encoding == "RGB" || chroma == "4:4:4" }

    func sameColor(as other: Self) -> Bool {
        encoding == other.encoding && chroma == other.chroma && bits == other.bits &&
            range == other.range && dynamicRange == other.dynamicRange
    }

    static func decodeColor(_ value: String, encoding: String, dynamicRange: String) -> (range: String, chroma: String)? {
        var tag = value.lowercased()
        if dynamicRange == "Dolby Vision" {
            let prefixes = ["dolby-lldv_", "dolbyvisionlowlatency_", "dolbyvision_lldv_",
                            "dolbyvision_", "lldv_", "dolby_"]
            if let prefix = prefixes.first(where: { tag.hasPrefix($0) }) { tag.removeFirst(prefix.count) }
        }
        if tag.hasPrefix("hdr10_") {
            guard dynamicRange == "HDR10" else { return nil }
            tag.removeFirst(6)
        }
        let range: String
        if tag.hasSuffix("fullrange") { range = "Full"; tag.removeLast(9) }
        else if tag.hasSuffix("limitedrange") { range = "Limited"; tag.removeLast(12) }
        else { return nil }
        let chroma: String
        if encoding == "RGB" {
            guard tag == "rgb" else { return nil }
            chroma = ""
        } else {
            if tag.hasPrefix("ycbcr") { tag.removeFirst(5) }
            guard ["444", "422", "420"].contains(tag) else { return nil }
            chroma = tag.map(String.init).joined(separator: ":")
        }
        return (range, chroma)
    }
}

/// Color-only alternatives never change the timing behind a user's back.
/// Prefer an existing physical pair if both providers offer the same format.
struct ColorChoices {
    let signals: [SystemSignal]
    let formats: [OutputFormat]
    /// Separate menu section. These entries deliberately change the rate and
    /// must never pass through the color-only setter.
    let otherHDRRates: [OutputSelection]

    init(_ options: OutputOptions, additional: OutputCatalog?) {
        signals = options.formats
        var choices = signals.map(\.format)
        if options.selection == options.active, let additional, additional.source == .windowServer,
           additional.active.sameColor(as: options.active.signal.format) {
            for entry in additional.options where entry.dynamicRange == additional.active.dynamicRange {
                if !choices.contains(where: { $0.sameColor(as: entry) }) { choices.append(entry) }
            }
        }
        formats = choices
        otherHDRRates = options.alternativeHDRFormats(excluding: choices)
    }
}

struct OutputCatalog: Equatable {
    enum Source { case system, windowServer, simulation }
    let display: Display.Identity
    let active: OutputFormat
    let options: [OutputFormat]
    let source: Source

    /// Use only combinations the current link offers. Retain HDR/SDR and timing.
    var best: OutputFormat {
        func quality(_ format: OutputFormat) -> Int {
            let sampling = format.encoding == "RGB" ? 4 : (format.chroma == "4:4:4" ? 3 : (format.chroma == "4:2:2" ? 2 : 1))
            return sampling * 1000 + format.bits * 10 + (format.range == "Full" ? 2 : 0) + (format == active ? 1 : 0)
        }
        return options.max { quality($0) < quality($1) } ?? active
    }

    /// For desktop text, prefer full chroma without changing black levels or reducing bit depth.
    var textRecommendation: OutputFormat? {
        guard !active.fullDetail else { return nil }
        return options.filter { $0.fullDetail && $0.range == active.range && $0.bits >= active.bits }
            .min { $0.bits < $1.bits }
    }

    init(display: Display.Identity, active: OutputFormat, options: [OutputFormat], source: Source = .system) {
        self.display = display
        self.active = active
        self.options = options
        self.source = source
    }
}

enum FormatError: LocalizedError {
    case missing, timeout, unknown, rejected, changed, verify
    var errorDescription: String? {
        switch self {
        case .missing: return "No connection mode list is available for this display."
        case .timeout: return "The display driver didn’t respond. Refresh and try again."
        case .unknown: return "No verified RGB or YCbCr list for this mode. Try another refresh rate or a direct connection."
        case .rejected: return "The connection declined this format. Check the display and try another mode."
        case .changed: return "Display or output format changed. Read the available formats again."
        case .verify: return "Couldn’t confirm the signal. Check the monitor and Displays in System Settings before trying again."
        }
    }
}

@MainActor
protocol OutputService {
    func read(_ id: Display.Identity) async throws -> OutputCatalog
    func read(_ id: Display.Identity, using source: OutputCatalog.Source) async throws -> OutputCatalog
    func switchTo(_ target: OutputFormat, from catalog: OutputCatalog) async throws
}

extension OutputService {
    /// The original signal and its rollback must belong to the same provider.
    func read(_ id: Display.Identity, using source: OutputCatalog.Source) async throws -> OutputCatalog {
        let catalog = try await read(id)
        guard catalog.display == id, catalog.source == source else { throw FormatError.changed }
        return catalog
    }
}
