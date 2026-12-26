import AppKit
import Combine
import Foundation

@MainActor
final class Store: ObservableObject {
    static let shared = Store()

    // MARK: Locations

    nonisolated static var root: URL {
        if let directory = ProcessInfo.processInfo.environment["TROVE_TEST_DATA_DIR"] {
            return URL(fileURLWithPath: directory, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Trove", isDirectory: true)
    }

    nonisolated static var itemsDirectory: URL {
        root.appendingPathComponent("Items", isDirectory: true)
    }

    nonisolated private static var manifestURL: URL {
        root.appendingPathComponent("library.json")
    }

    // MARK: State

    @Published private(set) var items: [ClipItem] = [] {
        didSet { lastQuery = nil }
    }
    @Published private(set) var pinboards: [Pinboard] = []
    @Published var lastCopiedID: UUID?
    @Published private(set) var isReadOnly = false
    @Published private(set) var notice: String?

    private static var backupURL: URL { root.appendingPathComponent("library-backup.json") }
    private var backupIsCurrent = false
    private var saveFailed = false
    private var needsCleanup = false
    private var pendingHistoryLimit: Int?
    private var historyLimitObserver: AnyCancellable?

    private var saveWorkItem: DispatchWorkItem?

    private enum ManifestError: Error { case unsupportedVersion }

    private struct Manifest: Codable {
        let version: Int
        var pinboards: [Pinboard]
        var items: [ClipItem]

        init(pinboards: [Pinboard], items: [ClipItem]) {
            version = 1
            self.pinboards = pinboards
            self.items = items
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            version = try fields.decode(Int.self, forKey: .version)
            guard version == 1 else { throw ManifestError.unsupportedVersion }
            pinboards = try fields.decode([Pinboard].self, forKey: .pinboards)
            items = try fields.decode([ClipItem].self, forKey: .items)
        }
    }

    // MARK: Init

    private init() {
        try? FileManager.default.createDirectory(at: Store.itemsDirectory, withIntermediateDirectories: true)
        load()
        historyLimitObserver = Preferences.shared.$historyLimit.dropFirst().removeDuplicates().sink { [weak self] limit in
            self?.applyHistoryLimit(limit)
        }
        applyHistoryLimit()
    }

    // MARK: Persistence

    private static func decode(_ data: Data) throws -> Manifest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Manifest.self, from: data)
    }

    private func load() {
        let fm = FileManager.default
        isReadOnly = false
        notice = nil
        let primaryExists = fm.fileExists(atPath: Self.manifestURL.path)
        let backupExists = fm.fileExists(atPath: Self.backupURL.path)
        guard primaryExists || backupExists else {
            let directories = (try? fm.contentsOfDirectory(at: Self.itemsDirectory, includingPropertiesForKeys: nil)) ?? []
            if directories.contains(where: { UUID(uuidString: $0.lastPathComponent) != nil }) {
                isReadOnly = true
                notice = "资料库清单缺失，现有内容文件已保留。请恢复清单后重新读取。"
            }
            return
        }
        let original = primaryExists ? try? Data(contentsOf: Self.manifestURL, options: .mappedIfSafe) : nil
        let backup: Manifest?
        do {
            if backupExists {
                let data = try Data(contentsOf: Self.backupURL, options: .mappedIfSafe)
                let manifest = try Self.decode(data)
                // A successful save writes identical bytes. Decode and index that snapshot once.
                if let original, original == data {
                    items = manifest.items
                    pinboards = manifest.pinboards
                    cleanupUnreferenced(keeping: Set(items.lazy.map(\.id)))
                    return
                }
                backup = manifest
            } else {
                backup = nil
            }
        } catch ManifestError.unsupportedVersion {
            isReadOnly = true
            notice = "备份资料库版本不受支持，请使用兼容版本的 ClipDock 打开。原文件已保留。"
            return
        } catch {
            backup = nil
        }
        // An unreadable primary must not be replaced, even if a backup exists.
        if primaryExists && original == nil {
            isReadOnly = true
            notice = "无法读取资料库，已暂停写入。请检查访问权限后重新读取。"
            return
        }
        do {
            if let original {
                let manifest = try Self.decode(original)
                items = manifest.items
                pinboards = manifest.pinboards
                if !backupExists || backup != nil {
                    let referenced = Set(items.map(\.id)).union(backup?.items.map(\.id) ?? [])
                    cleanupUnreferenced(keeping: referenced)
                }
                return
            }
        } catch ManifestError.unsupportedVersion {
            isReadOnly = true
            notice = "资料库版本不受支持，请使用兼容版本的 ClipDock 打开。原文件已保留。"
            return
        } catch {
            // Preserve the corrupt bytes below before restoring a verified backup.
        }
        do {
            guard let backup else { throw CocoaError(.fileReadCorruptFile) }
            if let original {
                let preserved = Self.root.appendingPathComponent("library-corrupt-\(UUID().uuidString).json")
                try original.write(to: preserved, options: .atomic)
            }
            items = backup.items
            pinboards = backup.pinboards
            notice = "已从备份恢复资料库，原有文件已保留以便进一步恢复。"
        } catch {
            isReadOnly = true
            notice = "资料库无法读取，原有文件已保留。请从备份恢复后重新读取。"
        }
    }

    func reload() {
        guard isReadOnly else { return }
        saveWorkItem?.cancel()
        load()
        applyHistoryLimit()
    }

    func dismissNotice() { if !isReadOnly { notice = nil } }

    @discardableResult
    func save(immediately: Bool = false) -> Bool {
        guard !isReadOnly else { return false }
        if let limit = pendingHistoryLimit {
            let previousCount = items.count
            pendingHistoryLimit = nil
            guard applyHistoryLimit(limit) else { return false }
            if items.count != previousCount { return true }
        }
        saveWorkItem?.cancel()
        if immediately { return writeManifest() }
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.writeManifest() }
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        return true
    }

    @discardableResult
    private func writeManifest() -> Bool {
        guard !isReadOnly else { return false }
        backupIsCurrent = false
        let manifest = Manifest(pinboards: pinboards, items: items)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(manifest)
            try FileManager.default.createDirectory(at: Store.root, withIntermediateDirectories: true)
            try data.write(to: Store.manifestURL, options: .atomic)
            if saveFailed { notice = nil; saveFailed = false }
            do {
                try data.write(to: Self.backupURL, options: .atomic)
                backupIsCurrent = true
            } catch {
                saveFailed = true
                needsCleanup = true
                notice = "资料库已保存，但备份更新失败，磁盘清理暂未完成。请检查空间和访问权限。"
            }
            if backupIsCurrent && needsCleanup { needsCleanup = false; cleanupUnreferenced() }
            return true
        } catch {
            saveFailed = true
            notice = "资料库未能保存，请检查磁盘空间和访问权限后重试。"
            NSLog("Trove: library save failed — \(error.localizedDescription)")
            return false
        }
    }

    // MARK: Item payload storage

    /// Persists raw pasteboard flavours next to the manifest.
    func storePayloads(for id: UUID, captured: [(type: String, data: Data, index: Int)]) -> [PayloadFile] {
        guard !isReadOnly else { return [] }
        let dir = Store.itemsDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var files: [PayloadFile] = []
        for (index, entry) in captured.enumerated() {
            let name = String(format: "%02d-%@.bin", index, Store.sanitize(entry.type))
            let url = dir.appendingPathComponent(name)
            do {
                try entry.data.write(to: url, options: .atomic)
                files.append(PayloadFile(type: entry.type,
                                         filename: "\(id.uuidString)/\(name)",
                                         itemIndex: entry.index))
            } catch {
                continue
            }
        }
        return files
    }

    func storeImage(for id: UUID, data: Data, fileExtension: String = "png") -> String? {
        guard !isReadOnly else { return nil }
        let dir = Store.itemsDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "preview.\(fileExtension)"
        let url = dir.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
            return "\(id.uuidString)/\(name)"
        } catch {
            return nil
        }
    }

    func payloadData(for item: ClipItem) -> [(type: String, data: Data, index: Int)] {
        item.payloads.compactMap { payload in
            let url = Store.itemsDirectory.appendingPathComponent(payload.filename)
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            return (payload.type, data, payload.itemIndex ?? 0)
        }
    }

    private static func sanitize(_ type: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        return String(type.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
    }

    // MARK: Mutations

    /// Inserts a capture, or promotes an identical existing entry.
    /// Returns the identifier actually present in the library plus whether the
    /// capture was new — callers must use this id for follow-up work (OCR,
    /// link previews) because deduplication can discard the incoming id.
    @discardableResult
    func insert(_ item: ClipItem, prepareNew: (inout ClipItem) -> Void = { _ in }) -> (id: UUID, inserted: Bool) {
        guard !isReadOnly else { return (item.id, false) }
        if let existing = items.first(where: { $0.checksum == item.checksum && $0.pinboardID == nil }) {
            if item.id != existing.id {
                try? FileManager.default.removeItem(at: Self.itemsDirectory.appendingPathComponent(item.id.uuidString))
            }
            moveToTop(existing.id)
            return (existing.id, false)
        }
        var newItem = item
        prepareNew(&newItem)
        items.insert(newItem, at: 0)
        if !saveWithHistoryLimit() { save() }
        return (item.id, true)
    }

    func moveToTop(_ id: UUID) {
        guard !isReadOnly, let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items.remove(at: index)
        item.createdAt = Date()
        items.insert(item, at: 0)
        save()
    }

    func update(_ item: ClipItem) {
        guard !isReadOnly, let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index] = item
        save()
    }

    @discardableResult
    func updateText(_ id: UUID, text: String) -> Bool {
        guard !isReadOnly, let index = items.firstIndex(where: { $0.id == id }), items[index].kind == .text else { return false }
        let previous = items[index]
        var item = previous
        let data = Data(text.utf8)
        let name = "\(id.uuidString)/edited-\(UUID().uuidString).txt"
        do {
            try FileManager.default.createDirectory(at: Store.itemsDirectory.appendingPathComponent(id.uuidString), withIntermediateDirectories: true)
            try data.write(to: Store.itemsDirectory.appendingPathComponent(name), options: .atomic)
        }
        catch { return false }
        // ponytail: keep earlier payload versions inside this item's directory; compact if editing volume grows.
        item.payloads = [PayloadFile(type: NSPasteboard.PasteboardType.string.rawValue, filename: name, itemIndex: 0)]
        item.text = text
        item.title = ClipboardMonitor.title(for: text)
        item.searchText = text
        item.checksum = ClipboardMonitor.checksum([(NSPasteboard.PasteboardType.string.rawValue, data, 0)])
        items[index] = item
        if writeManifest() {
            saveWorkItem?.cancel()
            return true
        }
        items[index] = previous
        return false
    }

    @discardableResult
    func delete(ids: Set<UUID>) -> Bool { removeItems(ids) }

    @discardableResult
    private func removeItems(_ ids: Set<UUID>) -> Bool {
        guard !isReadOnly else { return false }
        let previous = items
        var removal = ids
        if let limit = pendingHistoryLimit, limit > 0 {
            let ordinary = previous.filter { !ids.contains($0.id) && !$0.pinned && $0.pinboardID == nil }
            removal.formUnion(ordinary.dropFirst(limit).map(\.id))
        }
        let removed = previous.filter { removal.contains($0.id) }
        items.removeAll { removal.contains($0.id) }
        saveWorkItem?.cancel()
        guard writeManifest() else { items = previous; return false }
        pendingHistoryLimit = nil
        // A stale backup may still reference these files; keep them until it is refreshed.
        if backupIsCurrent {
            for item in removed {
                let directory = Self.itemsDirectory.appendingPathComponent(item.id.uuidString)
                guard FileManager.default.fileExists(atPath: directory.path) else { continue }
                do { try FileManager.default.removeItem(at: directory) }
                catch { needsCleanup = true; notice = "历史记录已更新，但部分内容文件未能清理，请检查资料库访问权限。" }
            }
        }
        return true
    }

    func togglePin(_ id: UUID) {
        guard !isReadOnly, let index = items.firstIndex(where: { $0.id == id }) else { return }
        let previous = items
        items[index].pinned.toggle()
        if !items[index].pinned {
            // unpinning removes it from any pinboard
            items[index].pinboardID = nil
        }
        if !saveWithHistoryLimit() { items = previous }
    }

    func setPinboard(_ id: UUID, to pinboardID: UUID?) {
        guard !isReadOnly, let index = items.firstIndex(where: { $0.id == id }) else { return }
        guard pinboardID == nil || pinboards.contains(where: { $0.id == pinboardID }) else { return }
        let previous = items
        items[index].pinboardID = pinboardID
        items[index].pinned = pinboardID != nil
        if let pinboardID {
            let nextOrder = (items.filter { $0.pinboardID == pinboardID }.map(\.displayOrder).max() ?? 0) + 1
            items[index].displayOrder = nextOrder
            if let pIndex = pinboards.firstIndex(where: { $0.id == pinboardID }), pinboards[pIndex].name.isEmpty {
                pinboards[pIndex].name = "Pinboard"
            }
        }
        if !saveWithHistoryLimit() { items = previous }
    }

    func reorder(_ id: UUID, relativeTo target: UUID, after: Bool = false) {
        guard !isReadOnly, id != target,
              let source = items.first(where: { $0.id == id }),
              let board = source.pinboardID,
              items.first(where: { $0.id == target })?.pinboardID == board else { return }
        var ordered = items(in: board, query: "", kind: nil, bundleID: nil, since: nil).map(\.id)
        ordered.removeAll { $0 == id }
        guard let targetIndex = ordered.firstIndex(of: target) else { return }
        ordered.insert(id, at: targetIndex + (after ? 1 : 0))
        for (order, itemID) in ordered.enumerated() {
            if let index = items.firstIndex(where: { $0.id == itemID }) { items[index].displayOrder = order }
        }
        save()
    }

    @discardableResult
    func eraseHistory(keepingPinned: Bool = true) -> Bool {
        let removed = items.filter { !keepingPinned || (!$0.pinned && $0.pinboardID == nil) }
        let success = removeItems(Set(removed.map(\.id)))
        if success { cleanupUnreferenced() }
        return success
    }

    private func saveWithHistoryLimit() -> Bool {
        let before = items.count
        guard applyHistoryLimit() else { return false }
        // Eviction already committed this change. Keep delayed retries for stale backups and pending file cleanup.
        if items.count != before && backupIsCurrent && !needsCleanup { return true }
        return save()
    }

    @discardableResult
    func applyHistoryLimit(_ requested: Int? = nil) -> Bool {
        guard !isReadOnly else { return false }
        let limit = requested ?? Preferences.shared.historyLimit
        pendingHistoryLimit = nil
        guard limit > 0 else { return true }
        let loose = items.filter { $0.pinboardID == nil && !$0.pinned }
        guard loose.count > limit else { return true }
        let success = removeItems(Set(loose.dropFirst(limit).map(\.id)))
        if !success { pendingHistoryLimit = limit }
        return success
    }

    /// Only UUID directories unreferenced by both valid manifests are disposable.
    private func cleanupUnreferenced() {
        guard !isReadOnly,
              let data = try? Data(contentsOf: Self.manifestURL, options: .mappedIfSafe),
              let primary = try? Self.decode(data) else { return }
        var referenced = Set(primary.items.lazy.map(\.id))
        referenced.formUnion(items.lazy.map(\.id))
        if FileManager.default.fileExists(atPath: Self.backupURL.path) {
            guard let bytes = try? Data(contentsOf: Self.backupURL, options: .mappedIfSafe) else { return }
            if bytes != data {
                guard let backup = try? Self.decode(bytes) else { return }
                referenced.formUnion(backup.items.lazy.map(\.id))
            }
        }
        cleanupUnreferenced(keeping: referenced)
    }

    private func cleanupUnreferenced(keeping referenced: Set<UUID>) {
        guard let rootFiles = try? FileManager.default.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil) else { return }
        if rootFiles.contains(where: { $0.lastPathComponent.hasPrefix("library-corrupt-") }) {
            if notice == nil { notice = "资料库中有恢复保留文件，已暂缓自动清理。可打开资料库位置检查。" }
            return
        }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let directories = try? FileManager.default.contentsOfDirectory(at: Self.itemsDirectory, includingPropertiesForKeys: Array(keys)) else { return }
        for directory in directories {
            guard let id = UUID(uuidString: directory.lastPathComponent), !referenced.contains(id),
                  let values = try? directory.resourceValues(forKeys: keys), values.isDirectory == true, values.isSymbolicLink != true else { continue }
            do { try FileManager.default.removeItem(at: directory) }
            catch { needsCleanup = true; notice = "部分历史内容文件未能清理，请检查资料库访问权限。" }
        }
    }

    // MARK: Pinboards

    @discardableResult
    func createPinboard(name: String, colorHex: String) -> Pinboard {
        let board = Pinboard(name: name, colorHex: colorHex, createdAt: Date())
        guard !isReadOnly else { return board }
        pinboards.append(board)
        save()
        return board
    }

    /// Creates the board and optionally moves the initiating card in the same manifest commit.
    func createPinboard(name: String, colorHex: String, containing itemID: UUID?) -> Pinboard? {
        guard !isReadOnly else { return nil }
        let index = itemID.flatMap { id in items.firstIndex { $0.id == id } }
        guard itemID == nil || index != nil else { return nil }

        let board = Pinboard(name: name, colorHex: colorHex, createdAt: Date())
        let previousItems = items
        let previousLimit = pendingHistoryLimit
        pinboards.append(board)
        if let index {
            items[index].pinboardID = board.id
            items[index].pinned = true
            items[index].displayOrder = 0
        }
        guard save(immediately: true) else {
            items = previousItems
            pinboards.removeLast()
            pendingHistoryLimit = previousLimit
            return nil
        }
        return board
    }

    func renamePinboard(_ id: UUID, name: String) {
        guard !isReadOnly, let index = pinboards.firstIndex(where: { $0.id == id }) else { return }
        pinboards[index].name = name
        save()
    }

    func recolorPinboard(_ id: UUID, colorHex: String) {
        guard !isReadOnly, let index = pinboards.firstIndex(where: { $0.id == id }) else { return }
        pinboards[index].colorHex = colorHex
        save()
    }

    func deletePinboard(_ id: UUID) {
        guard !isReadOnly, pinboards.contains(where: { $0.id == id }) else { return }
        let previousItems = items
        let previousBoards = pinboards
        pinboards.removeAll { $0.id == id }
        for index in items.indices where items[index].pinboardID == id {
            items[index].pinboardID = nil
            items[index].pinned = false
        }
        if !saveWithHistoryLimit() {
            items = previousItems
            pinboards = previousBoards
        }
    }

    func pinboard(_ id: UUID?) -> Pinboard? {
        guard let id else { return nil }
        return pinboards.first { $0.id == id }
    }

    // MARK: Queries

    private struct Query: Equatable {
        let board: UUID?
        let text: String
        let kind: ItemKind?
        let source: String?
        let since: Date?
        let oldestFirst: Bool

        var needle: String { text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

        func narrows(_ previous: Query, to needle: String) -> Bool {
            guard board == previous.board, kind == previous.kind, source == previous.source,
                  since == previous.since, oldestFirst == previous.oldestFirst else { return false }
            let prefix = previous.needle
            return !prefix.isEmpty && needle.hasPrefix(prefix)
        }
    }

    // One projection for the current list, invalidated on every mutation including rollback.
    private var lastQuery: (key: Query, positions: [Int])?

    /// Items for a destination. `nil` destination == clipboard history.
    func items(in board: UUID?, query: String, kind: ItemKind?, bundleID: String?, since: Date?,
               oldestFirst: Bool = false) -> [ClipItem] {
        let key = Query(board: board, text: query, kind: kind, source: bundleID,
                        since: since, oldestFirst: oldestFirst)
        let records = items
        if let lastQuery, lastQuery.key == key {
            return lastQuery.positions.map { records[$0] }
        }
        let needle = key.needle
        let tokens = needle.split(separator: " ").map(String.init)
        func matches(_ item: ClipItem) -> Bool {
            guard !tokens.isEmpty else { return true }
            let haystack = (item.title + " " + item.searchText).lowercased()
            return tokens.allSatisfy { haystack.contains($0) }
        }
        // Extending the normalized query can only remove matches. Keep the previous sort order.
        if let previous = lastQuery?.key, key.narrows(previous, to: needle) {
            var positions = lastQuery?.positions ?? []
            lastQuery = nil
            positions.removeAll { !matches(records[$0]) }
            lastQuery = (key, positions)
            return positions.map { records[$0] }
        }
        lastQuery = nil
        var positions = records.indices.filter { index in
            let item = records[index]
            guard item.pinboardID == board else { return false }
            if let kind, item.kind != kind { return false }
            if let bundleID, item.sourceBundleID != bundleID { return false }
            if let since, item.createdAt < since { return false }
            return matches(item)
        }
        if board != nil {
            positions.sort { records[$0].displayOrder < records[$1].displayOrder }
        } else {
            positions.sort { records[$0].createdAt > records[$1].createdAt }
        }
        if oldestFirst { positions.reverse() }
        lastQuery = (key, positions)
        return positions.map { records[$0] }
    }

    var totalCount: Int { items.count }

    func count(in board: UUID?) -> Int {
        items.reduce(0) { $0 + ((board == nil ? $1.pinboardID == nil : $1.pinboardID == board) ? 1 : 0) }
    }

    /// Distinct source applications present in the library, for the filter menu.
    var knownApplications: [(bundleID: String, name: String)] {
        var seen: [String: String] = [:]
        for item in items {
            guard let bundleID = item.sourceBundleID else { continue }
            seen[bundleID] = item.sourceName ?? bundleID
        }
        return seen.map { ($0.key, $0.value) }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
