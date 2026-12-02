import AppKit
import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

private typealias ViewState<Value> = SwiftUI.State<Value>
@main
@MainActor
enum PicgetApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var library: Library?
    private let updater = Updater()
    private var status: NSStatusItem?
    private var window: NSWindow?
    private let navigation = Navigation()
    private let launched = ProcessInfo.processInfo.systemUptime
    private let idleBenchmark = CommandLine.arguments.contains("--benchmark-idle")
    private var benchmarkDirectory: URL?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            NSApplication.shared.presentError(CocoaError(.fileNoSuchFile))
            NSApplication.shared.terminate(nil)
            return
        }
        let root: URL
        if idleBenchmark {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("Picget-benchmark-\(UUID())")
            benchmarkDirectory = root
        } else {
            root = support.appendingPathComponent("Picget", isDirectory: true)
        }
        let library = Library(root: root)
        library.onEditWidget = { [weak self] id in
            self?.openWidgetEditor(id)
        }
        self.library = library
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = NSImage(systemSymbolName: "photo.on.rectangle", accessibilityDescription: "Picget")
        icon?.isTemplate = true
        status?.button?.image = icon
        status?.button?.setAccessibilityLabel("Picget")
        let menu = NSMenu()
        for (title, selector) in [
            ("Add Widget…", #selector(add)), ("Manage Widgets", #selector(manage)),
            ("Toggle Edit Widgets", #selector(edit)), ("Show All Widgets", #selector(showAll)),
            ("Hide All Widgets", #selector(hideAll)), ("Pause or Resume All GIFs", #selector(pause)),
            ("Toggle Low Power Mode", #selector(togglePower)), ("Settings…", #selector(settings)),
            ("Check for Updates…", #selector(checkUpdates)),
            ("About Picget", #selector(about)), ("Quit Picget", #selector(quit))
        ] {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
            item.target = self
        }
        status?.menu = menu
        let appMenu = NSMenu()
        for (title, selector, shortcut) in [
            ("About Picget", #selector(about), ""),
            ("Check for Updates…", #selector(checkUpdates), ""),
            ("Settings…", #selector(settings), ","),
            ("Quit Picget", #selector(quit), "q")
        ] {
            appMenu.addItem(withTitle: title, action: selector, keyEquivalent: shortcut).target = self
        }
        let menuBar = NSMenu()
        let appItem = NSMenuItem()
        menuBar.addItem(appItem)
        appItem.submenu = appMenu
        NSApplication.shared.mainMenu = menuBar
        setStandard(UserDefaults.standard.object(forKey: "standard") as? Bool ?? true)
        updater.onUpdateAvailable = { [weak self] in self?.open(.about) }
        if idleBenchmark {
            measureIdle()
        } else {
            if UserDefaults.standard.object(forKey: "openAtLaunch") as? Bool ?? true {
                manage()
            }
            if UserDefaults.standard.object(forKey: "autoCheckUpdates") as? Bool ?? true {
                updater.check(manual: false)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        manage()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        library?.shutdown()
        if let benchmarkDirectory { try? FileManager.default.removeItem(at: benchmarkDirectory) }
    }

    private func measureIdle() {
        let startup = (ProcessInfo.processInfo.systemUptime - launched) * 1000
        Task {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            let start = ProcessInfo.processInfo.systemUptime
            let initialCPU = Self.cpuSeconds()
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            let interval = ProcessInfo.processInfo.systemUptime - start
            let percent = (Self.cpuSeconds() - initialCPU) * 100 / interval
            var usage = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &usage) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
                }
            }
            print(String(format: "startup_callback_ms=%.2f idle_cpu_percent=%.4f", startup, percent))
            if result == 0 { print("physical_footprint_bytes=\(usage.ri_phys_footprint)") }
            NSApplication.shared.terminate(nil)
        }
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
        let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
        return user + system
    }

    private func setStandard(_ standard: Bool) {
        let app = NSApplication.shared
        let policy: NSApplication.ActivationPolicy = standard ? .regular : .accessory
        guard app.activationPolicy() != policy else { return }
        if !app.setActivationPolicy(policy), app.activationPolicy() != policy {
            library?.error = "Picget could not change application mode."
        }
    }

    private func open(_ page: Page) {
        guard let library else { return }
        navigation.page = page
        if window == nil {
            let created = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 860, height: 590),
                                   styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                   backing: .buffered, defer: false)
            created.title = "Picget"
            created.minSize = CGSize(width: 690, height: 450)
            created.isReleasedWhenClosed = false
            created.contentView = NSHostingView(rootView: Management(setStandard: { [weak self] in
                self?.setStandard($0)
            }).environmentObject(library).environmentObject(navigation).environmentObject(updater))
            created.center()
            window = created
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func openWidgetEditor(_ id: UUID) {
        navigation.selectedWidgetID = id
        open(.widgets)
    }

    @objc private func add() { open(.widgets); navigation.picker = true }
    @objc private func manage() { open(.widgets) }
    @objc private func edit() { library?.editing.toggle() }
    @objc private func showAll() { library?.showAll(true) }
    @objc private func hideAll() { library?.showAll(false) }
    @objc private func pause() { library?.paused.toggle() }
    @objc private func togglePower() { if let library { library.power = library.power == .on ? .off : .on } }
    @objc private func settings() { open(.settings) }
    @objc private func checkUpdates() { open(.about); updater.check(manual: true) }
    @objc private func about() { open(.about) }
    @objc private func quit() { NSApplication.shared.terminate(nil) }
}

enum Page: String, CaseIterable { case widgets = "Widgets", settings = "Settings", about = "About" }

@MainActor
final class Navigation: ObservableObject {
    @Published var page = Page.widgets
    @Published var picker = false
    @Published var importing = false
    @Published var selectedWidgetID: UUID?
}

private enum InspectorTab: String, CaseIterable {
    case content = "Content"
    case style = "Style"
    case layout = "Layout"
}

struct Management: View {
    @AppStorage("interfaceLanguage") private var language = InterfaceLanguage.english
    private func tr(_ key: String) -> String { language.text(key) }

    @EnvironmentObject private var library: Library
    @EnvironmentObject private var navigation: Navigation
    @EnvironmentObject private var updater: Updater
    @AppStorage("appearance") private var appearance = "System"
    @ViewState<UUID?> private var selection: UUID?
    @ViewState<UUID?> private var replacing: UUID?
    @ViewState<UUID?> private var backdropTarget: UUID?
    @ViewState<UUID?> private var deletion: UUID?
    @ViewState<Bool> private var choosingBackdrop = false
    @ViewState<InspectorTab> private var inspectorTab = .content
    @ViewState<String> private var searchQuery = ""
    @ViewState<WidgetKindKey?> private var filterKind: WidgetKindKey?
    @ViewState<String> private var newChecklistItem = ""
    let setStandard: (Bool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            switch navigation.page {
            case .widgets: widgets
            case .settings: Preferences(setStandard: setStandard)
            case .about:
                VStack(spacing: 12) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 80, height: 80)
                    Text("Picget").font(.largeTitle)
                    Text("\(tr("Version")) \(Updater.currentVersion)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(tr("Your desktop. Your pictures.")).foregroundStyle(.secondary)
                    UpdateControls()
                        .padding(.top, 8)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .preferredColorScheme(appearance == "Dark" ? .dark : appearance == "Light" ? .light : nil)
        .sheet(isPresented: $navigation.picker) {
            WidgetPickerSheet(
                onSelectImage: {
                    replacing = nil
                    navigation.picker = false
                    navigation.importing = true
                },
                onCreated: { id in
                    selection = id
                    navigation.picker = false
                }
            )
        }
        .sheet(isPresented: $navigation.importing, onDismiss: { replacing = nil }) {
            ImportImage(replacing: replacing)
        }
        .sheet(item: $updater.presentedRelease) { release in
            UpdateSheet(release: release)
        }
        .fileImporter(isPresented: $choosingBackdrop, allowedContentTypes: [.png, .jpeg, .gif]) { result in
            if case .success(let url) = result, let target = backdropTarget {
                library.addFiles([url], targetID: target, asBackdrop: true)
            }
            backdropTarget = nil
        }
        .onChange(of: navigation.selectedWidgetID) { _, id in
            if let id {
                selection = id
                navigation.selectedWidgetID = nil
            }
        }
        .alert("Picget", isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) {
            Button(tr("OK")) { library.error = nil }
        } message: { Text(tr(library.error ?? "")) }
        .confirmationDialog(tr("Delete this widget?"), isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }
        ), presenting: deletion) { id in
            Button(tr("Delete Widget"), role: .destructive) { library.delete(id); deletion = nil }
        }
    }

    private var toolbar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if navigation.page == .widgets {
                    Text(tr("Widgets"))
                        .font(.title3.weight(.medium))
                    Spacer()
                    Toggle(isOn: $library.editing) {
                        Label(tr("Edit Desktop"), systemImage: library.editing ? "checkmark.circle.fill" : "hand.draw")
                    }
                    .toggleStyle(.button)
                    .controlSize(.regular)
                    .tint(library.editing ? .accentColor : nil)
                    Button { replacing = nil; navigation.picker = true } label: {
                        Label(tr("Add Widget"), systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("n")
                } else {
                    Button { navigation.page = .widgets } label: {
                        Label(tr("Widgets"), systemImage: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                    Text(tr(navigation.page.rawValue))
                        .font(.title3.weight(.medium))
                    Spacer()
                }

                Button {
                    navigation.page = navigation.page == .settings ? .widgets : .settings
                } label: {
                    Image(systemName: "gearshape")
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(navigation.page == .settings ? Color.accentColor : .secondary)
                .accessibilityLabel(tr("Settings"))
                .help(tr("Settings"))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)

            if library.editing && navigation.page == .widgets {
                HStack(spacing: 8) {
                    Image(systemName: "hand.draw")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                    Text(tr("Edit Desktop Mode is active — drag any widget to move or resize."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(tr("Done")) { library.editing = false }
                        .controlSize(.small)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.08))
            }
        }
    }

    private var filteredWidgets: [Widget] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return library.configuration.widgets.filter { widget in
            if let filterKind, widget.kind.key != filterKind { return false }
            if !trimmed.isEmpty {
                return widget.name.localizedCaseInsensitiveContains(trimmed)
                    || widgetSubtitle(widget).localizedCaseInsensitiveContains(trimmed)
            }
            return true
        }
    }

    private var presentKinds: [WidgetKindKey] {
        let keys = Set(library.configuration.widgets.map(\.kind.key))
        return WidgetKindKey.allCases.filter { keys.contains($0) }
    }

    private var widgets: some View {
        VStack(spacing: 0) {
            if library.importing {
                HStack {
                    if let progress = library.progress { ProgressView(value: progress) }
                    else { ProgressView().controlSize(.small) }
                    Spacer()
                    Button(tr("Cancel Import")) { library.cancelImport() }
                        .controlSize(.small)
                }.padding(.horizontal, 18).padding(.vertical, 8)
                Divider()
            }
            if library.configuration.widgets.isEmpty {
                emptyState
            } else {
                HSplitView {
                    sidebarPane
                        .frame(minWidth: 210, idealWidth: 235, maxWidth: 300)
                    if let widget = library.configuration.widgets.first(where: { $0.id == selection }) {
                        inspector(widget).frame(minWidth: 360)
                    } else {
                        ContentUnavailableView(tr("Select a Widget"), systemImage: "slider.horizontal.3")
                            .frame(minWidth: 360)
                    }
                }
            }
        }
        .onChange(of: library.configuration.widgets.map(\.id), initial: true) { _, ids in
            if selection.map(ids.contains) != true { selection = ids.first }
        }
        .onChange(of: selection) { _, _ in
            newChecklistItem = ""
        }
        .dropDestination(for: URL.self) { urls, _ in
            let fileURLs = urls.filter(\.isFileURL)
            guard !fileURLs.isEmpty else { return false }
            library.addFiles(fileURLs)
            return true
        }
    }

    private var emptyState: some View {
        VStack(spacing: 22) {
            VStack(spacing: 6) {
                Text(tr("No Widgets"))
                    .font(.title2.weight(.medium))
                Text(tr("Pick a widget to add or drop images / folders anywhere here."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                quickCreateButton(title: "Image", symbol: "photo") {
                    replacing = nil; navigation.importing = true
                }
                quickCreateButton(title: "Slideshow", symbol: "photo.stack") {
                    pickSlideshowFiles()
                }
                quickCreateButton(title: "Clock", symbol: "clock") {
                    selection = library.createWidget(kind: .clock(ClockSettings()), name: tr("Clock"))
                }
                quickCreateButton(title: "Countdown", symbol: "calendar.badge.clock") {
                    selection = library.createWidget(kind: .countdown(CountdownSettings(title: tr("Countdown"))), name: tr("Countdown"))
                }
                quickCreateButton(title: "Sticky Note", symbol: "note.text") {
                    selection = library.createWidget(kind: .note(NoteSettings()), name: tr("Sticky Note"))
                }
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func quickCreateButton(title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.title3.weight(.light))
                    .foregroundStyle(.primary)
                    .frame(width: 40, height: 40)
                    .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text(tr(title))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 84, height: 84)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.06), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    private var sidebarPane: some View {
        VStack(spacing: 0) {
            if library.configuration.widgets.count >= 4 || !searchQuery.isEmpty || filterKind != nil {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.tertiary)
                        .font(.caption)
                    TextField(tr("Search widgets…"), text: $searchQuery)
                        .textFieldStyle(.plain)
                        .font(.callout)
                    if !searchQuery.isEmpty {
                        Button { searchQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tr("Clear search"))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, presentKinds.count > 1 ? 6 : 8)

                if presentKinds.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            filterChip(title: tr("All"), active: filterKind == nil) { filterKind = nil }
                            ForEach(presentKinds) { kind in
                                filterChip(title: tr(kindLabel(kind)), active: filterKind == kind) {
                                    filterKind = filterKind == kind ? nil : kind
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                    }
                    .padding(.bottom, 8)
                }
                Divider()
            }

            if filteredWidgets.isEmpty {
                VStack(spacing: 6) {
                    Text(tr("No matching widgets"))
                        .font(.callout).foregroundStyle(.secondary)
                    if !searchQuery.isEmpty || filterKind != nil {
                        Button(tr("Clear Filters")) {
                            searchQuery = ""
                            filterKind = nil
                        }
                        .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selection) {
                    ForEach(filteredWidgets) { widget in
                        HStack(spacing: 10) {
                            rowLeadingIcon(widget)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(widget.name)
                                    .font(.callout)
                                    .lineLimit(1)
                                    .foregroundStyle(widget.visible ? .primary : .secondary)
                                Text(widgetSubtitle(widget))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if widget.locked {
                                Image(systemName: "lock")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .accessibilityLabel(tr("Position locked"))
                            }
                            Button {
                                library.change(widget.id) { $0.visible.toggle() }
                            } label: {
                                Image(systemName: widget.visible ? "eye" : "eye.slash")
                                    .font(.caption)
                                    .foregroundStyle(widget.visible ? .tertiary : .secondary)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(tr(widget.visible ? "Hide widget" : "Show widget"))
                        }
                        .padding(.vertical, 3)
                        .tag(widget.id)
                        .contextMenu {
                            Button(tr(widget.visible ? "Hide Widget" : "Show Widget")) {
                                library.change(widget.id) { $0.visible.toggle() }
                            }
                            Button(tr(widget.locked ? "Unlock Position" : "Lock Position")) {
                                library.change(widget.id) { $0.locked.toggle() }
                            }
                            Divider()
                            Button(tr("Duplicate Widget")) { library.duplicate(widget.id) }
                            Button(tr("Delete Widget…"), role: .destructive) { deletion = widget.id }
                        }
                    }
                }
                .listStyle(.sidebar)
            }
        }
    }

    private func filterChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(active ? .semibold : .regular))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(active ? Color.primary.opacity(0.14) : Color.clear, in: Capsule())
                .overlay(Capsule().strokeBorder(.primary.opacity(active ? 0.25 : 0.08), lineWidth: 0.5))
                .foregroundStyle(active ? .primary : .secondary)
        }
        .buttonStyle(.plain)
    }

    private func kindLabel(_ kind: WidgetKindKey) -> String {
        switch kind {
        case .image: return "Image"
        case .slideshow: return "Slideshow"
        case .clock: return "Clock"
        case .countdown: return "Countdown"
        case .note: return "Sticky Note"
        }
    }

    @ViewBuilder
    private func rowLeadingIcon(_ widget: Widget) -> some View {
        switch widget.kind {
        case .image(let asset):
            Thumbnail(asset: asset, size: 28)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        case .slideshow(let slideshow):
            if let asset = slideshow.currentAsset {
                Thumbnail(asset: asset, size: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                kindBadge("photo.stack")
            }
        case .clock:
            kindBadge("clock")
        case .countdown:
            kindBadge("calendar.badge.clock")
        case .note:
            kindBadge("note.text")
        }
    }

    private func kindBadge(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.callout.weight(.light))
            .foregroundStyle(.secondary)
            .frame(width: 28, height: 28)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func widgetSubtitle(_ widget: Widget) -> String {
        switch widget.kind {
        case .image(let asset):
            return library.configuration.assets[asset]?.format.uppercased() ?? tr("Missing image")
        case .slideshow(let slideshow):
            return "\(tr("Slideshow")) · \(slideshow.assets.count)"
        case .clock(let clock):
            return "\(tr("Clock")) · \(tr(clock.style == .digital ? "Digital" : "Analog"))"
        case .countdown:
            return tr("Countdown")
        case .note(let note):
            if note.style == .checklist {
                let done = note.items.filter(\.completed).count
                return "\(tr("Checklist")) · \(done)/\(note.items.count)"
            }
            return tr("Sticky Note")
        }
    }

    private func field<T>(_ widget: Widget, _ path: WritableKeyPath<Widget, T>) -> Binding<T> {
        Binding(get: { library.configuration.widgets.first(where: { $0.id == widget.id })?[keyPath: path] ?? widget[keyPath: path] },
                set: { value in library.change(widget.id) { $0[keyPath: path] = value } })
    }

    private func radiusControl(_ widget: Widget) -> some View {
        let size = Displays.position(widget).size
        let maximum = Widget.maximumRadius(in: size)
        let radius = field(widget, \.radius)
        let displayed = Binding(
            get: { min(radius.wrappedValue, maximum) },
            set: { value in
                guard value.isFinite else { return }
                radius.wrappedValue = min(maximum, max(0, value))
            }
        )
        return HStack(spacing: 8) {
            Slider(value: displayed, in: 0...maximum) { Text(tr("Corner radius")) }
            TextField(tr("Corner radius"), value: displayed, format: .number.precision(.fractionLength(0...2)))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 66)
            Text("pt").foregroundStyle(.secondary)
        }
        .disabled(maximum == 0)
    }

    private func dimension(_ widget: Widget, alongWidth: Bool) -> Binding<Double> {
        Binding(get: {
            let current = library.configuration.widgets.first { $0.id == widget.id } ?? widget
            let size = Displays.position(current).size
            return alongWidth ? size.width : size.height
        }, set: { value in
            guard let current = library.configuration.widgets.first(where: { $0.id == widget.id }),
                  library.editing || !current.locked else { return }
            var frame = Displays.position(current)
            let screen = Displays.screen(for: frame)
            let limit = screen?.visibleFrame.size ?? CGSize(width: 8192, height: 8192)
            frame.size = Widget.resized(frame.size, to: value, alongWidth: alongWidth,
                                        locked: current.aspectLocked, limit: limit)
            library.move(widget.id, to: frame, on: screen)
        })
    }

    private func colorBinding(get: @escaping () -> String, set: @escaping (String) -> Void) -> Binding<Color> {
        Binding(
            get: { Color(hex: get(), fallback: .white) },
            set: { color in set(NSColor(color).hexString) }
        )
    }

    private func pickSlideshowFiles(for widgetID: UUID? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.png, .jpeg, .gif, .folder]
        panel.prompt = tr("Add")
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            library.addFiles(panel.urls, targetID: widgetID, forceSlideshow: widgetID == nil)
        }
    }

    private func applySizePreset(_ widget: Widget, size: CGSize) {
        guard library.editing || !widget.locked else { return }
        var frame = Displays.position(widget)
        let screen = Displays.screen(for: frame)
        let limit = screen?.visibleFrame.size ?? CGSize(width: 8192, height: 8192)
        frame.size = CGSize(width: min(limit.width, size.width), height: min(limit.height, size.height))
        library.move(widget.id, to: frame, on: screen)
    }

    private func applyMinimalStyle(
        _ widget: Widget,
        style: BackdropStyle,
        bgHex: String,
        textHex: String,
        font: WidgetFontStyle,
        shadow: Bool,
        radius: Double = 22
    ) {
        library.change(widget.id) { current in
            current.backdrop.style = style
            current.backdrop.colorHex = bgHex
            current.fontStyle = font
            current.textShadow = shadow
            current.radius = radius
            switch current.kind {
            case .clock(var c): c.textColorHex = textHex; current.kind = .clock(c)
            case .countdown(var c): c.textColorHex = textHex; current.kind = .countdown(c)
            case .note(var n): n.textColorHex = textHex; current.kind = .note(n)
            case .image, .slideshow: break
            }
        }
    }

    private func inspector(_ widget: Widget) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                HStack(spacing: 14) {
                    compactPreview(widget)
                    VStack(alignment: .leading, spacing: 6) {
                        TextField(tr("Name"), text: field(widget, \.name))
                            .textFieldStyle(.plain)
                            .font(.headline)
                        Text("\(widgetSubtitle(widget)) · \(Int(widget.frame.width)) × \(Int(widget.frame.height)) pt")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            quickActionButton(
                                symbol: widget.visible ? "eye" : "eye.slash",
                                label: tr(widget.visible ? "Hide Widget" : "Show Widget"),
                                active: !widget.visible
                            ) {
                                library.change(widget.id) { $0.visible.toggle() }
                            }
                            quickActionButton(
                                symbol: widget.locked ? "lock.fill" : "lock.open",
                                label: tr(widget.locked ? "Unlock Position" : "Lock Position"),
                                active: widget.locked
                            ) {
                                library.change(widget.id) { $0.locked.toggle() }
                            }
                            quickActionButton(
                                symbol: "plus.square.on.square",
                                label: tr("Duplicate Widget"),
                                active: false
                            ) {
                                library.duplicate(widget.id)
                            }
                            quickActionButton(
                                symbol: "trash",
                                label: tr("Delete Widget…"),
                                active: false,
                                destructive: true
                            ) {
                                deletion = widget.id
                            }
                        }
                        .padding(.top, 2)
                    }
                    Spacer(minLength: 0)
                }

                Picker(tr("Inspector"), selection: $inspectorTab) {
                    ForEach(InspectorTab.allCases, id: \.self) { tab in
                        Text(tr(tab.rawValue)).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            Form {
                switch inspectorTab {
                case .content:
                    kindSection(widget)
                    if widget.isMediaKind {
                        Section(tr("Display")) {
                            Picker(tr("Content mode"), selection: field(widget, \.mode)) {
                                ForEach(ContentMode.allCases, id: \.self) { Text(tr($0.rawValue.capitalized)).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            if widget.mode == .crop {
                                Slider(value: field(widget, \.zoom), in: 1...4) { Text(tr("Zoom")) }
                                Slider(value: field(widget, \.cropX), in: -1...1) { Text(tr("Horizontal crop")) }
                                Slider(value: field(widget, \.cropY), in: -1...1) { Text(tr("Vertical crop")) }
                            }
                        }
                    }
                    if let primary = widget.primaryAsset, library.configuration.assets[primary]?.animated == true {
                        Section(tr("GIF Playback")) {
                            Picker(tr("Timing"), selection: field(widget, \.playback)) {
                                Text(tr("Original Timing")).tag(PlaybackMode.original)
                                Text(tr("Custom FPS Limit")).tag(PlaybackMode.capped)
                                Text(tr("Play When Visible")).tag(PlaybackMode.visible)
                                Text(tr("Paused")).tag(PlaybackMode.paused)
                                Text(tr("Static First Frame")).tag(PlaybackMode.firstFrame)
                            }
                            if widget.playback == .capped {
                                Slider(value: field(widget, \.fps), in: 1...60, step: 1) {
                                    Text("\(tr("Maximum")) \(Int(widget.fps)) FPS")
                                }
                            }
                        }
                    }

                case .style:
                    Section(tr("Style Presets")) {
                        if widget.isMediaKind {
                            let maxR = Widget.maximumRadius(in: Displays.position(widget).size)
                            HStack(spacing: 8) {
                                presetPill(tr("Minimal")) { library.change(widget.id) { $0.radius = 16 } }
                                presetPill(tr("Apple Widget")) { library.change(widget.id) { $0.radius = 22 } }
                                presetPill(tr("Sharp")) { library.change(widget.id) { $0.radius = 0 } }
                                presetPill(tr("Circle / Pill")) { library.change(widget.id) { $0.radius = maxR } }
                            }
                        } else {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    presetPill(tr("Minimal Clear")) {
                                        applyMinimalStyle(widget, style: .clear, bgHex: "#141416", textHex: "#FFFFFF", font: .thin, shadow: true)
                                    }
                                    presetPill(tr("Minimal Light"), swatch: "#FAFAFA") {
                                        applyMinimalStyle(widget, style: .color, bgHex: "#FAFAFA", textHex: "#18181B", font: .clean, shadow: false, radius: 18)
                                    }
                                    presetPill(tr("Minimal Dark"), swatch: "#141416") {
                                        applyMinimalStyle(widget, style: .color, bgHex: "#141416", textHex: "#F4F4F5", font: .thin, shadow: false, radius: 18)
                                    }
                                    presetPill(tr("Glass")) {
                                        applyMinimalStyle(widget, style: .glass, bgHex: "#1E293B", textHex: "#FFFFFF", font: .rounded, shadow: false)
                                    }
                                    presetPill(tr("Sticky Yellow"), swatch: "#FEF3C7") {
                                        applyMinimalStyle(widget, style: .color, bgHex: "#FEF3C7", textHex: "#1F2937", font: .rounded, shadow: false)
                                    }
                                }
                            }
                        }
                    }

                    Section(tr("Appearance")) {
                        HStack(spacing: 8) {
                            Slider(value: field(widget, \.opacity), in: 0...1) { Text(tr("Opacity")) }
                            Text("\(Int((widget.opacity * 100).rounded()))%")
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .trailing)
                        }
                        if widget.isMediaKind || widget.backdrop.style != .clear {
                            radiusControl(widget)
                        }
                        if !widget.isMediaKind {
                            backdropSection(widget)
                            Picker(tr("Font style"), selection: field(widget, \.fontStyle)) {
                                Text(tr("Thin")).tag(WidgetFontStyle.thin)
                                Text(tr("Clean")).tag(WidgetFontStyle.clean)
                                Text(tr("Rounded")).tag(WidgetFontStyle.rounded)
                                Text(tr("Mono")).tag(WidgetFontStyle.mono)
                                Text(tr("Serif")).tag(WidgetFontStyle.serif)
                            }
                            .pickerStyle(.segmented)
                            textColorPicker(widget)
                            Toggle(tr("Text shadow"), isOn: field(widget, \.textShadow))
                        }
                        Button(tr("Reset Appearance")) {
                            library.change(widget.id) { current in
                                current.opacity = 1
                                current.radius = 22
                                current.mode = .stretch
                                current.zoom = 1
                                current.cropX = 0
                                current.cropY = 0
                                current.fontStyle = .rounded
                                current.textShadow = false
                                if case .note(var note) = current.kind {
                                    current.backdrop = Backdrop(style: .color, colorHex: "#FEF3C7", imageAsset: nil)
                                    note.textColorHex = "#1F2937"
                                    note.fontSize = 14
                                    current.kind = .note(note)
                                } else if case .clock(var clock) = current.kind {
                                    current.backdrop = Backdrop(style: .glass, colorHex: "#1E293B", imageAsset: nil)
                                    clock.textColorHex = "#FFFFFF"
                                    current.kind = .clock(clock)
                                } else if case .countdown(var countdown) = current.kind {
                                    current.backdrop = Backdrop(style: .glass, colorHex: "#1E293B", imageAsset: nil)
                                    countdown.textColorHex = "#FFFFFF"
                                    current.kind = .countdown(countdown)
                                }
                            }
                        }
                    }

                case .layout:
                    Section(tr("Size Presets")) {
                        HStack(spacing: 8) {
                            presetPill("\(tr("Small")) · 170×170") {
                                applySizePreset(widget, size: CGSize(width: 170, height: 170))
                            }
                            presetPill("\(tr("Medium")) · 350×170") {
                                applySizePreset(widget, size: CGSize(width: 350, height: 170))
                            }
                            presetPill("\(tr("Large")) · 350×350") {
                                applySizePreset(widget, size: CGSize(width: 350, height: 350))
                            }
                        }
                        .disabled(widget.locked && !library.editing)
                    }

                    Section(tr("Position")) {
                        HStack(spacing: 12) {
                            TextField(tr("Width (pt)"), value: dimension(widget, alongWidth: true), format: .number)
                                .disabled(widget.locked && !library.editing)
                            Text("×").foregroundStyle(.secondary)
                            TextField(tr("Height (pt)"), value: dimension(widget, alongWidth: false), format: .number)
                                .disabled(widget.locked && !library.editing)
                        }
                        Toggle(tr("Lock aspect ratio"), isOn: field(widget, \.aspectLocked))
                        if let screen = Displays.screen(for: Displays.position(widget)) {
                            PositionPad(frame: Displays.position(widget), screen: screen,
                                        enabled: library.editing || !widget.locked) { frame in
                                library.move(widget.id, to: frame, on: screen)
                            }.id(widget.id)
                        }
                        Button(tr("Reset Position")) {
                            library.change(widget.id) {
                                $0.frame.origin = CGPoint(x: 80, y: 80); $0.display = nil; $0.relativeOrigin = nil
                            }
                        }
                    }

                    Section(tr("Interaction")) {
                        Toggle(tr("Lock position"), isOn: field(widget, \.locked))
                        Toggle(tr("Click-through"), isOn: field(widget, \.clickThrough))
                        Text(tr("Locked widgets still allow clicking checklists and slideshow arrows."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    @ViewBuilder
    private func compactPreview(_ widget: Widget) -> some View {
        let previewSize = CGSize(width: 128, height: 86)
        Group {
            switch widget.kind {
            case .image(let asset):
                Thumbnail(asset: asset, size: 116)
            case .slideshow(let slideshow):
                if let asset = slideshow.currentAsset {
                    Thumbnail(asset: asset, size: 116)
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: "photo.stack").font(.title3).foregroundStyle(.secondary)
                        Text(tr("Empty")).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            case .clock, .countdown, .note:
                ZStack {
                    if widget.backdrop.style == .clear {
                        LinearGradient(
                            colors: [Color.secondary.opacity(0.22), Color.secondary.opacity(0.1)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    } else if widget.backdrop.style == .color {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(hex: widget.backdrop.colorHex, fallback: .secondary))
                    } else if widget.backdrop.style == .image, let bg = widget.backdrop.imageAsset {
                        Thumbnail(asset: bg, size: 140)
                            .frame(width: previewSize.width, height: previewSize.height)
                            .clipped()
                            .overlay(Color.black.opacity(0.28))
                    } else {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(.ultraThinMaterial)
                    }
                    DesktopWidgetContent(
                        widget: widget,
                        now: Date(),
                        reduced: false,
                        language: language,
                        onToggleChecklistItem: { itemID in
                            library.toggleChecklistItem(widget.id, itemID: itemID)
                        }
                    )
                }
            }
        }
        .frame(width: previewSize.width, height: previewSize.height)
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
    }

    private func quickActionButton(symbol: String, label: String, active: Bool, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.caption)
                .foregroundStyle(destructive ? .red.opacity(0.85) : (active ? Color.accentColor : .secondary))
                .frame(width: 26, height: 22)
                .background(active ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private func presetPill(_ title: String, swatch: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let swatch {
                    Circle()
                        .fill(Color(hex: swatch))
                        .frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(.primary.opacity(0.2), lineWidth: 0.5))
                }
                Text(title).font(.caption)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.primary.opacity(0.05), in: Capsule())
            .overlay(Capsule().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func textColorPicker(_ widget: Widget) -> some View {
        switch widget.kind {
        case .clock(let clock):
            ColorPicker(tr("Text color"), selection: colorBinding(
                get: { clock.textColorHex },
                set: { hex in
                    library.change(widget.id) {
                        if case .clock(var c) = $0.kind { c.textColorHex = hex; $0.kind = .clock(c) }
                    }
                }
            ), supportsOpacity: false)
        case .countdown(let countdown):
            ColorPicker(tr("Text color"), selection: colorBinding(
                get: { countdown.textColorHex },
                set: { hex in
                    library.change(widget.id) {
                        if case .countdown(var c) = $0.kind { c.textColorHex = hex; $0.kind = .countdown(c) }
                    }
                }
            ), supportsOpacity: false)
        case .note(let note):
            ColorPicker(tr("Text color"), selection: colorBinding(
                get: { note.textColorHex },
                set: { hex in
                    library.change(widget.id) {
                        if case .note(var n) = $0.kind { n.textColorHex = hex; $0.kind = .note(n) }
                    }
                }
            ), supportsOpacity: false)
        case .image, .slideshow:
            EmptyView()
        }
    }

    @ViewBuilder
    private func backdropSection(_ widget: Widget) -> some View {
        let backdrop = field(widget, \.backdrop)
        Picker(tr("Backdrop"), selection: Binding(
            get: { backdrop.wrappedValue.style },
            set: { style in library.change(widget.id) { $0.backdrop.style = style } }
        )) {
            Text(tr("Clear")).tag(BackdropStyle.clear)
            Text(tr("Glass")).tag(BackdropStyle.glass)
            Text(tr("Color")).tag(BackdropStyle.color)
            Text(tr("Image")).tag(BackdropStyle.image)
        }
        .pickerStyle(.segmented)
        if widget.backdrop.style == .color {
            ColorPicker(tr("Background color"), selection: colorBinding(
                get: { widget.backdrop.colorHex },
                set: { hex in library.change(widget.id) { $0.backdrop.colorHex = hex } }
            ), supportsOpacity: false)
            HStack(spacing: 8) {
                ForEach(["#FAFAFA", "#141416", "#FEF3C7", "#2563EB", "#1E293B", "#FCE7F3", "#DCFCE7"], id: \.self) { hex in
                    Button {
                        library.change(widget.id) { $0.backdrop.colorHex = hex }
                    } label: {
                        Circle()
                            .fill(Color(hex: hex))
                            .frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(.primary.opacity(widget.backdrop.colorHex == hex ? 0.8 : 0.2), lineWidth: 1.2))
                    }
                    .buttonStyle(.plain)
                }
            }
        } else if widget.backdrop.style == .image {
            Button(tr("Choose Backdrop Image…")) {
                backdropTarget = widget.id
                choosingBackdrop = true
            }
        }
    }

    @ViewBuilder
    private func kindSection(_ widget: Widget) -> some View {
        switch widget.kind {
        case .image:
            Section(tr("Image")) {
                HStack {
                    Button(tr("Replace Image…")) { replacing = widget.id; navigation.importing = true }
                    if let remote = widget.remote {
                        Button(tr("Refresh Image")) { library.add(remote, replacing: widget.id, remote: true) }
                    }
                }
            }
        case .slideshow(let slideshow):
            Section(tr("Slideshow")) {
                HStack {
                    Button(tr("Add Images / Folder…")) { pickSlideshowFiles(for: widget.id) }
                    Spacer()
                    if slideshow.assets.count > 1 {
                        Button { library.stepSlideshow(widget.id, delta: -1) } label: { Image(systemName: "chevron.left") }
                        Button { library.stepSlideshow(widget.id, delta: 1) } label: { Image(systemName: "chevron.right") }
                    }
                }
                Picker(tr("Switch every"), selection: Binding(
                    get: { slideshow.intervalSeconds },
                    set: { seconds in
                        library.change(widget.id) {
                            if case .slideshow(var s) = $0.kind { s.intervalSeconds = seconds; $0.kind = .slideshow(s) }
                        }
                    }
                )) {
                    Text("5 s").tag(5.0)
                    Text("15 s").tag(15.0)
                    Text("30 s").tag(30.0)
                    Text("1 min").tag(60.0)
                    Text("5 min").tag(300.0)
                    Text("15 min").tag(900.0)
                    Text("30 min").tag(1800.0)
                    Text("1 hr").tag(3600.0)
                }
                Toggle(tr("Shuffle"), isOn: Binding(
                    get: { slideshow.shuffle },
                    set: { value in
                        library.change(widget.id) {
                            if case .slideshow(var s) = $0.kind { s.shuffle = value; $0.kind = .slideshow(s) }
                        }
                    }
                ))
                Text("\(slideshow.assets.count) / \(SlideshowSettings.maxAssets) \(tr("images"))")
                    .font(.caption).foregroundStyle(.secondary)
                if !slideshow.assets.isEmpty {
                    ForEach(Array(slideshow.assets.enumerated()), id: \.offset) { idx, assetID in
                        HStack {
                            Thumbnail(asset: assetID, size: 28)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            Text("#\(idx + 1)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(idx == slideshow.currentIndex ? .primary : .secondary)
                            Spacer()
                            Button(role: .destructive) {
                                library.removeSlideshowAsset(widget.id, assetID: assetID)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
        case .clock(let clock):
            Section(tr("Clock")) {
                Picker(tr("Clock style"), selection: Binding(
                    get: { clock.style },
                    set: { style in
                        library.change(widget.id) {
                            if case .clock(var c) = $0.kind { c.style = style; $0.kind = .clock(c) }
                        }
                    }
                )) {
                    Text(tr("Digital")).tag(ClockStyle.digital)
                    Text(tr("Analog")).tag(ClockStyle.analog)
                }
                .pickerStyle(.segmented)
                if clock.style == .digital {
                    Toggle(tr("24-hour time"), isOn: Binding(
                        get: { clock.use24Hour },
                        set: { value in
                            library.change(widget.id) {
                                if case .clock(var c) = $0.kind { c.use24Hour = value; $0.kind = .clock(c) }
                            }
                        }
                    ))
                }
                Toggle(tr("Show seconds"), isOn: Binding(
                    get: { clock.showSeconds },
                    set: { value in
                        library.change(widget.id) {
                            if case .clock(var c) = $0.kind { c.showSeconds = value; $0.kind = .clock(c) }
                        }
                    }
                ))
                Toggle(tr("Show date"), isOn: Binding(
                    get: { clock.showDate },
                    set: { value in
                        library.change(widget.id) {
                            if case .clock(var c) = $0.kind { c.showDate = value; $0.kind = .clock(c) }
                        }
                    }
                ))
                Picker(tr("Time zone"), selection: Binding(
                    get: { clock.timeZoneID },
                    set: { tz in
                        library.change(widget.id) {
                            if case .clock(var c) = $0.kind { c.timeZoneID = tz; $0.kind = .clock(c) }
                        }
                    }
                )) {
                    let presets = Array(Set([TimeZone.current.identifier, clock.timeZoneID,
                                             "Asia/Bangkok", "Asia/Tokyo", "UTC",
                                             "Europe/London", "America/New_York", "America/Los_Angeles"])).sorted()
                    ForEach(presets, id: \.self) { id in
                        Text(id == TimeZone.current.identifier ? "\(id) (\(tr("Local")))" : id).tag(id)
                    }
                }
            }
        case .countdown(let countdown):
            Section(tr("Countdown")) {
                TextField(tr("Event title"), text: Binding(
                    get: { countdown.title },
                    set: { value in
                        library.change(widget.id) {
                            if case .countdown(var c) = $0.kind { c.title = value; $0.kind = .countdown(c) }
                        }
                    }
                ))
                DatePicker(tr("Target date"), selection: Binding(
                    get: { countdown.targetDate },
                    set: { date in
                        library.change(widget.id) {
                            if case .countdown(var c) = $0.kind { c.targetDate = date; $0.kind = .countdown(c) }
                        }
                    }
                ))
                Toggle(tr("Show hours and minutes"), isOn: Binding(
                    get: { countdown.showTime },
                    set: { value in
                        library.change(widget.id) {
                            if case .countdown(var c) = $0.kind { c.showTime = value; $0.kind = .countdown(c) }
                        }
                    }
                ))
                Toggle(tr("Count up after target"), isOn: Binding(
                    get: { countdown.countUpAfterTarget },
                    set: { value in
                        library.change(widget.id) {
                            if case .countdown(var c) = $0.kind { c.countUpAfterTarget = value; $0.kind = .countdown(c) }
                        }
                    }
                ))
            }
        case .note(let note):
            Section(tr("Sticky Note")) {
                Picker(tr("Note style"), selection: Binding(
                    get: { note.style },
                    set: { style in
                        library.change(widget.id) {
                            if case .note(var n) = $0.kind { n.style = style; $0.kind = .note(n) }
                        }
                    }
                )) {
                    Text(tr("Text")).tag(NoteStyle.text)
                    Text(tr("Checklist")).tag(NoteStyle.checklist)
                }
                .pickerStyle(.segmented)
                TextField(tr("Title"), text: Binding(
                    get: { note.title },
                    set: { value in
                        library.change(widget.id) {
                            if case .note(var n) = $0.kind { n.title = value; $0.kind = .note(n) }
                        }
                    }
                ))
                Slider(value: Binding(
                    get: { note.fontSize },
                    set: { value in
                        library.change(widget.id) {
                            if case .note(var n) = $0.kind { n.fontSize = value; $0.kind = .note(n) }
                        }
                    }
                ), in: 10...32, step: 1) {
                    Text("\(tr("Font size")) \(Int(note.fontSize)) pt")
                }
                if note.style == .text {
                    TextEditor(text: Binding(
                        get: { note.body },
                        set: { value in
                            library.change(widget.id) {
                                if case .note(var n) = $0.kind { n.body = value; $0.kind = .note(n) }
                            }
                        }
                    ))
                    .font(.body)
                    .frame(minHeight: 130)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                } else {
                    HStack(spacing: 8) {
                        TextField(tr("Add a checklist item…"), text: $newChecklistItem)
                            .onSubmit { appendChecklistItem(to: widget.id) }
                        Button {
                            appendChecklistItem(to: widget.id)
                        } label: {
                            Image(systemName: "plus.circle.fill")
                        }
                        .buttonStyle(.borderless)
                        .disabled(newChecklistItem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    ForEach(note.items) { item in
                        HStack(spacing: 8) {
                            Button {
                                library.toggleChecklistItem(widget.id, itemID: item.id)
                            } label: {
                                Image(systemName: item.completed ? "checkmark.circle.fill" : "circle")
                            }
                            .buttonStyle(.borderless)
                            TextField(tr("Item"), text: Binding(
                                get: { item.text },
                                set: { text in
                                    library.change(widget.id) {
                                        if case .note(var n) = $0.kind,
                                           let idx = n.items.firstIndex(where: { $0.id == item.id }) {
                                            n.items[idx].text = text
                                            $0.kind = .note(n)
                                        }
                                    }
                                }
                            ))
                            Button(role: .destructive) {
                                library.change(widget.id) {
                                    if case .note(var n) = $0.kind {
                                        n.items.removeAll { $0.id == item.id }
                                        $0.kind = .note(n)
                                    }
                                }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
    }

    private func appendChecklistItem(to widgetID: UUID) {
        let trimmed = newChecklistItem.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        library.change(widgetID) {
            if case .note(var n) = $0.kind {
                n.items.append(ChecklistItem(text: trimmed))
                $0.kind = .note(n)
            }
        }
        newChecklistItem = ""
    }
}

private struct WidgetPickerSheet: View {
    @AppStorage("interfaceLanguage") private var language = InterfaceLanguage.english
    private func tr(_ key: String) -> String { language.text(key) }

    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    let onSelectImage: () -> Void
    let onCreated: (UUID) -> Void

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(tr("Add Widget")).font(.title2.bold())
            Text(tr("Choose a widget kind to place on your desktop."))
                .foregroundStyle(.secondary)
            LazyVGrid(columns: columns, spacing: 12) {
                card(title: "Image", subtitle: "Single PNG, JPEG, or GIF", symbol: "photo", color: .green) {
                    onSelectImage()
                }
                card(title: "Slideshow", subtitle: "Rotate multiple photos or a folder", symbol: "photo.stack", color: .indigo) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = true
                    panel.allowedContentTypes = [.png, .jpeg, .gif, .folder]
                    panel.prompt = tr("Add")
                    if panel.runModal() == .OK, !panel.urls.isEmpty {
                        library.addFiles(panel.urls, forceSlideshow: true)
                        dismiss()
                    }
                }
                card(title: "Clock", subtitle: "Digital or analog time and date", symbol: "clock", color: .blue) {
                    let id = library.createWidget(kind: .clock(ClockSettings()), name: tr("Clock"))
                    onCreated(id)
                }
                card(title: "Countdown", subtitle: "Track days and time to an event", symbol: "calendar.badge.clock", color: .orange) {
                    let id = library.createWidget(kind: .countdown(CountdownSettings(title: tr("Countdown"))), name: tr("Countdown"))
                    onCreated(id)
                }
                card(title: "Sticky Note", subtitle: "Quick note or clickable checklist", symbol: "note.text", color: .yellow) {
                    let id = library.createWidget(kind: .note(NoteSettings()), name: tr("Sticky Note"))
                    onCreated(id)
                }
            }
            HStack {
                Button(tr("Create Empty Slideshow")) {
                    let id = library.createWidget(kind: .slideshow(SlideshowSettings()), name: tr("Slideshow"))
                    onCreated(id)
                }
                Spacer()
                Button(tr("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 480)
    }

    private func card(title: String, subtitle: String, symbol: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol)
                    .font(.title3.weight(.light))
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 38)
                    .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(tr(title)).font(.headline.weight(.medium)).foregroundStyle(.primary)
                    Text(tr(subtitle)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.06), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }
}

struct ImportImage: View {
    @AppStorage("interfaceLanguage") private var language = InterfaceLanguage.english
    private func tr(_ key: String) -> String { language.text(key) }

    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @ViewState<String> private var text = ""
    @ViewState<URL?> private var file: URL?
    @ViewState<Bool> private var choosing = false
    let replacing: UUID?

    var body: some View {
        let remote = try? Assets.remoteURL(text)
        VStack(alignment: .leading, spacing: 16) {
            Text(tr(replacing == nil ? "Add Widget" : "Replace Image")).font(.title2.bold())
            Button(file?.lastPathComponent ?? tr("Choose File…")) { choosing = true }
                .fileImporter(isPresented: $choosing, allowedContentTypes: [.png, .jpeg, .gif]) { result in
                    switch result {
                    case .success(let url): file = url
                    case .failure(let error): library.error = error.localizedDescription
                    }
                }
            Text(tr("Drop a PNG, JPEG, or GIF here"))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                .dropDestination(for: URL.self) { urls, _ in
                    guard let url = urls.first, url.isFileURL else { return false }
                    file = url
                    return true
                }
            TextField(tr("HTTPS image URL"), text: $text)
                .onChange(of: text) { _, _ in file = nil }
            if file == nil && !text.isEmpty && remote == nil {
                Text(tr("Enter a valid HTTPS URL.")).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(tr("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr(replacing == nil ? "Create Widget" : "Replace Image")) {
                    guard let url = file ?? remote else { return }
                    library.add(url, replacing: replacing, remote: file == nil)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled((file ?? remote) == nil || library.importing)
            }
        }.padding(24).frame(width: 420)
    }
}

struct Preferences: View {
    @AppStorage("interfaceLanguage") private var language = InterfaceLanguage.english
    private func tr(_ key: String) -> String { language.text(key) }

    @EnvironmentObject private var library: Library
    @EnvironmentObject private var updater: Updater
    @AppStorage("standard") private var standard = true
    @AppStorage("openAtLaunch") private var openAtLaunch = true
    @AppStorage("autoCheckUpdates") private var autoCheckUpdates = true
    @AppStorage("appearance") private var appearance = "System"
    @AppStorage("defaultFPS") private var defaultFPS = 20.0
    @ViewState<SMAppService.Status> private var login = SMAppService.mainApp.status
    let setStandard: (Bool) -> Void

    var body: some View {
        Form {
            Section(tr("General")) {
                Picker(tr("Language"), selection: $language) {
                    Text("English").tag(InterfaceLanguage.english)
                    Text("ภาษาไทย").tag(InterfaceLanguage.thai)
                }
                Picker(tr("Application mode"), selection: $standard) {
                    Text(tr("Standard Application")).tag(true)
                    Text(tr("Menu Bar")).tag(false)
                }.onChange(of: standard) { _, value in setStandard(value) }
                Toggle(tr("Open management window at startup"), isOn: $openAtLaunch)
                Toggle(tr("Launch at Login"), isOn: Binding(get: { login == .enabled || login == .requiresApproval },
                    set: { enable in
                        do {
                            if enable { try SMAppService.mainApp.register() }
                            else { try SMAppService.mainApp.unregister() }
                        } catch { library.error = "Picget could not update Launch at Login." }
                        login = SMAppService.mainApp.status
                    }))
                if login == .requiresApproval {
                    Button(tr("Open Login Items Settings")) { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            Section(tr("Performance")) {
                Picker(tr("Low Power Mode"), selection: $library.power) {
                    Text(tr("Off")).tag(PowerMode.off)
                    Text(tr("On")).tag(PowerMode.on)
                    Text(tr("Follow macOS")).tag(PowerMode.system)
                }
                Toggle(tr("Freeze GIFs in Low Power Mode"), isOn: $library.freeze)
                Slider(value: $defaultFPS, in: 1...60, step: 1) { Text("\(tr("Default GIF limit")) \(Int(defaultFPS)) FPS") }
                Toggle(tr("Pause all GIFs"), isOn: $library.paused)
            }
            Section(tr("Appearance")) {
                Picker(tr("Appearance"), selection: $appearance) {
                    ForEach(["System", "Light", "Dark"], id: \.self) { Text(tr($0)).tag($0) }
                }
            }
            Section(tr("Updates")) {
                Toggle(tr("Check for updates automatically"), isOn: $autoCheckUpdates)
                HStack {
                    Text("\(tr("Current version")): \(Updater.currentVersion)")
                        .foregroundStyle(.secondary)
                    Spacer()
                    UpdateControls(compact: true)
                }
            }
        }.formStyle(.grouped)
    }
}

private struct UpdateControls: View {
    @AppStorage("interfaceLanguage") private var language = InterfaceLanguage.english
    private func tr(_ key: String) -> String { language.text(key) }

    @EnvironmentObject private var updater: Updater
    var compact = false

    var body: some View {
        VStack(alignment: compact ? .trailing : .center, spacing: 8) {
            HStack(spacing: 10) {
                Button(tr("Check for Updates…")) {
                    updater.check(manual: true)
                }
                .disabled(updater.state.isBusy)

                if !compact {
                    Button(tr("GitHub Releases")) {
                        NSWorkspace.shared.open(Updater.releasesPageURL)
                    }
                }
            }
            statusView
        }
    }

    @ViewBuilder
    private var statusView: some View {
        switch updater.state {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(tr("Checking GitHub for updates…")).font(.caption).foregroundStyle(.secondary)
            }
        case .upToDate(let version):
            Text("\(tr("Picget is up to date.")) (\(version))")
                .font(.caption).foregroundStyle(.secondary)
        case .noReleases:
            Text(tr("No releases published on GitHub yet."))
                .font(.caption).foregroundStyle(.secondary)
        case .available(let release):
            Button("\(tr("Update available")): \(release.tagName)") {
                updater.presentedRelease = release
            }
            .font(.caption)
        case .downloading(let progress):
            HStack(spacing: 6) {
                ProgressView(value: progress).controlSize(.small).frame(width: 80)
                Text(tr("Downloading update…")).font(.caption).foregroundStyle(.secondary)
            }
        case .installing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(tr("Installing update…")).font(.caption).foregroundStyle(.secondary)
            }
        case .failed(let message):
            Text(tr(message)).font(.caption).foregroundStyle(.red)
        }
    }
}

private struct UpdateSheet: View {
    @AppStorage("interfaceLanguage") private var language = InterfaceLanguage.english
    private func tr(_ key: String) -> String { language.text(key) }

    @EnvironmentObject private var updater: Updater
    let release: Updater.Release

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("Software Update")).font(.headline)
            Text("\(tr("A new version of Picget is available:")) \(release.tagName) (\(tr("current")): \(Updater.currentVersion))")
                .foregroundStyle(.secondary)
            if let notes = release.body?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                ScrollView {
                    Text(notes)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 150)
                .padding(8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
            switch updater.state {
            case .downloading(let progress):
                VStack(alignment: .leading, spacing: 6) {
                    if let progress {
                        ProgressView(value: progress)
                    } else {
                        ProgressView()
                    }
                    Text(tr("Downloading update…")).font(.caption).foregroundStyle(.secondary)
                }
            case .installing:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(tr("Installing update…")).font(.caption).foregroundStyle(.secondary)
                }
            case .failed(let message):
                Text(tr(message)).font(.caption).foregroundStyle(.red)
            default:
                EmptyView()
            }
            HStack {
                Button(tr("View on GitHub")) {
                    NSWorkspace.shared.open(release.htmlURL)
                }
                Spacer()
                Button(tr("Later")) {
                    updater.dismissReleasePrompt()
                }.keyboardShortcut(.cancelAction)
                Button(tr(release.zipAsset != nil ? "Install and Relaunch" : "Open Download Page")) {
                    updater.install(release)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(updater.state.isBusy)
            }
        }
        .padding(24)
        .frame(width: 440)
    }
}


private struct Thumbnail: View {
    @EnvironmentObject private var library: Library
    @ViewState<CGImage?> private var image: CGImage?
    let asset: UUID
    let size: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .task(id: asset) {
            image = nil
            let result = await library.thumbnail(asset, pixels: size > 128 ? 512 : 128)
            if !Task.isCancelled { image = result }
        }
        .accessibilityHidden(true)
    }
}

private struct PositionPad: View {
    @AppStorage("interfaceLanguage") private var language = InterfaceLanguage.english
    private func tr(_ key: String) -> String { language.text(key) }

    let frame: CGRect
    let screen: NSScreen
    let enabled: Bool
    let move: (CGRect) -> Void

    @ViewState<CGPoint?> private var preview: CGPoint?

    var body: some View {
        GeometryReader { proxy in
            let bounds = screen.visibleFrame
            let scale = min(proxy.size.width / max(1, bounds.width),
                            proxy.size.height / max(1, bounds.height))
            let width = bounds.width * scale
            let height = bounds.height * scale
            let marker = CGSize(width: frame.width * scale, height: frame.height * scale)
            let origin = preview ?? CGPoint(x: (frame.minX - bounds.minX) * scale,
                                            y: (bounds.maxY - frame.maxY) * scale)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6).fill(.quaternary)
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.accentColor.opacity(0.35))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor))
                    .frame(width: marker.width, height: marker.height)
                    .offset(x: origin.x, y: origin.y)
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard enabled else { return }
                    preview = Self.clamp(value.location, marker: marker, in: CGSize(width: width, height: height))
                }
                .onEnded { value in
                    defer { preview = nil }
                    guard enabled, scale > 0 else { return }
                    let point = Self.clamp(value.location, marker: marker, in: CGSize(width: width, height: height))
                    var target = frame
                    target.origin = CGPoint(x: bounds.minX + point.x / scale,
                                            y: bounds.maxY - frame.height - point.y / scale)
                    move(target)
                })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 110)
        .opacity(enabled ? 1 : 0.5)
        Text(tr(enabled ? "Drag in the preview to move this widget." : "Unlock position or turn on Edit Desktop."))
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private static func clamp(_ point: CGPoint, marker: CGSize, in bounds: CGSize) -> CGPoint {
        CGPoint(x: min(max(0, bounds.width - marker.width), max(0, point.x - marker.width / 2)),
                y: min(max(0, bounds.height - marker.height), max(0, point.y - marker.height / 2)))
    }
}


enum InterfaceLanguage: String {
    case english = "en"
    case thai = "th"

    func text(_ key: String) -> String {
        self == .thai ? Self.translations[key, default: key] : key
    }

    private static let translations = [
        "Widgets": "วิดเจ็ต",
        "Settings": "การตั้งค่า",
        "About": "เกี่ยวกับ",
        "Your desktop. Your pictures.": "เดสก์ท็อปของคุณ รูปภาพของคุณ",
        "Language": "ภาษา",
        "General": "ทั่วไป",
        "Application mode": "โหมดแอป",
        "Standard Application": "แอปมาตรฐาน",
        "Menu Bar": "แถบเมนู",
        "Open management window at startup": "เปิดหน้าต่างจัดการเมื่อเริ่มแอป",
        "Launch at Login": "เปิดเมื่อเข้าสู่ระบบ",
        "Open Login Items Settings": "เปิดการตั้งค่ารายการเข้าสู่ระบบ",
        "Picget could not update Launch at Login.": "Picget เปลี่ยนการตั้งค่าเปิดเมื่อเข้าสู่ระบบไม่ได้",
        "Performance": "ประสิทธิภาพ",
        "Low Power Mode": "โหมดประหยัดพลังงาน",
        "Off": "ปิด",
        "On": "เปิด",
        "Follow macOS": "ตามการตั้งค่า macOS",
        "Freeze GIFs in Low Power Mode": "หยุด GIF ในโหมดประหยัดพลังงาน",
        "Default GIF limit": "อัตราเฟรมสูงสุดเริ่มต้นของ GIF",
        "Pause all GIFs": "หยุด GIF ทั้งหมดชั่วคราว",
        "Appearance": "รูปลักษณ์",
        "System": "ตามระบบ",
        "Light": "สว่าง",
        "Dark": "มืด",
        "OK": "ตกลง",
        "Delete this widget?": "ลบวิดเจ็ตนี้ไหม",
        "Delete Widget": "ลบวิดเจ็ต",
        "Delete Widget…": "ลบวิดเจ็ต…",
        "Edit Desktop": "แก้ไขเดสก์ท็อป",
        "Add Widget": "เพิ่มวิดเจ็ต",
        "Cancel Import": "ยกเลิกการนำเข้า",
        "No Widgets": "ยังไม่มีวิดเจ็ต",
        "Add a picture or drop an image file here.": "เพิ่มรูปภาพหรือลากไฟล์รูปมาวางที่นี่",
        "Missing image": "ไม่พบรูปภาพ",
        "Position locked": "ล็อกตำแหน่งแล้ว",
        "Click-through": "ให้คลิกทะลุ",
        "Hide widget": "ซ่อนวิดเจ็ต",
        "Show widget": "แสดงวิดเจ็ต",
        "Select a Widget": "เลือกวิดเจ็ต",
        "Image": "รูปภาพ",
        "Name": "ชื่อ",
        "Replace Image…": "เปลี่ยนรูปภาพ…",
        "Replace Image": "เปลี่ยนรูปภาพ",
        "Refresh Image": "โหลดรูปภาพใหม่",
        "Opacity": "ความทึบ",
        "Corner radius": "รัศมีมุมโค้ง",
        "Content mode": "รูปแบบการจัดภาพ",
        "Width (pt)": "ความกว้าง (pt)",
        "Height (pt)": "ความสูง (pt)",
        "Stretch": "ยืดเต็มกรอบ",
        "Fit": "พอดีกรอบ",
        "Fill": "เต็มกรอบ",
        "Crop": "ครอบตัด",
        "Zoom": "ซูม",
        "Horizontal crop": "ครอบตัดแนวนอน",
        "Vertical crop": "ครอบตัดแนวตั้ง",
        "Reset Appearance": "รีเซ็ตรูปลักษณ์",
        "Position": "ตำแหน่ง",
        "Reset Position": "รีเซ็ตตำแหน่ง",
        "Interaction": "การโต้ตอบ",
        "Lock position": "ล็อกตำแหน่ง",
        "Lock aspect ratio": "ล็อกสัดส่วน",
        "GIF Playback": "การเล่น GIF",
        "Timing": "จังหวะการเล่น",
        "Original Timing": "ตามต้นฉบับ",
        "Custom FPS Limit": "กำหนด FPS สูงสุด",
        "Play When Visible": "เล่นเมื่อมองเห็น",
        "Paused": "หยุดชั่วคราว",
        "Static First Frame": "แสดงเฟรมแรก",
        "Maximum": "สูงสุด",
        "Duplicate Widget": "ทำสำเนาวิดเจ็ต",
        "Choose File…": "เลือกไฟล์…",
        "Drop a PNG, JPEG, or GIF here": "ลากไฟล์ PNG, JPEG หรือ GIF มาวางที่นี่",
        "HTTPS image URL": "URL รูปภาพแบบ HTTPS",
        "Enter a valid HTTPS URL.": "ป้อน URL แบบ HTTPS ที่ถูกต้อง",
        "Cancel": "ยกเลิก",
        "Create Widget": "สร้างวิดเจ็ต",
        "Drag in the preview to move this widget.": "ลากในภาพตัวอย่างเพื่อย้ายวิดเจ็ต",
        "Unlock position or turn on Edit Desktop.": "ปลดล็อกตำแหน่งหรือเปิดโหมดแก้ไขเดสก์ท็อป",
        "Check for Updates…": "ตรวจสอบอัปเดต…",
        "Updates": "อัปเดต",
        "Version": "เวอร์ชัน",
        "Current version": "เวอร์ชันปัจจุบัน",
        "current": "ปัจจุบัน",
        "Check for updates automatically": "ตรวจสอบอัปเดตอัตโนมัติ",
        "GitHub Releases": "หน้า Release บน GitHub",
        "Checking GitHub for updates…": "กำลังตรวจสอบอัปเดตจาก GitHub…",
        "Picget is up to date.": "Picget เป็นเวอร์ชันล่าสุดแล้ว",
        "No releases published on GitHub yet.": "ยังไม่มีการเผยแพร่ Release บน GitHub",
        "Update available": "มีอัปเดตใหม่",
        "Software Update": "อัปเดตซอฟต์แวร์",
        "A new version of Picget is available:": "พบ Picget เวอร์ชันใหม่:",
        "Downloading update…": "กำลังดาวน์โหลดอัปเดต…",
        "Installing update…": "กำลังติดตั้งอัปเดต…",
        "View on GitHub": "ดูบน GitHub",
        "Later": "ภายหลัง",
        "Install and Relaunch": "ติดตั้งและเปิดแอปใหม่",
        "Open Download Page": "เปิดหน้าดาวน์โหลด",
        "Could not check GitHub for updates.": "ไม่สามารถตรวจสอบอัปเดตจาก GitHub ได้",
        "Could not download the update from GitHub.": "ไม่สามารถดาวน์โหลดอัปเดตจาก GitHub ได้",
        "Could not install the downloaded update.": "ไม่สามารถติดตั้งอัปเดตที่ดาวน์โหลดมาได้",
        "Picget does not have permission to replace the app bundle.": "Picget ไม่มีสิทธิ์ในการเขียนทับไฟล์แอปพลิเคชัน",
        "Update failed. Try downloading from GitHub.": "อัปเดตไม่สำเร็จ ลองดาวน์โหลดจาก GitHub โดยตรง",
        "Choose a widget kind to place on your desktop.": "เลือกชนิดวิดเจ็ตที่ต้องการวางบนเดสก์ท็อป",
        "Single PNG, JPEG, or GIF": "รูปภาพเดี่ยว PNG, JPEG หรือ GIF",
        "Slideshow": "สไลด์โชว์",
        "Rotate multiple photos or a folder": "สลับหลายรูปภาพหรือทั้งโฟลเดอร์อัตโนมัติ",
        "Empty Slideshow": "ยังไม่มีรูปในสไลด์โชว์",
        "Create Empty Slideshow": "สร้างสไลด์โชว์เปล่า",
        "Add Images / Folder…": "เพิ่มรูปภาพ / โฟลเดอร์…",
        "Add": "เพิ่ม",
        "Switch every": "เปลี่ยนภาพทุก",
        "Shuffle": "สุ่มลำดับ",
        "images": "รูป",
        "Clock": "นาฬิกา",
        "Digital or analog time and date": "เวลาและวันที่แบบดิจิทัลหรือเข็ม",
        "Clock style": "รูปแบบนาฬิกา",
        "Digital": "ดิจิทัล",
        "Analog": "แบบเข็ม",
        "24-hour time": "รูปแบบ 24 ชั่วโมง",
        "Show seconds": "แสดงวินาที",
        "Show date": "แสดงวันที่",
        "Time zone": "เขตเวลา",
        "Local": "ในเครื่อง",
        "Text color": "สีตัวอักษร",
        "Countdown": "นับถอยหลัง",
        "Track days and time to an event": "นับวันและเวลาที่เหลือถึงวันสำคัญ",
        "Event title": "ชื่อเหตุการณ์",
        "Target date": "วันเวลาเป้าหมาย",
        "Show hours and minutes": "แสดงชั่วโมงและนาที",
        "Count up after target": "นับต่อหลังเลยเวลาเป้าหมาย",
        "Remaining": "เหลือเวลา",
        "Elapsed": "ผ่านไปแล้ว",
        "Completed": "ถึงเวลาแล้ว",
        "days": "วัน",
        "d": "วัน",
        "h": "ชม.",
        "m": "น.",
        "Sticky Note": "โน้ตแปะหน้าจอ",
        "Quick note or clickable checklist": "จดโน้ตหรือรายการติ๊กถูกบนเดสก์ท็อป",
        "Note style": "รูปแบบโน้ต",
        "Text": "ข้อความ",
        "Checklist": "รายการติ๊กถูก",
        "Title": "หัวข้อ",
        "Font size": "ขนาดตัวอักษร",
        "Item": "รายการ",
        "Add Item": "เพิ่มรายการ",
        "Untitled item": "รายการไม่มีชื่อ",
        "Double-click to edit note": "ดับเบิลคลิกเพื่อแก้ไขโน้ต",
        "Double-click to add items": "ดับเบิลคลิกเพื่อเพิ่มรายการ",
        "Backdrop": "พื้นหลัง",
        "Glass": "กระจกโปร่งแสง",
        "Color": "สีทึบ",
        "Background color": "สีพื้นหลัง",
        "Choose Backdrop Image…": "เลือกรูปพื้นหลัง…",
        "Clear": "โปร่งใส",
        "Font style": "สไตล์ฟอนต์",
        "Thin": "บาง",
        "Clean": "เรียบ",
        "Rounded": "โค้งมน",
        "Mono": "โมโน",
        "Serif": "เซอริฟ",
        "Text shadow": "เงาตัวอักษร",
        "Minimal": "มินิมอล",
        "Minimal Clear": "มินิมอลโปร่งใส",
        "Minimal Light": "มินิมอลสว่าง",
        "Minimal Dark": "มินิมอลมืด",
        "Edit Widget…": "แก้ไขวิดเจ็ต…",
        "Next Image": "รูปถัดไป",
        "Previous Image": "รูปก่อนหน้า",
        "Lock Position": "ล็อกตำแหน่ง",
        "Unlock Position": "ปลดล็อกตำแหน่ง",
        "Hide Widget": "ซ่อนวิดเจ็ต",
        "Show Widget": "แสดงวิดเจ็ต",
        "Content": "เนื้อหา",
        "Style": "สไตล์",
        "Layout": "ตำแหน่ง",
        "Display": "การแสดงผล",
        "Inspector": "ตัวปรับแต่ง",
        "Style Presets": "พรีเซ็ตสไตล์",
        "Size Presets": "พรีเซ็ตขนาด",
        "Apple Widget": "สไตล์ Apple",
        "Sharp": "มุมเหลี่ยม",
        "Circle / Pill": "วงกลม / แคปซูล",
        "Sticky Yellow": "เหลืองโน้ต",
        "Small": "เล็ก",
        "Medium": "กลาง",
        "Large": "ใหญ่",
        "All": "ทั้งหมด",
        "Search widgets…": "ค้นหาวิดเจ็ต…",
        "Clear search": "ล้างคำค้นหา",
        "No matching widgets": "ไม่พบวิดเจ็ตที่ตรงกัน",
        "Clear Filters": "ล้างตัวกรอง",
        "Pick a widget to add or drop images / folders anywhere here.": "เลือกชนิดวิดเจ็ตที่ต้องการเพิ่ม หรือลากรูปภาพ/โฟลเดอร์มาวางที่นี่ได้เลย",
        "Edit Desktop Mode is active — drag any widget to move or resize.": "เปิดโหมดแก้ไขเดสก์ท็อปอยู่ — ลากวิดเจ็ตเพื่อย้ายหรือปรับขนาดได้ทันที",
        "Done": "เสร็จสิ้น",
        "Empty": "ว่าง",
        "Add a checklist item…": "พิมพ์รายการใหม่แล้วกด Enter…",
        "Locked widgets still allow clicking checklists and slideshow arrows.": "วิดเจ็ตที่ล็อกตำแหน่งยังคงคลิกติ๊กถูกและกดเปลี่ยนรูปสไลด์โชว์ได้",
    ]
}
