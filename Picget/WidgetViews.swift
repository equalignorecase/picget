import AppKit
import SwiftUI

extension NSColor {
    convenience init?(hex: String) {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        let r = CGFloat((value >> 16) & 0xFF) / 255
        let g = CGFloat((value >> 8) & 0xFF) / 255
        let b = CGFloat(value & 0xFF) / 255
        self.init(srgbRed: r, green: g, blue: b, alpha: 1)
    }

    var hexString: String {
        guard let rgb = usingColorSpace(.sRGB) else { return "#1E293B" }
        let r = Int((rgb.redComponent * 255).rounded())
        let g = Int((rgb.greenComponent * 255).rounded())
        let b = Int((rgb.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }
}

extension Color {
    init(hex: String, fallback: Color = .white) {
        if let ns = NSColor(hex: hex) {
            self = Color(nsColor: ns)
        } else {
            self = fallback
        }
    }
}

extension WidgetFontStyle {
    var design: Font.Design {
        switch self {
        case .rounded: return .rounded
        case .thin, .clean: return .default
        case .mono: return .monospaced
        case .serif: return .serif
        }
    }

    var primaryWeight: Font.Weight {
        switch self {
        case .thin: return .ultraLight
        case .clean: return .medium
        case .rounded: return .semibold
        case .mono: return .medium
        case .serif: return .regular
        }
    }

    var secondaryWeight: Font.Weight {
        switch self {
        case .thin: return .light
        case .clean, .rounded, .mono, .serif: return .regular
        }
    }

    func font(size: CGFloat, emphasized: Bool = false) -> Font {
        let weight: Font.Weight = emphasized ? primaryWeight : secondaryWeight
        return .system(size: size, weight: weight, design: design)
    }
}

struct DesktopWidgetContent: View {
    let widget: Widget
    let now: Date
    let reduced: Bool
    let language: InterfaceLanguage
    let onToggleChecklistItem: ((UUID) -> Void)?

    var body: some View {
        Group {
            switch widget.kind {
            case .clock(let clock):
                ClockWidgetView(clock: clock, fontStyle: widget.fontStyle, now: now, reduced: reduced)
            case .countdown(let countdown):
                CountdownWidgetView(countdown: countdown, fontStyle: widget.fontStyle, now: now, language: language)
            case .note(let note):
                NoteWidgetView(note: note, fontStyle: widget.fontStyle, language: language, onToggleItem: onToggleChecklistItem)
            case .image, .slideshow:
                EmptyView()
            }
        }
        .shadow(
            color: widget.textShadow ? Color.black.opacity(0.45) : .clear,
            radius: widget.textShadow ? 4 : 0,
            x: 0,
            y: widget.textShadow ? 1 : 0
        )
    }
}

private struct ClockWidgetView: View {
    let clock: ClockSettings
    let fontStyle: WidgetFontStyle
    let now: Date
    let reduced: Bool

    private var showSeconds: Bool { clock.showSeconds && !reduced }
    private var ink: Color { Color(hex: clock.textColorHex, fallback: .white) }

    var body: some View {
        GeometryReader { proxy in
            let minSide = min(proxy.size.width, proxy.size.height)
            Group {
                if clock.style == .digital {
                    VStack(spacing: max(2, minSide * 0.04)) {
                        Text(formattedTime)
                            .font(fontStyle.font(size: max(18, minSide * 0.4), emphasized: true))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.35)
                            .foregroundStyle(ink)
                        if clock.showDate {
                            Text(formattedDate)
                                .font(fontStyle.font(size: max(10, minSide * 0.13), emphasized: false))
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                                .foregroundStyle(ink.opacity(0.76))
                        }
                    }
                    .padding(max(10, minSide * 0.1))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: max(4, minSide * 0.04)) {
                        AnalogClockFace(
                            date: now,
                            timeZone: clock.timeZone,
                            showSeconds: showSeconds,
                            minimal: fontStyle == .thin,
                            ink: ink
                        )
                        .aspectRatio(1, contentMode: .fit)
                        if clock.showDate {
                            Text(formattedDate)
                                .font(fontStyle.font(size: max(10, minSide * 0.1), emphasized: false))
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                                .foregroundStyle(ink.opacity(0.78))
                        }
                    }
                    .padding(max(10, minSide * 0.08))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private var formattedTime: String {
        let formatter = DateFormatter()
        formatter.timeZone = clock.timeZone
        if clock.use24Hour {
            formatter.dateFormat = showSeconds ? "HH:mm:ss" : "HH:mm"
        } else {
            formatter.dateFormat = showSeconds ? "h:mm:ss a" : "h:mm a"
        }
        return formatter.string(from: now)
    }

    private var formattedDate: String {
        let formatter = DateFormatter()
        formatter.timeZone = clock.timeZone
        formatter.dateFormat = "EEE, d MMM"
        return formatter.string(from: now)
    }
}

private struct AnalogClockFace: View {
    let date: Date
    let timeZone: TimeZone
    let showSeconds: Bool
    let minimal: Bool
    let ink: Color

    var body: some View {
        Canvas { context, size in
            let radius = min(size.width, size.height) / 2
            let center = CGPoint(x: size.width / 2, y: size.height / 2)

            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let comps = calendar.dateComponents([.hour, .minute, .second], from: date)
            let hour = Double(comps.hour ?? 0).truncatingRemainder(dividingBy: 12)
            let minute = Double(comps.minute ?? 0)
            let second = Double(comps.second ?? 0)

            if !minimal {
                let ring = Path(ellipseIn: CGRect(x: center.x - radius + 2, y: center.y - radius + 2,
                                                  width: (radius - 2) * 2, height: (radius - 2) * 2))
                context.stroke(ring, with: .color(ink.opacity(0.24)), lineWidth: max(1.2, radius * 0.035))
            }

            let tickCount = minimal ? 4 : 12
            for tick in 0..<tickCount {
                let angle = (Double(tick) / Double(tickCount)) * 2 * .pi - .pi / 2
                let major = minimal || tick % 3 == 0
                let inner = radius * (minimal ? 0.84 : (major ? 0.76 : 0.83))
                let outer = radius * 0.92
                var path = Path()
                path.move(to: CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner))
                path.addLine(to: CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer))
                context.stroke(
                    path,
                    with: .color(ink.opacity(major ? 0.82 : 0.4)),
                    style: StrokeStyle(lineWidth: max(1.0, radius * (minimal ? 0.025 : (major ? 0.045 : 0.022))), lineCap: .round)
                )
            }

            func drawHand(angle: Double, length: Double, width: Double, color: Color) {
                var path = Path()
                path.move(to: center)
                path.addLine(to: CGPoint(x: center.x + cos(angle) * length, y: center.y + sin(angle) * length))
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
            }

            let hourAngle = ((hour + minute / 60.0) / 12.0) * 2 * .pi - .pi / 2
            let minuteAngle = ((minute + (showSeconds ? second / 60.0 : 0)) / 60.0) * 2 * .pi - .pi / 2

            drawHand(angle: hourAngle, length: radius * 0.5, width: max(1.6, radius * (minimal ? 0.042 : 0.07)), color: ink)
            drawHand(angle: minuteAngle, length: radius * 0.74, width: max(1.2, radius * (minimal ? 0.028 : 0.046)), color: ink.opacity(0.92))

            if showSeconds {
                let secondAngle = (second / 60.0) * 2 * .pi - .pi / 2
                drawHand(angle: secondAngle, length: radius * 0.78, width: max(0.9, radius * 0.02), color: .orange)
            }

            let pin = radius * (minimal ? 0.05 : 0.075)
            let dot = Path(ellipseIn: CGRect(x: center.x - pin, y: center.y - pin, width: pin * 2, height: pin * 2))
            context.fill(dot, with: .color(showSeconds ? .orange : ink))
        }
    }
}

private struct CountdownWidgetView: View {
    let countdown: CountdownSettings
    let fontStyle: WidgetFontStyle
    let now: Date
    let language: InterfaceLanguage

    private func tr(_ key: String) -> String { language.text(key) }
    private var ink: Color { Color(hex: countdown.textColorHex, fallback: .white) }

    var body: some View {
        let summary = CountdownFormatter.summary(
            from: now,
            to: countdown.targetDate,
            countUpAfterTarget: countdown.countUpAfterTarget
        )
        GeometryReader { proxy in
            let minSide = min(proxy.size.width, proxy.size.height)
            VStack(alignment: .leading, spacing: max(4, minSide * 0.05)) {
                Text(countdown.title.isEmpty ? tr("Countdown") : countdown.title)
                    .font(fontStyle.font(size: max(11, minSide * 0.13), emphasized: true))
                    .lineLimit(1)
                    .foregroundStyle(ink.opacity(0.84))
                Spacer(minLength: 0)
                if countdown.showTime {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if summary.days > 0 {
                            unit(summary.days, label: tr("d"), minSide: minSide)
                        }
                        unit(summary.hours, label: tr("h"), minSide: minSide)
                        unit(summary.minutes, label: tr("m"), minSide: minSide)
                    }
                    .minimumScaleFactor(0.4)
                    .lineLimit(1)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(summary.days)")
                            .font(fontStyle.font(size: max(22, minSide * 0.4), emphasized: true))
                            .monospacedDigit()
                            .foregroundStyle(ink)
                        Text(tr("days"))
                            .font(fontStyle.font(size: max(12, minSide * 0.15), emphasized: false))
                            .foregroundStyle(ink.opacity(0.78))
                    }
                    .minimumScaleFactor(0.4)
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
                HStack {
                    Text(statusText(summary: summary))
                        .font(fontStyle.font(size: max(10, minSide * 0.1), emphasized: false))
                        .foregroundStyle(ink.opacity(0.7))
                    Spacer()
                    Text(formattedTarget)
                        .font(fontStyle.font(size: max(10, minSide * 0.095), emphasized: false))
                        .foregroundStyle(ink.opacity(0.62))
                }
                .lineLimit(1)
            }
            .padding(max(12, minSide * 0.1))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private func unit(_ value: Int, label: String, minSide: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text("\(value)")
                .font(fontStyle.font(size: max(18, minSide * 0.3), emphasized: true))
                .monospacedDigit()
                .foregroundStyle(ink)
            Text(label)
                .font(fontStyle.font(size: max(10, minSide * 0.12), emphasized: false))
                .foregroundStyle(ink.opacity(0.72))
        }
    }

    private func statusText(summary: CountdownFormatter.Summary) -> String {
        if summary.isPast {
            return countdown.countUpAfterTarget ? tr("Elapsed") : tr("Completed")
        }
        return tr("Remaining")
    }

    private var formattedTarget: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = countdown.showTime ? .short : .none
        return formatter.string(from: countdown.targetDate)
    }
}

private struct NoteWidgetView: View {
    let note: NoteSettings
    let fontStyle: WidgetFontStyle
    let language: InterfaceLanguage
    let onToggleItem: ((UUID) -> Void)?

    private func tr(_ key: String) -> String { language.text(key) }
    private var ink: Color { Color(hex: note.textColorHex, fallback: .primary) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !note.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(note.title)
                    .font(fontStyle.font(size: note.fontSize + 2, emphasized: true))
                    .foregroundStyle(ink)
                    .lineLimit(2)
            }

            if note.style == .text {
                if note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(tr("Double-click to edit note"))
                        .font(fontStyle.font(size: note.fontSize, emphasized: false))
                        .foregroundStyle(ink.opacity(0.45))
                } else {
                    Text(note.body)
                        .font(fontStyle.font(size: note.fontSize, emphasized: false))
                        .foregroundStyle(ink.opacity(0.92))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                if note.items.isEmpty {
                    Text(tr("Double-click to add items"))
                        .font(fontStyle.font(size: note.fontSize, emphasized: false))
                        .foregroundStyle(ink.opacity(0.45))
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(note.items) { item in
                            HStack(alignment: .top, spacing: 8) {
                                Button {
                                    onToggleItem?(item.id)
                                } label: {
                                    Image(systemName: item.completed ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: max(13, note.fontSize + 1)))
                                        .foregroundStyle(item.completed ? ink.opacity(0.5) : ink.opacity(0.85))
                                        .frame(width: 20, height: 20)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Text(item.text.isEmpty ? tr("Untitled item") : item.text)
                                    .font(fontStyle.font(size: note.fontSize, emphasized: false))
                                    .strikethrough(item.completed)
                                    .foregroundStyle(item.completed ? ink.opacity(0.45) : ink.opacity(0.92))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
