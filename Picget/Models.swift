import Foundation
import CoreGraphics

struct ResizeEdge: OptionSet {
    let rawValue: Int
    static let left   = ResizeEdge(rawValue: 1 << 0)
    static let right  = ResizeEdge(rawValue: 1 << 1)
    static let top    = ResizeEdge(rawValue: 1 << 2)
    static let bottom = ResizeEdge(rawValue: 1 << 3)

    static let topLeft: ResizeEdge = [.top, .left]
    static let topRight: ResizeEdge = [.top, .right]
    static let bottomLeft: ResizeEdge = [.bottom, .left]
    static let bottomRight: ResizeEdge = [.bottom, .right]

    var isCorner: Bool {
        (contains(.left) || contains(.right)) && (contains(.top) || contains(.bottom))
    }
}

enum ContentMode: String, Codable, CaseIterable { case fit, fill, crop, stretch }
enum PlaybackMode: String, Codable, CaseIterable { case original, capped, visible, paused, firstFrame }
enum PowerMode: String, CaseIterable { case off, on, system }

enum BackdropStyle: String, Codable, CaseIterable { case clear, glass, color, image }

enum WidgetFontStyle: String, Codable, CaseIterable { case rounded, thin, clean, mono, serif }

struct Backdrop: Codable, Equatable {
    var style: BackdropStyle = .glass
    var colorHex: String = "#1E293B"
    var imageAsset: UUID?
}

enum WidgetKindKey: String, CaseIterable, Identifiable {
    case image, slideshow, clock, countdown, note
    var id: String { rawValue }
}

struct SlideshowSettings: Codable, Equatable {
    static let maxAssets = 50

    var assets: [UUID] = []
    var currentIndex: Int = 0
    var intervalSeconds: Double = 30
    var shuffle: Bool = false

    var currentAsset: UUID? {
        guard !assets.isEmpty else { return nil }
        let safe = min(max(0, currentIndex), assets.count - 1)
        return assets[safe]
    }
}

enum ClockStyle: String, Codable, CaseIterable { case digital, analog }

struct ClockSettings: Codable, Equatable {
    var style: ClockStyle = .digital
    var use24Hour: Bool = true
    var showSeconds: Bool = false
    var showDate: Bool = true
    var timeZoneID: String = TimeZone.current.identifier
    var textColorHex: String = "#FFFFFF"

    var timeZone: TimeZone {
        TimeZone(identifier: timeZoneID) ?? .current
    }
}

struct CountdownSettings: Codable, Equatable {
    var title: String = "Countdown"
    var targetDate: Date = Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date()
    var countUpAfterTarget: Bool = true
    var showTime: Bool = true
    var textColorHex: String = "#FFFFFF"
}

enum NoteStyle: String, Codable, CaseIterable { case text, checklist }

struct ChecklistItem: Codable, Equatable, Identifiable {
    var id = UUID()
    var text: String
    var completed: Bool = false
}

struct NoteSettings: Codable, Equatable {
    var style: NoteStyle = .text
    var title: String = ""
    var body: String = ""
    var items: [ChecklistItem] = []
    var fontSize: Double = 14
    var textColorHex: String = "#1F2937"
}

enum WidgetKind: Codable, Equatable {
    case image(asset: UUID)
    case slideshow(SlideshowSettings)
    case clock(ClockSettings)
    case countdown(CountdownSettings)
    case note(NoteSettings)

    private enum CodingKeys: String, CodingKey {
        case type, asset, slideshow, clock, countdown, note
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "image":
            self = .image(asset: try container.decode(UUID.self, forKey: .asset))
        case "slideshow":
            self = .slideshow(try container.decode(SlideshowSettings.self, forKey: .slideshow))
        case "clock":
            self = .clock(try container.decode(ClockSettings.self, forKey: .clock))
        case "countdown":
            self = .countdown(try container.decode(CountdownSettings.self, forKey: .countdown))
        case "note":
            self = .note(try container.decode(NoteSettings.self, forKey: .note))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown widget kind \(type)"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .image(let asset):
            try container.encode("image", forKey: .type)
            try container.encode(asset, forKey: .asset)
        case .slideshow(let settings):
            try container.encode("slideshow", forKey: .type)
            try container.encode(settings, forKey: .slideshow)
        case .clock(let settings):
            try container.encode("clock", forKey: .type)
            try container.encode(settings, forKey: .clock)
        case .countdown(let settings):
            try container.encode("countdown", forKey: .type)
            try container.encode(settings, forKey: .countdown)
        case .note(let settings):
            try container.encode("note", forKey: .type)
            try container.encode(settings, forKey: .note)
        }
    }

    var key: WidgetKindKey {
        switch self {
        case .image: return .image
        case .slideshow: return .slideshow
        case .clock: return .clock
        case .countdown: return .countdown
        case .note: return .note
        }
    }
}

struct Widget: Codable, Identifiable {
    var id = UUID()
    var kind: WidgetKind
    var name: String
    var frame = CGRect(x: 80, y: 80, width: 260, height: 200)
    var display: String?
    var relativeOrigin: CGPoint?
    var opacity = 1.0
    var radius = 22.0
    var mode = ContentMode.stretch
    var zoom = 1.0
    var cropX = 0.0
    var cropY = 0.0
    var backdrop = Backdrop()
    var fontStyle = WidgetFontStyle.rounded
    var textShadow = false
    var locked = false
    var clickThrough = false
    var aspectLocked = false
    var visible = true
    var playback = PlaybackMode.original
    var fps = 20.0
    var created = Date()
    var modified = Date()
    var remote: URL?

    var asset: UUID {
        get {
            if case .image(let id) = kind { return id }
            return primaryAsset ?? UUID()
        }
        set {
            if case .image = kind {
                kind = .image(asset: newValue)
            }
        }
    }

    var primaryAsset: UUID? {
        switch kind {
        case .image(let id):
            return id
        case .slideshow(let slideshow):
            return slideshow.currentAsset
        case .clock, .countdown, .note:
            return backdrop.style == .image ? backdrop.imageAsset : nil
        }
    }

    var referencedAssets: Set<UUID> {
        var ids = Set<UUID>()
        switch kind {
        case .image(let id):
            ids.insert(id)
        case .slideshow(let slideshow):
            ids.formUnion(slideshow.assets)
        case .clock, .countdown, .note:
            break
        }
        if let bg = backdrop.imageAsset {
            ids.insert(bg)
        }
        return ids
    }

    var isMediaKind: Bool {
        switch kind {
        case .image, .slideshow: return true
        case .clock, .countdown, .note: return false
        }
    }

    init(asset: UUID, name: String) {
        self.kind = .image(asset: asset)
        self.name = name
    }

    init(kind: WidgetKind, name: String, frame: CGRect? = nil, backdrop: Backdrop? = nil) {
        self.kind = kind
        self.name = name
        if let frame {
            self.frame = frame
        } else {
            switch kind {
            case .image, .slideshow:
                self.frame = CGRect(x: 80, y: 80, width: 260, height: 200)
            case .clock:
                self.frame = CGRect(x: 80, y: 80, width: 240, height: 140)
            case .countdown:
                self.frame = CGRect(x: 80, y: 80, width: 240, height: 150)
            case .note:
                self.frame = CGRect(x: 80, y: 80, width: 240, height: 220)
            }
        }
        if let backdrop {
            self.backdrop = backdrop
        } else if case .note = kind {
            self.backdrop = Backdrop(style: .color, colorHex: "#FEF3C7", imageAsset: nil)
        } else {
            self.backdrop = Backdrop(style: .glass, colorHex: "#1E293B", imageAsset: nil)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, asset, name, frame, display, relativeOrigin, opacity, radius, mode, zoom, cropX, cropY
        case backdrop, fontStyle, textShadow, locked, clickThrough, aspectLocked, visible, playback, fps, created, modified, remote
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        if let decodedKind = try c.decodeIfPresent(WidgetKind.self, forKey: .kind) {
            kind = decodedKind
        } else {
            // Migrate schema v1 widgets that only stored a top-level asset UUID.
            let legacyAsset = try c.decode(UUID.self, forKey: .asset)
            kind = .image(asset: legacyAsset)
        }
        name = try c.decode(String.self, forKey: .name)
        frame = try c.decodeIfPresent(CGRect.self, forKey: .frame) ?? CGRect(x: 80, y: 80, width: 260, height: 200)
        display = try c.decodeIfPresent(String.self, forKey: .display)
        relativeOrigin = try c.decodeIfPresent(CGPoint.self, forKey: .relativeOrigin)
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 1.0
        radius = try c.decodeIfPresent(Double.self, forKey: .radius) ?? 22.0
        mode = try c.decodeIfPresent(ContentMode.self, forKey: .mode) ?? .stretch
        zoom = try c.decodeIfPresent(Double.self, forKey: .zoom) ?? 1.0
        cropX = try c.decodeIfPresent(Double.self, forKey: .cropX) ?? 0.0
        cropY = try c.decodeIfPresent(Double.self, forKey: .cropY) ?? 0.0
        backdrop = try c.decodeIfPresent(Backdrop.self, forKey: .backdrop) ?? Backdrop()
        fontStyle = try c.decodeIfPresent(WidgetFontStyle.self, forKey: .fontStyle) ?? .rounded
        textShadow = try c.decodeIfPresent(Bool.self, forKey: .textShadow) ?? false
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked) ?? false
        clickThrough = try c.decodeIfPresent(Bool.self, forKey: .clickThrough) ?? false
        aspectLocked = try c.decodeIfPresent(Bool.self, forKey: .aspectLocked) ?? false
        visible = try c.decodeIfPresent(Bool.self, forKey: .visible) ?? true
        playback = try c.decodeIfPresent(PlaybackMode.self, forKey: .playback) ?? .original
        fps = try c.decodeIfPresent(Double.self, forKey: .fps) ?? 20.0
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        modified = try c.decodeIfPresent(Date.self, forKey: .modified) ?? Date()
        remote = try c.decodeIfPresent(URL.self, forKey: .remote)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(name, forKey: .name)
        try c.encode(frame, forKey: .frame)
        try c.encodeIfPresent(display, forKey: .display)
        try c.encodeIfPresent(relativeOrigin, forKey: .relativeOrigin)
        try c.encode(opacity, forKey: .opacity)
        try c.encode(radius, forKey: .radius)
        try c.encode(mode, forKey: .mode)
        try c.encode(zoom, forKey: .zoom)
        try c.encode(cropX, forKey: .cropX)
        try c.encode(cropY, forKey: .cropY)
        try c.encode(backdrop, forKey: .backdrop)
        try c.encode(fontStyle, forKey: .fontStyle)
        try c.encode(textShadow, forKey: .textShadow)
        try c.encode(locked, forKey: .locked)
        try c.encode(clickThrough, forKey: .clickThrough)
        try c.encode(aspectLocked, forKey: .aspectLocked)
        try c.encode(visible, forKey: .visible)
        try c.encode(playback, forKey: .playback)
        try c.encode(fps, forKey: .fps)
        try c.encode(created, forKey: .created)
        try c.encode(modified, forKey: .modified)
        try c.encodeIfPresent(remote, forKey: .remote)
    }

    static func resized(_ size: CGSize, to value: Double, alongWidth: Bool, locked: Bool, limit: CGSize) -> CGSize {
        guard value.isFinite, size.width > 0, size.height > 0 else { return size }
        let current = alongWidth ? size.width : size.height
        if locked {
            let maximum = min(limit.width / size.width, limit.height / size.height)
            let minimum = min(maximum, max(48 / size.width, 48 / size.height))
            let scale = min(maximum, max(minimum, value / current))
            return CGSize(width: size.width * scale, height: size.height * scale)
        }
        var result = size
        if alongWidth { result.width = min(limit.width, max(48, value)) }
        else { result.height = min(limit.height, max(48, value)) }
        return result
    }

    static func draggedFrame(from anchor: CGRect, delta: CGPoint, edges: ResizeEdge, freeCorner: Bool = false) -> CGRect {
        guard !edges.isEmpty else {
            return anchor.offsetBy(dx: delta.x, dy: delta.y)
        }
        let minimum = 48.0
        var frame = anchor
        if !edges.isCorner || freeCorner {
            if edges.contains(.right) {
                frame.size.width = max(minimum, anchor.width + delta.x)
            } else if edges.contains(.left) {
                frame.size.width = max(minimum, anchor.width - delta.x)
                frame.origin.x = anchor.maxX - frame.width
            }
            if edges.contains(.top) {
                frame.size.height = max(minimum, anchor.height + delta.y)
            } else if edges.contains(.bottom) {
                frame.size.height = max(minimum, anchor.height - delta.y)
                frame.origin.y = anchor.maxY - frame.height
            }
            return frame
        }

        let targetWidth = edges.contains(.right) ? anchor.width + delta.x : anchor.width - delta.x
        let targetHeight = edges.contains(.top) ? anchor.height + delta.y : anchor.height - delta.y
        let scaleX = targetWidth / max(1, anchor.width)
        let scaleY = targetHeight / max(1, anchor.height)
        let minScale = max(minimum / max(1, anchor.width), minimum / max(1, anchor.height))
        let dominantScale = abs(scaleX - 1) >= abs(scaleY - 1) ? scaleX : scaleY
        let scale = max(minScale, dominantScale)

        let width = anchor.width * scale
        let height = anchor.height * scale
        frame.size = CGSize(width: width, height: height)
        if edges.contains(.left) { frame.origin.x = anchor.maxX - width }
        if edges.contains(.bottom) { frame.origin.y = anchor.maxY - height }
        return frame
    }

    static func snappedFrame(_ frame: CGRect, in screen: CGRect, near widgets: [CGRect]) -> CGRect {
        let distance: CGFloat = 8

        func snappedOrigin(at start: CGFloat, end: CGFloat, within lower: CGFloat, _ upper: CGFloat,
                           widgetEdges: [CGFloat]) -> CGFloat {
            let candidates = [lower - start, upper - end] + widgetEdges.flatMap { [$0 - start, $0 - end] }
            let offset = candidates.filter {
                abs($0) <= distance && $0 >= lower - start && $0 <= upper - end
            }.min {
                abs($0) == abs($1) ? $0 < $1 : abs($0) < abs($1)
            }
            return start + (offset ?? 0)
        }

        var result = frame
        result.origin.x = snappedOrigin(at: frame.minX, end: frame.maxX, within: screen.minX, screen.maxX,
                                        widgetEdges: widgets.flatMap { [$0.minX, $0.maxX] })
        result.origin.y = snappedOrigin(at: frame.minY, end: frame.maxY, within: screen.minY, screen.maxY,
                                        widgetEdges: widgets.flatMap { [$0.minY, $0.maxY] })
        return result
    }

    static func maximumRadius(in size: CGSize) -> Double {
        max(0, min(size.width, size.height) / 2)
    }

    static func initialSize(for imageWidth: Int, height imageHeight: Int, maxSide: Double = 260) -> CGSize {
        guard imageWidth > 0, imageHeight > 0 else { return CGSize(width: 260, height: 200) }
        let scale = maxSide / Double(max(imageWidth, imageHeight))
        return CGSize(
            width: max(48, (Double(imageWidth) * scale).rounded()),
            height: max(48, (Double(imageHeight) * scale).rounded())
        )
    }

    func effectiveRadius(in size: CGSize) -> Double {
        min(radius, Self.maximumRadius(in: size))
    }

    mutating func validate() {
        if ![frame.origin.x, frame.origin.y, frame.width, frame.height].allSatisfy(\.isFinite) {
            frame = CGRect(x: 80, y: 80, width: 260, height: 200)
        }
        frame.size.width = min(8192, max(48, frame.width))
        frame.size.height = min(8192, max(48, frame.height))
        opacity = min(1, max(0, opacity))
        radius = radius.isFinite ? min(4096, max(0, radius)) : 0
        zoom = min(4, max(1, zoom))
        cropX = min(1, max(-1, cropX))
        cropY = min(1, max(-1, cropY))
        fps = min(60, max(1, fps))

        switch kind {
        case .image:
            break
        case .slideshow(var slideshow):
            if slideshow.assets.count > SlideshowSettings.maxAssets {
                slideshow.assets = Array(slideshow.assets.prefix(SlideshowSettings.maxAssets))
            }
            slideshow.intervalSeconds = slideshow.intervalSeconds.isFinite
                ? min(3600, max(5, slideshow.intervalSeconds))
                : 30
            if slideshow.assets.isEmpty {
                slideshow.currentIndex = 0
            } else {
                slideshow.currentIndex = min(max(0, slideshow.currentIndex), slideshow.assets.count - 1)
            }
            kind = .slideshow(slideshow)
        case .clock(var clock):
            if TimeZone(identifier: clock.timeZoneID) == nil {
                clock.timeZoneID = TimeZone.current.identifier
            }
            kind = .clock(clock)
        case .countdown:
            break
        case .note(var note):
            note.fontSize = note.fontSize.isFinite ? min(36, max(10, note.fontSize)) : 14
            kind = .note(note)
        }
    }
}

struct Asset: Codable, Sendable {
    let id: UUID
    let format: String
    let hash: String
    let width: Int
    let height: Int
    let ends: [Double]
    let loops: Int

    var animated: Bool { ends.count > 1 }
    var filename: String { "\(id.uuidString).\(["png", "jpg", "gif"].contains(format) ? format : "invalid")" }
}

struct Configuration: Codable {
    static let currentVersion = 2

    var version = Configuration.currentVersion
    var widgets: [Widget] = []
    var assets: [UUID: Asset] = [:]
}

enum PicgetError: LocalizedError {
    case invalidURL, invalidImage, tooLarge, response, busy, configuration
    var errorDescription: String? {
        switch self {
        case .invalidURL: "Enter an HTTPS image URL without embedded credentials."
        case .invalidImage: "This file is damaged or uses an unsupported image format."
        case .tooLarge: "This image exceeds Picget’s size or frame limits."
        case .response: "The server did not return a complete image."
        case .busy: "An import is already in progress."
        case .configuration: "Widget settings could not be read."
        }
    }
}

enum Playback {
    static func frame(at elapsed: Double, ends: [Double], loops: Int) -> Int? {
        guard let duration = ends.last, duration > 0 else { return nil }
        if loops > 0, elapsed >= duration * Double(loops) { return nil }
        let position = elapsed.truncatingRemainder(dividingBy: duration)
        return ends.firstIndex { $0 > position } ?? 0
    }
}

enum CountdownFormatter {
    struct Summary: Equatable {
        let days: Int
        let hours: Int
        let minutes: Int
        let isPast: Bool
    }

    static func summary(from now: Date, to target: Date, countUpAfterTarget: Bool) -> Summary {
        let raw = target.timeIntervalSince(now)
        let isPast = raw < 0
        if isPast && !countUpAfterTarget {
            return Summary(days: 0, hours: 0, minutes: 0, isPast: true)
        }
        let totalMinutes = Int(abs(raw) / 60)
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60
        return Summary(days: days, hours: hours, minutes: minutes, isPast: isPast)
    }
}
