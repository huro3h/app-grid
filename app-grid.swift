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

struct FolderItem: Identifiable, Hashable {
    static let idPrefix = "folder:"
    static let defaultName = "フォルダ"
    let id: String
    var name: String
    var apps: [AppItem]

    static func newID() -> String { idPrefix + UUID().uuidString }
}

enum GridEntry: Identifiable, Hashable {
    case app(AppItem)
    case folder(FolderItem)

    var id: String {
        switch self {
        case .app(let app): app.id
        case .folder(let folder): folder.id
        }
    }

    var name: String {
        switch self {
        case .app(let app): app.name
        case .folder(let folder): folder.name
        }
    }

    var apps: [AppItem] {
        switch self {
        case .app(let app): [app]
        case .folder(let folder): folder.apps
        }
    }
}

final class GridModel: ObservableObject {
    @Published var entries: [GridEntry] = []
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
    @Published var folderColumns = GridSettings.defaultFolderColumns
    @Published var folderRows = GridSettings.defaultFolderRows
    @Published var activeFolderID: String?
    @Published var folderPage = 0
    @Published var folderSelection: Int?
    @Published var showCount = 0
    var isDragging = false
    var renamingFolder = false
    var renameOnOpen = false

    var perPage: Int { columns * rows }
    var folderPerPage: Int { folderColumns * folderRows }

    var folders: [FolderItem] {
        entries.compactMap { entry -> FolderItem? in
            if case .folder(let folder) = entry { return folder }
            return nil
        }
    }

    var activeFolder: FolderItem? {
        guard let id = activeFolderID else { return nil }
        return folders.first { $0.id == id }
    }

    func folder(containing appID: String) -> FolderItem? {
        folders.first { $0.apps.contains { $0.id == appID } }
    }

    var filtered: [GridEntry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return entries }
        let variants = Set([
            q,
            q.applyingTransform(.hiraganaToKatakana, reverse: false) ?? q,
            q.applyingTransform(.hiraganaToKatakana, reverse: true) ?? q,
        ])
        func matches(_ s: String) -> Bool { variants.contains { s.localizedStandardContains($0) } }
        func prefix(_ s: String) -> Bool {
            variants.contains { s.range(of: $0, options: [.caseInsensitive, .anchored]) != nil }
        }
        let hits = entries.flatMap(\.apps).filter { matches($0.name) || matches($0.fileName) }
        let ranked = hits.filter { prefix($0.name) || prefix($0.fileName) }
            + hits.filter { !(prefix($0.name) || prefix($0.fileName)) }
        return ranked.map(GridEntry.app)
    }

    var pageCount: Int { Self.pageCount(filtered.count, perPage: perPage) }
    var folderPageCount: Int { Self.pageCount(activeFolder?.apps.count ?? 0, perPage: folderPerPage) }

    private static func pageCount(_ count: Int, perPage: Int) -> Int {
        max(1, (count + perPage - 1) / perPage)
    }

    func turnPage(by delta: Int) {
        if activeFolderID != nil {
            Self.turn(&folderPage, &folderSelection, by: delta, pageCount: folderPageCount, perPage: folderPerPage)
        } else {
            Self.turn(&page, &selection, by: delta, pageCount: pageCount, perPage: perPage)
        }
    }

    private static func turn(_ page: inout Int, _ selection: inout Int?, by delta: Int, pageCount: Int, perPage: Int) {
        let next = min(max(page + delta, 0), pageCount - 1)
        guard next != page else { return }
        page = next
        if let s = selection, s / perPage != page { selection = page * perPage }
    }

    func moveSelection(dx: Int, dy: Int) {
        if let folder = activeFolder {
            Self.step(&folderSelection, &folderPage, dx: dx, dy: dy,
                      count: folder.apps.count, columns: folderColumns, perPage: folderPerPage)
        } else {
            Self.step(&selection, &page, dx: dx, dy: dy,
                      count: filtered.count, columns: columns, perPage: perPage)
        }
    }

    private static func step(_ selection: inout Int?, _ page: inout Int, dx: Int, dy: Int,
                             count: Int, columns: Int, perPage: Int) {
        guard count > 0 else { return }
        guard let current = selection else {
            selection = min(page * perPage, count - 1)
            return
        }
        let next = min(max(current + dx + dy * columns, 0), count - 1)
        selection = next
        page = next / perPage
    }

    func move(_ id: String, to target: Int) {
        guard let from = entries.firstIndex(where: { $0.id == id }), from != target else { return }
        let entry = entries.remove(at: from)
        entries.insert(entry, at: min(max(target, 0), entries.count))
    }

    func moveInFolder(_ appID: String, to target: Int) {
        guard let folderID = activeFolderID,
              let from = activeFolder?.apps.firstIndex(where: { $0.id == appID }),
              from != target else { return }
        updateFolder(folderID) { folder in
            let app = folder.apps.remove(at: from)
            folder.apps.insert(app, at: min(max(target, 0), folder.apps.count))
        }
    }

    func openFolder(_ id: String, rename: Bool = false) {
        renameOnOpen = rename
        folderPage = 0
        folderSelection = nil
        activeFolderID = id
    }

    func closeFolder() {
        guard let folder = activeFolder else {
            activeFolderID = nil
            return
        }
        if folder.name.trimmingCharacters(in: .whitespaces).isEmpty {
            rename(folder.id, FolderItem.defaultName)
        }
        activeFolderID = nil
    }

    func rename(_ folderID: String, _ name: String) {
        updateFolder(folderID) { $0.name = name }
        saveOrder()
    }

    func merge(_ appID: String, into targetID: String) {
        guard appID != targetID,
              entries.contains(where: { $0.id == appID }),
              let target = entries.first(where: { $0.id == targetID }) else { return }
        switch target {
        case .folder:
            moveToFolder(appID, targetID)
        case .app(let targetApp):
            guard let taken = takeApp(appID),
                  let i = entries.firstIndex(where: { $0.id == targetID }) else { return }
            entries[i] = .folder(FolderItem(id: FolderItem.newID(), name: FolderItem.defaultName,
                                            apps: [targetApp, taken.app]))
            saveOrder()
        }
    }

    @discardableResult
    func makeFolder(with appID: String) -> String? {
        guard let taken = takeApp(appID) else { return nil }
        let folder = FolderItem(id: FolderItem.newID(), name: FolderItem.defaultName, apps: [taken.app])
        entries.insert(.folder(folder), at: taken.index)
        saveOrder()
        return folder.id
    }

    func moveToFolder(_ appID: String, _ folderID: String) {
        guard folders.contains(where: { $0.id == folderID }),
              folder(containing: appID)?.id != folderID,
              let taken = takeApp(appID) else { return }
        updateFolder(folderID) { $0.apps.append(taken.app) }
        saveOrder()
    }

    func removeFromFolder(_ appID: String) {
        guard folder(containing: appID) != nil, let taken = takeApp(appID) else { return }
        entries.insert(.app(taken.app), at: taken.index)
        saveOrder()
    }

    func dissolve(_ folderID: String) {
        guard let i = entries.firstIndex(where: { $0.id == folderID }),
              case .folder(let folder) = entries[i] else { return }
        entries.replaceSubrange(i...i, with: folder.apps.map(GridEntry.app))
        if activeFolderID == folderID { activeFolderID = nil }
        saveOrder()
    }

    private func updateFolder(_ id: String, _ change: (inout FolderItem) -> Void) {
        guard let i = entries.firstIndex(where: { $0.id == id }),
              case .folder(var folder) = entries[i] else { return }
        change(&folder)
        entries[i] = .folder(folder)
    }

    private func takeApp(_ id: String) -> (app: AppItem, index: Int)? {
        for (i, entry) in entries.enumerated() {
            switch entry {
            case .app(let app) where app.id == id:
                entries.remove(at: i)
                return (app, i)
            case .folder(var folder):
                guard let j = folder.apps.firstIndex(where: { $0.id == id }) else { continue }
                let app = folder.apps.remove(at: j)
                if folder.apps.isEmpty {
                    entries.remove(at: i)
                    if activeFolderID == folder.id { activeFolderID = nil }
                    return (app, i)
                }
                entries[i] = .folder(folder)
                return (app, i + 1)
            default:
                continue
            }
        }
        return nil
    }

    func saveOrder() {
        var folders: [String: StoredFolder] = [:]
        for case .folder(let folder) in entries {
            folders[folder.id] = StoredFolder(name: folder.name, apps: folder.apps.map(\.id))
        }
        UserDefaults.standard.set(entries.map(\.id), forKey: GridSettings.orderKey)
        GridSettings.storedFolders = folders
    }

    static func arranged(_ scanned: [AppItem]) -> [GridEntry] {
        let order = UserDefaults.standard.stringArray(forKey: GridSettings.orderKey) ?? []
        let stored = GridSettings.storedFolders
        var remaining = Dictionary(scanned.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [GridEntry] = []
        func appendFolder(_ id: String) {
            guard let info = stored[id] else { return }
            let apps = info.apps.compactMap { remaining.removeValue(forKey: $0) }
            guard !apps.isEmpty else { return }
            result.append(.folder(FolderItem(id: id, name: info.name, apps: apps)))
        }
        for key in order {
            if key.hasPrefix(FolderItem.idPrefix) {
                appendFolder(key)
            } else if let app = remaining.removeValue(forKey: key) {
                result.append(.app(app))
            }
        }
        let listed = Set(order)
        for id in stored.keys.sorted() where !listed.contains(id) { appendFolder(id) }
        return result + scanned.filter { remaining[$0.id] != nil }.map(GridEntry.app)
    }

    func reload() {
        let ownID = Bundle.main.bundleIdentifier
        DispatchQueue.global(qos: .userInitiated).async {
            let scanned = GridModel.arranged(AppScanner.scan(excluding: ownID))
            DispatchQueue.main.async {
                guard !self.isDragging else { return }
                if scanned != self.entries { self.entries = scanned }
                if self.activeFolderID != nil && self.activeFolder == nil { self.activeFolderID = nil }
                self.page = min(self.page, self.pageCount - 1)
            }
        }
    }
}

struct EntryCell: View {
    let entry: GridEntry
    let iconSize: CGFloat
    let selected: Bool
    let highlighted: Bool

    var body: some View {
        VStack(spacing: 8) {
            icon
                .frame(width: iconSize, height: iconSize)
                .background(
                    RoundedRectangle(cornerRadius: iconSize * 0.24)
                        .fill(Color.white.opacity(highlighted ? 0.3 : 0))
                        .frame(width: iconSize * 1.2, height: iconSize * 1.2)
                )
                .scaleEffect(highlighted ? 1.12 : 1)
            Text(entry.name)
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

    @ViewBuilder private var icon: some View {
        switch entry {
        case .app(let app):
            Image(nsImage: IconCache.shared.icon(for: app.id))
                .resizable()
                .interpolation(.high)
        case .folder(let folder):
            FolderIcon(apps: folder.apps, size: iconSize)
        }
    }
}

struct FolderIcon: View {
    let apps: [AppItem]
    let size: CGFloat

    var body: some View {
        let gap = size * 0.05
        let mini = (size * 0.8 - gap * 2) / 3
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.22)
                .fill(Color(white: 0.3).opacity(0.85))
            RoundedRectangle(cornerRadius: size * 0.22)
                .stroke(Color.white.opacity(0.25), lineWidth: 1)
            VStack(spacing: gap) {
                ForEach(0..<3, id: \.self) { row in
                    HStack(spacing: gap) {
                        ForEach(0..<3, id: \.self) { column in
                            let i = row * 3 + column
                            if i < apps.count {
                                Image(nsImage: IconCache.shared.icon(for: apps[i].id))
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: mini, height: mini)
                            } else {
                                Color.clear.frame(width: mini, height: mini)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: size, height: size)
    }
}

enum GridSettings {
    static let columnsKey = "columns"
    static let rowsKey = "rows"
    static let folderColumnsKey = "folderColumns"
    static let folderRowsKey = "folderRows"
    static let orderKey = "order"
    static let foldersKey = "folders"
    static let defaultColumns = 12
    static let defaultRows = 7
    static let defaultFolderColumns = 6
    static let defaultFolderRows = 4
    static let columnRange = 4...20
    static let rowRange = 3...12
    static let folderColumnRange = 2...12
    static let folderRowRange = 1...8

    static func register() {
        UserDefaults.standard.register(defaults: [
            columnsKey: defaultColumns,
            rowsKey: defaultRows,
            folderColumnsKey: defaultFolderColumns,
            folderRowsKey: defaultFolderRows,
        ])
    }

    static var columns: Int { clamp(UserDefaults.standard.integer(forKey: columnsKey), columnRange) }
    static var rows: Int { clamp(UserDefaults.standard.integer(forKey: rowsKey), rowRange) }
    static var folderColumns: Int { clamp(UserDefaults.standard.integer(forKey: folderColumnsKey), folderColumnRange) }
    static var folderRows: Int { clamp(UserDefaults.standard.integer(forKey: folderRowsKey), folderRowRange) }

    static var storedFolders: [String: StoredFolder] {
        get {
            let raw = UserDefaults.standard.dictionary(forKey: foldersKey) ?? [:]
            return raw.compactMapValues { value in
                guard let info = value as? [String: Any] else { return nil }
                return StoredFolder(name: info["name"] as? String ?? FolderItem.defaultName,
                                    apps: info["apps"] as? [String] ?? [])
            }
        }
        set {
            UserDefaults.standard.set(newValue.mapValues { ["name": $0.name, "apps": $0.apps] }, forKey: foldersKey)
        }
    }

    static func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

struct StoredFolder: Codable, Equatable {
    var name: String
    var apps: [String]
}

struct SettingsFile: Codable {
    var columns: Int?
    var rows: Int?
    var folderColumns: Int?
    var folderRows: Int?
    var order: [String]?
    var folders: [String: StoredFolder]?

    private static let home = NSHomeDirectory()

    private static func shorten(_ path: String) -> String {
        path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    private static func expand(_ path: String) -> String {
        path.hasPrefix("~/") ? home + path.dropFirst(1) : path
    }

    static func write(to url: URL) throws {
        let order = (UserDefaults.standard.stringArray(forKey: GridSettings.orderKey) ?? []).map(shorten)
        let folders = GridSettings.storedFolders.mapValues { StoredFolder(name: $0.name, apps: $0.apps.map(shorten)) }
        let file = SettingsFile(
            columns: GridSettings.columns,
            rows: GridSettings.rows,
            folderColumns: GridSettings.folderColumns,
            folderRows: GridSettings.folderRows,
            order: order,
            folders: folders
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(file).write(to: url, options: .atomic)
    }

    static func read(from url: URL) throws {
        let file = try JSONDecoder().decode(SettingsFile.self, from: Data(contentsOf: url))
        let defaults = UserDefaults.standard
        let numbers: [(Int?, String, ClosedRange<Int>)] = [
            (file.columns, GridSettings.columnsKey, GridSettings.columnRange),
            (file.rows, GridSettings.rowsKey, GridSettings.rowRange),
            (file.folderColumns, GridSettings.folderColumnsKey, GridSettings.folderColumnRange),
            (file.folderRows, GridSettings.folderRowsKey, GridSettings.folderRowRange),
        ]
        for (value, key, range) in numbers {
            if let value { defaults.set(GridSettings.clamp(value, range), forKey: key) }
        }
        if let order = file.order {
            defaults.set(order.map(expand), forKey: GridSettings.orderKey)
            GridSettings.storedFolders = (file.folders ?? [:]).mapValues {
                StoredFolder(name: $0.name, apps: $0.apps.map(expand))
            }
        } else if let folders = file.folders {
            GridSettings.storedFolders = folders.mapValues { StoredFolder(name: $0.name, apps: $0.apps.map(expand)) }
        }
    }
}

struct SettingsView: View {
    @AppStorage(GridSettings.columnsKey) private var columns = GridSettings.defaultColumns
    @AppStorage(GridSettings.rowsKey) private var rows = GridSettings.defaultRows
    @AppStorage(GridSettings.folderColumnsKey) private var folderColumns = GridSettings.defaultFolderColumns
    @AppStorage(GridSettings.folderRowsKey) private var folderRows = GridSettings.defaultFolderRows
    @State private var confirmReset = false
    @State private var fileStatus = ""
    @State private var fileError: String?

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
            Divider()
            Text("フォルダの中に並べるアプリの数")
                .font(.headline)
            Stepper("横: \(folderColumns) 個", value: $folderColumns, in: GridSettings.folderColumnRange)
            Stepper("縦: \(folderRows) 個", value: $folderRows, in: GridSettings.folderRowRange)
            Text("1ページ \(folderColumns * folderRows) 個。入りきらない分はフォルダの中でページを分けます。グリッドの横と縦の数より多い分は、グリッドの数に合わせます。")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("標準に戻す(横 \(GridSettings.defaultFolderColumns)・縦 \(GridSettings.defaultFolderRows))") {
                    folderColumns = GridSettings.defaultFolderColumns
                    folderRows = GridSettings.defaultFolderRows
                }
            }
            Divider()
            Text("並び順とフォルダ")
                .font(.headline)
            Text("アイコンをドラッグすると並べ替えられます。画面の左右の端で止めると隣のページへ移ります。アイコンを別のアイコンの真ん中に重ねて少し待つと、フォルダにまとめます。右クリックのメニューからも、フォルダを作る・移す・出すことができます。")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("名前順に戻す…") { confirmReset = true }
            }
            Divider()
            Text("設定ファイル")
                .font(.headline)
            Text("横と縦の数・並び順・フォルダを JSON に書き出し、別の Mac などで読み込めます。")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(fileStatus)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("書き出す…") { exportFile() }
                Button("読み込む…") { importFile() }
            }
        }
        .padding(20)
        .alert("設定ファイルを扱えませんでした", isPresented: Binding(
            get: { fileError != nil },
            set: { if !$0 { fileError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(fileError ?? "")
        }
        .alert("並び順を名前順に戻しますか?", isPresented: $confirmReset) {
            Button("名前順に戻す", role: .destructive) {
                UserDefaults.standard.removeObject(forKey: GridSettings.orderKey)
                UserDefaults.standard.removeObject(forKey: GridSettings.foldersKey)
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("ドラッグで変えた並び順と、作ったフォルダは失われます。フォルダの中のアプリは一覧に戻ります。")
        }
        .frame(width: 380)
    }

    private func exportFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "AppGrid.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SettingsFile.write(to: url)
            fileStatus = "書き出しました: \(url.lastPathComponent)"
        } catch {
            fileError = error.localizedDescription
        }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SettingsFile.read(from: url)
            fileStatus = "読み込みました: \(url.lastPathComponent)"
        } catch {
            fileError = "JSON の形式が正しくありません。(\(error.localizedDescription))"
        }
    }
}

enum DragAction: Equatable {
    case move(Int)
    case merge(String)

    var delay: Duration {
        switch self {
        case .move: .milliseconds(100)
        case .merge: .milliseconds(400)
        }
    }
}

struct GridView: View {
    enum Field { case search, folderName }

    @ObservedObject var model: GridModel
    let onLaunch: (AppItem) -> Void
    let onDismiss: () -> Void
    let onSettings: () -> Void
    @FocusState private var focus: Field?
    @State private var dragID: String?
    @State private var dragPoint = CGPoint.zero
    @State private var dragOut = false
    @State private var edgeDirection = 0
    @State private var edgeTask: Task<Void, Never>?
    @State private var pending: DragAction?
    @State private var pendingTask: Task<Void, Never>?
    @State private var mergeTargetID: String?

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let gridHeight = max(geo.size.height - 200, 100)
            let margin = width * 0.05
            let cellWidth = (width - margin * 2) / CGFloat(model.columns)
            let cellHeight = gridHeight / CGFloat(model.rows)
            let metrics = GridMetrics(
                width: width,
                margin: margin,
                cellWidth: cellWidth,
                cellHeight: cellHeight,
                iconSize: min(cellWidth * 0.55, cellHeight * 0.6, 128),
                columns: model.columns,
                perPage: model.perPage
            )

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

                    grid(metrics, height: gridHeight)

                    pageDots(count: model.pageCount, current: model.page) { model.page = $0 }
                        .frame(height: 60)
                    Spacer(minLength: 0)
                }

                if let folder = model.activeFolder {
                    folderOverlay(folder, base: metrics)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: model.activeFolderID)
        }
        .onAppear { focus = .search }
        .onChange(of: model.showCount) { _, _ in focus = .search }
        .onChange(of: model.activeFolderID) { _, id in
            let next: Field? = id == nil ? .search : model.renameOnOpen ? .folderName : nil
            model.renameOnOpen = false
            DispatchQueue.main.async { focus = next }
        }
        .onChange(of: focus) { _, field in model.renamingFolder = field == .folderName }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.white.opacity(0.7))
            TextField("検索", text: $model.query)
                .textFieldStyle(.plain)
                .foregroundColor(.white)
                .focused($focus, equals: .search)
        }
        .font(.system(size: 14))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(width: 240)
        .background(Capsule().fill(Color.white.opacity(0.15)))
        .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 1))
    }

    private func cell<G: Gesture>(_ entry: GridEntry, index: Int, selected: Bool,
                                  metrics m: GridMetrics, page: Int, gesture: G) -> some View {
        let dragging = entry.id == dragID
        return EntryCell(entry: entry, iconSize: m.iconSize, selected: selected && !dragging,
                         highlighted: entry.id == mergeTargetID)
            .frame(width: m.cellWidth, height: m.cellHeight)
            .onTapGesture { activate(entry) }
            .gesture(gesture)
            .contextMenu { menu(for: entry) }
            .help(entry.name)
            .scaleEffect(dragging ? 1.12 : 1)
            .opacity(dragging ? (dragOut ? 0.6 : 0.85) : 1)
            .position(dragging
                ? CGPoint(x: dragPoint.x + CGFloat(page) * m.width, y: dragPoint.y)
                : m.center(of: index))
            .zIndex(dragging ? 1 : 0)
    }

    private func activate(_ entry: GridEntry) {
        switch entry {
        case .app(let app): onLaunch(app)
        case .folder(let folder): model.openFolder(folder.id)
        }
    }

    @ViewBuilder
    private func menu(for entry: GridEntry) -> some View {
        switch entry {
        case .app(let app):
            let current = model.folder(containing: app.id)
            let targets = model.folders.filter { $0.id != current?.id }
            Button("新しいフォルダに入れる") {
                if let id = model.makeFolder(with: app.id) { model.openFolder(id, rename: true) }
            }
            if !targets.isEmpty {
                Menu("フォルダへ移動") {
                    ForEach(targets) { folder in
                        Button(folder.name) { model.moveToFolder(app.id, folder.id) }
                    }
                }
            }
            if current != nil {
                Button("フォルダから出す") { model.removeFromFolder(app.id) }
            }
        case .folder(let folder):
            Button("開く") { model.openFolder(folder.id) }
            Button("名前を変更") { model.openFolder(folder.id, rename: true) }
            Divider()
            Button("フォルダを解除") { model.dissolve(folder.id) }
        }
    }

    private func grid(_ m: GridMetrics, height: CGFloat) -> some View {
        let list = model.filtered
        return ZStack(alignment: .topLeading) {
            ForEach(Array(list.enumerated()), id: \.element.id) { index, entry in
                cell(entry, index: index, selected: model.selection == index,
                     metrics: m, page: model.page, gesture: mainDrag(entry, metrics: m))
            }
        }
        .frame(width: m.width * CGFloat(model.pageCount), height: height, alignment: .topLeading)
        .offset(x: -CGFloat(model.page) * m.width)
        .frame(width: m.width, height: height, alignment: .leading)
        .clipped()
        .coordinateSpace(name: "grid")
        .animation(.easeOut(duration: 0.25), value: model.page)
    }

    private func folderOverlay(_ folder: FolderItem, base m: GridMetrics) -> some View {
        let pad: CGFloat = 40
        let fm = GridMetrics(
            width: CGFloat(model.folderColumns) * m.cellWidth + pad * 2,
            margin: pad,
            cellWidth: m.cellWidth,
            cellHeight: m.cellHeight,
            iconSize: m.iconSize,
            columns: model.folderColumns,
            perPage: model.folderPerPage
        )
        let height = CGFloat(model.folderRows) * m.cellHeight
        let shape = RoundedRectangle(cornerRadius: 28)
        return ZStack {
            Color.black.opacity(0.35)
                .contentShape(Rectangle())
                .onTapGesture { model.closeFolder() }

            VStack(spacing: 0) {
                TextField("フォルダ名", text: Binding(
                    get: { model.folders.first { $0.id == folder.id }?.name ?? folder.name },
                    set: { name in
                        guard model.activeFolderID == folder.id else { return }
                        model.rename(folder.id, name)
                    }
                ))
                .textFieldStyle(.plain)
                .font(.system(size: 22, weight: .semibold))
                .multilineTextAlignment(.center)
                .foregroundColor(.white)
                .focused($focus, equals: .folderName)
                .onSubmit { focus = nil }
                .frame(width: min(fm.width - pad * 2, 400))
                .padding(.top, 24)
                .padding(.bottom, 12)

                folderGrid(folder, fm, height: height)

                pageDots(count: model.folderPageCount, current: model.folderPage) { model.folderPage = $0 }
                    .frame(height: 40)
            }
            .background(
                shape.fill(Color(white: 0.12).opacity(0.88))
                    .onTapGesture { focus = nil }
            )
            .overlay(shape.stroke(Color.white.opacity(0.15), lineWidth: 1).allowsHitTesting(false))
        }
    }

    private func folderGrid(_ folder: FolderItem, _ fm: GridMetrics, height: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(folder.apps.enumerated()), id: \.element.id) { index, app in
                let visible = index / fm.perPage == model.folderPage || app.id == dragID
                cell(.app(app), index: index, selected: model.folderSelection == index,
                     metrics: fm, page: model.folderPage, gesture: folderDrag(app, metrics: fm, height: height))
                    .opacity(visible ? 1 : 0)
                    .allowsHitTesting(visible)
            }
        }
        .frame(width: fm.width * CGFloat(model.folderPageCount), height: height, alignment: .topLeading)
        .offset(x: -CGFloat(model.folderPage) * fm.width)
        .frame(width: fm.width, height: height, alignment: .leading)
        .coordinateSpace(name: "folder")
        .animation(.easeOut(duration: 0.25), value: model.folderPage)
    }

    private func beginDrag(_ id: String) {
        guard dragID == nil else { return }
        dragID = id
        model.isDragging = true
        model.selection = nil
        model.folderSelection = nil
    }

    private func mainDrag(_ entry: GridEntry, metrics m: GridMetrics) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named("grid"))
            .onChanged { value in
                guard model.query.isEmpty else { return }
                beginDrag(entry.id)
                dragPoint = value.location
                updateMainDrag(m)
            }
            .onEnded { _ in endMainDrag() }
    }

    private func updateMainDrag(_ m: GridMetrics) {
        guard let id = dragID, let from = model.entries.firstIndex(where: { $0.id == id }) else { return }
        let count = model.entries.count
        let slot = m.slot(at: dragPoint, page: model.page)
        let target = min(slot, count - 1)
        var action: DragAction?
        if target != from {
            let center = m.center(of: slot)
            let near = abs(dragPoint.x + CGFloat(model.page) * m.width - center.x) < m.cellWidth * 0.32
                && abs(dragPoint.y - center.y) < m.cellHeight * 0.32
            if near, slot < count, case .app = model.entries[from] {
                action = .merge(model.entries[slot].id)
            } else {
                action = .move(target)
            }
        }
        schedule(action, for: id)

        let edge = m.margin * 0.8
        let direction = dragPoint.x < edge ? -1 : dragPoint.x > m.width - edge ? 1 : 0
        updateEdge(direction) {
            model.turnPage(by: $0)
            updateMainDrag(m)
        }
    }

    private func schedule(_ action: DragAction?, for id: String) {
        guard action != pending else { return }
        pending = action
        pendingTask?.cancel()
        pendingTask = nil
        if mergeTargetID != nil {
            withAnimation(.easeOut(duration: 0.15)) { mergeTargetID = nil }
        }
        guard let action else { return }
        pendingTask = Task { @MainActor in
            try? await Task.sleep(for: action.delay)
            guard !Task.isCancelled, dragID == id else { return }
            switch action {
            case .move(let target):
                withAnimation(.easeInOut(duration: 0.2)) { model.move(id, to: target) }
                pending = nil
            case .merge(let target):
                withAnimation(.easeOut(duration: 0.15)) { mergeTargetID = target }
            }
        }
    }

    private func endMainDrag() {
        guard let id = dragID else { return }
        let mergeTarget = mergeTargetID
        let pendingAction = pending
        finishDrag()
        withAnimation(.easeOut(duration: 0.2)) {
            if let mergeTarget {
                model.merge(id, into: mergeTarget)
            } else if case .move(let target) = pendingAction {
                model.move(id, to: target)
            } else if case .merge(let targetID) = pendingAction,
                      let target = model.entries.firstIndex(where: { $0.id == targetID }) {
                model.move(id, to: target)
            }
        }
        model.saveOrder()
    }

    private func folderDrag(_ app: AppItem, metrics fm: GridMetrics, height: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named("folder"))
            .onChanged { value in
                beginDrag(app.id)
                dragPoint = value.location
                updateFolderDrag(fm, height: height)
            }
            .onEnded { _ in endFolderDrag() }
    }

    private func updateFolderDrag(_ fm: GridMetrics, height: CGFloat) {
        guard let id = dragID, let folder = model.activeFolder else { return }
        let out = dragPoint.x < 0 || dragPoint.x > fm.width || dragPoint.y < -70 || dragPoint.y > height + 50
        if out != dragOut {
            withAnimation(.easeOut(duration: 0.15)) { dragOut = out }
        }
        if out {
            updateEdge(0) { _ in }
            return
        }
        let target = fm.index(at: dragPoint, page: model.folderPage, count: folder.apps.count)
        if folder.apps.firstIndex(where: { $0.id == id }) != target {
            withAnimation(.easeInOut(duration: 0.2)) { model.moveInFolder(id, to: target) }
        }
        let edge = fm.margin * 0.8
        let direction = dragPoint.x < edge ? -1 : dragPoint.x > fm.width - edge ? 1 : 0
        updateEdge(direction) {
            model.turnPage(by: $0)
            updateFolderDrag(fm, height: height)
        }
    }

    private func endFolderDrag() {
        guard let id = dragID else { return }
        let out = dragOut
        finishDrag()
        if out {
            withAnimation(.easeOut(duration: 0.2)) {
                model.removeFromFolder(id)
                model.closeFolder()
            }
        }
        model.saveOrder()
    }

    private func updateEdge(_ direction: Int, turn: @escaping (Int) -> Void) {
        guard direction != edgeDirection else { return }
        edgeDirection = direction
        edgeTask?.cancel()
        edgeTask = nil
        guard direction != 0 else { return }
        edgeTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled, dragID != nil else { return }
                turn(direction)
            }
        }
    }

    private func finishDrag() {
        edgeTask?.cancel()
        edgeTask = nil
        edgeDirection = 0
        pendingTask?.cancel()
        pendingTask = nil
        pending = nil
        withAnimation(.easeOut(duration: 0.2)) {
            dragID = nil
            mergeTargetID = nil
            dragOut = false
        }
        model.isDragging = false
    }

    private func pageDots(count: Int, current: Int, select: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 10) {
            if count > 1 {
                ForEach(0..<count, id: \.self) { p in
                    Circle()
                        .fill(Color.white.opacity(p == current ? 0.9 : 0.35))
                        .frame(width: 8, height: 8)
                        .padding(4)
                        .contentShape(Rectangle())
                        .onTapGesture { select(p) }
                }
            }
        }
    }
}

struct GridMetrics {
    let width: CGFloat
    let margin: CGFloat
    let cellWidth: CGFloat
    let cellHeight: CGFloat
    let iconSize: CGFloat
    let columns: Int
    let perPage: Int

    func center(of index: Int) -> CGPoint {
        let page = index / perPage
        let slot = index % perPage
        return CGPoint(
            x: CGFloat(page) * width + margin + (CGFloat(slot % columns) + 0.5) * cellWidth,
            y: (CGFloat(slot / columns) + 0.5) * cellHeight
        )
    }

    func slot(at point: CGPoint, page: Int) -> Int {
        let rows = perPage / columns
        let column = min(max(Int((point.x - margin) / cellWidth), 0), columns - 1)
        let row = min(max(Int(point.y / cellHeight), 0), rows - 1)
        return page * perPage + row * columns + column
    }

    func index(at point: CGPoint, page: Int, count: Int) -> Int {
        min(slot(at: point, page: page), count - 1)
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
        model.folderColumns = min(GridSettings.folderColumns, model.columns)
        model.folderRows = min(GridSettings.folderRows, model.rows)
        model.closeFolder()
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
        if model.renamingFolder {
            guard [36, 76, 53].contains(event.keyCode) else { return event }
            window.makeFirstResponder(nil)
            model.renamingFolder = false
            return nil
        }
        switch event.keyCode {
        case 53:
            if model.activeFolderID != nil {
                model.closeFolder()
            } else if model.query.isEmpty {
                dismiss()
            } else {
                model.query = ""
            }
            return nil
        case 36, 76:
            activateSelection()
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

    private func activateSelection() {
        if let folder = model.activeFolder {
            if let s = model.folderSelection, s < folder.apps.count { launch(folder.apps[s]) }
            return
        }
        let list = model.filtered
        guard let s = model.selection, s < list.count else { return }
        switch list[s] {
        case .app(let app): launch(app)
        case .folder(let folder): model.openFolder(folder.id)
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
