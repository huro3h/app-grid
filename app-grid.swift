import AppKit
import SwiftUI

struct AppItem: Identifiable, Hashable {
    let id: String
    let name: String
    let fileName: String
    let url: URL
}

enum AppScanner {
    static let roots = [
        "/Applications",
        "/System/Applications",
        NSHomeDirectory() + "/Applications",
    ]

    static func scan(excluding ownBundleID: String?) -> [AppItem] {
        let fm = FileManager.default
        var seen = Set<String>()
        var items: [AppItem] = []
        for root in roots {
            guard let walker = fm.enumerator(
                at: URL(fileURLWithPath: root),
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            for case let url as URL in walker {
                if walker.level > 3 { walker.skipDescendants(); continue }
                guard url.pathExtension == "app" else { continue }
                let resolved = url.resolvingSymlinksInPath()
                let key = Bundle(url: resolved)?.bundleIdentifier ?? resolved.path
                if key == ownBundleID || seen.contains(key) { continue }
                seen.insert(key)
                items.append(AppItem(
                    id: resolved.path,
                    name: displayName(of: resolved),
                    fileName: resolved.deletingPathExtension().lastPathComponent,
                    url: resolved
                ))
            }
        }
        return items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func displayName(of url: URL) -> String {
        let name = (try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName)
            ?? FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}

final class IconCache {
    static let shared = IconCache()
    private var store: [String: NSImage] = [:]

    func icon(for path: String) -> NSImage {
        if let hit = store[path] { return hit }
        let image = NSWorkspace.shared.icon(forFile: path)
        store[path] = image
        return image
    }
}

final class GridModel: ObservableObject {
    @Published var apps: [AppItem] = []
    @Published var query = "" {
        didSet {
            guard query != oldValue else { return }
            page = 0
            selection = query.isEmpty ? nil : 0
        }
    }
    @Published var page = 0
    @Published var selection: Int?
    @Published var columns = GridSettings.defaultColumns
    @Published var rows = GridSettings.defaultRows
    @Published var showCount = 0

    var perPage: Int { columns * rows }

    var filtered: [AppItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return apps }
        let variants = Set([
            q,
            q.applyingTransform(.hiraganaToKatakana, reverse: false) ?? q,
            q.applyingTransform(.hiraganaToKatakana, reverse: true) ?? q,
        ])
        func matches(_ s: String) -> Bool { variants.contains { s.localizedStandardContains($0) } }
        func prefix(_ s: String) -> Bool {
            variants.contains { s.range(of: $0, options: [.caseInsensitive, .anchored]) != nil }
        }
        let hits = apps.filter { matches($0.name) || matches($0.fileName) }
        return hits.filter { prefix($0.name) || prefix($0.fileName) }
            + hits.filter { !(prefix($0.name) || prefix($0.fileName)) }
    }

    var pageCount: Int { max(1, (filtered.count + perPage - 1) / perPage) }

    func items(onPage p: Int) -> ArraySlice<AppItem> {
        let list = filtered
        let start = p * perPage
        guard start < list.count else { return [] }
        return list[start..<min(start + perPage, list.count)]
    }

    func turnPage(by delta: Int) {
        let next = min(max(page + delta, 0), pageCount - 1)
        guard next != page else { return }
        page = next
        if let s = selection, s / perPage != page { selection = page * perPage }
    }

    func moveSelection(dx: Int, dy: Int) {
        let count = filtered.count
        guard count > 0 else { return }
        guard let current = selection else {
            selection = page * perPage
            return
        }
        let next = min(max(current + dx + dy * columns, 0), count - 1)
        selection = next
        page = next / perPage
    }

    func reload() {
        let ownID = Bundle.main.bundleIdentifier
        DispatchQueue.global(qos: .userInitiated).async {
            let scanned = AppScanner.scan(excluding: ownID)
            DispatchQueue.main.async {
                if scanned != self.apps { self.apps = scanned }
                self.page = min(self.page, self.pageCount - 1)
            }
        }
    }
}

struct AppCell: View {
    let item: AppItem
    let iconSize: CGFloat
    let selected: Bool

    var body: some View {
        VStack(spacing: 8) {
            Image(nsImage: IconCache.shared.icon(for: item.id))
                .resizable()
                .interpolation(.high)
                .frame(width: iconSize, height: iconSize)
            Text(item.name)
                .font(.system(size: max(11, iconSize * 0.15)))
                .foregroundColor(.white)
                .lineLimit(1)
                .truncationMode(.tail)
                .shadow(color: .black.opacity(0.6), radius: 2, y: 1)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.white.opacity(selected ? 0.22 : 0))
        )
        .contentShape(Rectangle())
    }
}

enum GridSettings {
    static let columnsKey = "columns"
    static let rowsKey = "rows"
    static let defaultColumns = 12
    static let defaultRows = 7
    static let columnRange = 4...20
    static let rowRange = 3...12

    static func register() {
        UserDefaults.standard.register(defaults: [columnsKey: defaultColumns, rowsKey: defaultRows])
    }

    static var columns: Int { clamp(UserDefaults.standard.integer(forKey: columnsKey), columnRange) }
    static var rows: Int { clamp(UserDefaults.standard.integer(forKey: rowsKey), rowRange) }

    private static func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

struct SettingsView: View {
    @AppStorage(GridSettings.columnsKey) private var columns = GridSettings.defaultColumns
    @AppStorage(GridSettings.rowsKey) private var rows = GridSettings.defaultRows

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("1ページに並べるアプリの数")
                .font(.headline)
            Stepper("横: \(columns) 個", value: $columns, in: GridSettings.columnRange)
            Stepper("縦: \(rows) 個", value: $rows, in: GridSettings.rowRange)
            Text("1ページ \(columns * rows) 個。縦長の画面では横と縦を入れ替えて並べます。")
                .font(.caption)
                .foregroundColor(.secondary)
            HStack {
                Spacer()
                Button("標準に戻す(横 \(GridSettings.defaultColumns)・縦 \(GridSettings.defaultRows))") {
                    columns = GridSettings.defaultColumns
                    rows = GridSettings.defaultRows
                }
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}

struct GridView: View {
    @ObservedObject var model: GridModel
    let onLaunch: (AppItem) -> Void
    let onDismiss: () -> Void
    let onSettings: () -> Void
    @FocusState private var searchFocused: Bool

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let gridHeight = max(geo.size.height - 200, 100)
            let margin = width * 0.05
            let cellWidth = (width - margin * 2) / CGFloat(model.columns)
            let cellHeight = gridHeight / CGFloat(model.rows)
            let iconSize = min(cellWidth * 0.55, cellHeight * 0.6, 128)

            ZStack {
                Color.black.opacity(0.2)
                    .contentShape(Rectangle())
                    .onTapGesture { onDismiss() }
                    .contextMenu {
                        Button("設定…") { onSettings() }
                    }

                VStack(spacing: 0) {
                    searchField
                        .padding(.top, 60)
                        .padding(.bottom, 40)

                    HStack(spacing: 0) {
                        ForEach(0..<model.pageCount, id: \.self) { p in
                            page(p, margin: margin, cellWidth: cellWidth, cellHeight: cellHeight, iconSize: iconSize)
                                .frame(width: width, height: gridHeight, alignment: .top)
                        }
                    }
                    .offset(x: -CGFloat(model.page) * width)
                    .frame(width: width, height: gridHeight, alignment: .leading)
                    .clipped()
                    .animation(.easeOut(duration: 0.25), value: model.page)

                    dots
                        .frame(height: 60)
                    Spacer(minLength: 0)
                }
            }
        }
        .onAppear { searchFocused = true }
        .onChange(of: model.showCount) { _, _ in searchFocused = true }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.white.opacity(0.7))
            TextField("検索", text: $model.query)
                .textFieldStyle(.plain)
                .foregroundColor(.white)
                .focused($searchFocused)
        }
        .font(.system(size: 14))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(width: 240)
        .background(Capsule().fill(Color.white.opacity(0.15)))
        .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 1))
    }

    private func page(_ p: Int, margin: CGFloat, cellWidth: CGFloat, cellHeight: CGFloat, iconSize: CGFloat) -> some View {
        let columns = Array(repeating: GridItem(.fixed(cellWidth), spacing: 0), count: model.columns)
        let offset = p * model.perPage
        let slice = Array(model.items(onPage: p).enumerated())
        return LazyVGrid(columns: columns, spacing: 0) {
            ForEach(slice, id: \.element.id) { index, item in
                AppCell(item: item, iconSize: iconSize, selected: model.selection == offset + index)
                    .frame(width: cellWidth, height: cellHeight)
                    .onTapGesture { onLaunch(item) }
                    .help(item.name)
            }
        }
        .padding(.horizontal, margin)
    }

    private var dots: some View {
        HStack(spacing: 10) {
            if model.pageCount > 1 {
                ForEach(0..<model.pageCount, id: \.self) { p in
                    Circle()
                        .fill(Color.white.opacity(p == model.page ? 0.9 : 0.35))
                        .frame(width: 8, height: 8)
                        .padding(4)
                        .contentShape(Rectangle())
                        .onTapGesture { model.page = p }
                }
            }
        }
    }
}

final class GridPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = GridModel()
    var window: GridPanel!
    var settingsWindow: NSWindow?
    var monitor: Any?
    var swipeTotal: CGFloat = 0
    var swipeDone = false
    var lastWheelTurn = Date.distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        GridSettings.register()
        buildMenu()
        buildWindow()
        installMonitor()
        model.reload()
        if !CommandLine.arguments.contains("--background") { show() }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard notification.object as? NSWindow === window, window.isVisible else { return }
        dismiss()
    }

    private var settingsVisible: Bool { settingsWindow?.isVisible ?? false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if !window.isVisible && !settingsVisible { show() }
    }

    func applicationDidResignActive(_ notification: Notification) {
        if window.isVisible { window.orderOut(nil) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "設定…", action: #selector(openSettings), keyEquivalent: "").target = self
        return menu
    }

    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "設定…", action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: "ウインドウを閉じる", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "AppGrid を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "編集")
        editMenu.addItem(withTitle: "取り消す", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "カット", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "ペースト", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    private func buildWindow() {
        window = GridPanel(
            contentRect: NSScreen.main?.frame ?? .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = false
        window.delegate = self
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        window.isReleasedWhenClosed = false

        let blur = NSVisualEffectView()
        blur.material = .fullScreenUI
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)

        let host = NSHostingView(rootView: GridView(
            model: model,
            onLaunch: { [weak self] item in self?.launch(item) },
            onDismiss: { [weak self] in self?.dismiss() },
            onSettings: { [weak self] in self?.openSettings() }
        ))
        host.frame = blur.bounds
        host.autoresizingMask = [.width, .height]
        blur.addSubview(host)
        window.contentView = blur
    }

    private func currentScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    func show() {
        guard let screen = currentScreen() else { return }
        let frame = screen.frame
        let (long, short) = (GridSettings.columns, GridSettings.rows)
        if frame.width >= frame.height {
            model.columns = long; model.rows = short
        } else {
            model.columns = short; model.rows = long
        }
        model.query = ""
        model.selection = nil
        model.page = 0
        model.reload()
        window.setFrame(frame, display: true)
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        model.showCount += 1
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            window.animator().alphaValue = 1
        }
    }

    func dismiss() {
        window.orderOut(nil)
        NSApp.hide(nil)
    }

    @objc func openSettings() {
        window.orderOut(nil)
        if settingsWindow == nil {
            let w = NSWindow(
                contentRect: .zero,
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            w.title = "AppGrid の設定"
            w.contentView = NSHostingView(rootView: SettingsView())
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func launch(_ item: AppItem) {
        dismiss()
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: item.url, configuration: config) { _, error in
            if let error { NSLog("起動に失敗: \(item.url.path): \(error.localizedDescription)") }
        }
    }

    private func installMonitor() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { [weak self] event in
            guard let self, self.window.isVisible else { return event }
            switch event.type {
            case .keyDown: return self.handleKey(event)
            case .scrollWheel: return self.handleScroll(event)
            default: return event
            }
        }
    }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if flags == .command, let key = event.charactersIgnoringModifiers {
            let actions: [String: Selector] = [
                "x": #selector(NSText.cut(_:)),
                "c": #selector(NSText.copy(_:)),
                "v": #selector(NSText.paste(_:)),
                "a": #selector(NSText.selectAll(_:)),
                "z": Selector(("undo:")),
            ]
            if let action = actions[key], NSApp.sendAction(action, to: nil, from: nil) { return nil }
            if key == "q" { NSApp.terminate(nil); return nil }
            if key == "," { openSettings(); return nil }
        }
        switch event.keyCode {
        case 53:
            if model.query.isEmpty { dismiss() } else { model.query = "" }
            return nil
        case 36, 76:
            let list = model.filtered
            if let s = model.selection, s < list.count { launch(list[s]) }
            return nil
        case 123 where flags.isEmpty: model.moveSelection(dx: -1, dy: 0); return nil
        case 124 where flags.isEmpty: model.moveSelection(dx: 1, dy: 0); return nil
        case 125 where flags.isEmpty: model.moveSelection(dx: 0, dy: 1); return nil
        case 126 where flags.isEmpty: model.moveSelection(dx: 0, dy: -1); return nil
        case 123 where flags == .command: model.turnPage(by: -1); return nil
        case 124 where flags == .command: model.turnPage(by: 1); return nil
        default: return event
        }
    }

    private func handleScroll(_ event: NSEvent) -> NSEvent? {
        if !event.momentumPhase.isEmpty { return nil }
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        let delta = abs(dx) > abs(dy) ? dx : dy

        if event.phase.isEmpty {
            guard delta != 0, Date().timeIntervalSince(lastWheelTurn) > 0.3 else { return nil }
            lastWheelTurn = Date()
            model.turnPage(by: delta < 0 ? 1 : -1)
            return nil
        }
        if event.phase.contains(.began) {
            swipeTotal = 0
            swipeDone = false
        }
        swipeTotal += delta
        if !swipeDone && abs(swipeTotal) > 30 {
            swipeDone = true
            model.turnPage(by: swipeTotal < 0 ? 1 : -1)
        }
        return nil
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
