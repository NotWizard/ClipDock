// Compiled only by benchmark.sh, outside the shipping application.
import AppKit
import QuartzCore

@MainActor
private final class Benchmark: NSObject, NSApplicationDelegate {
    private struct Fixture: Encodable {
        let version = 1
        let pinboards: [Pinboard] = []
        let items: [ClipItem]
    }

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("ClipDock-bench-\(UUID())")
    private let scenario = CommandLine.arguments[2]
    private var model: MainViewModel { TroveApp.shared.mainModel }
    private var windows: TroveWindows { .shared }
    private var store: Store { .shared }
    private var lastTick = 0.0
    private var longestGap = 0.0
    private var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setenv("TROVE_TEST_DATA_DIR", root.path, 1)
        precondition(Store.root.path == root.path)
        perform(#selector(run), with: nil, afterDelay: 0.01)
    }

    private func usage() -> rusage_info_v6 {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        precondition(result == 0)
        return info
    }

    private func pump(_ milliseconds: Double) {
        let end = now + milliseconds
        while now < end {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.002))
        }
    }

    private func measure(_ name: String, settle: Double = 0, _ action: () -> Void) {
        let start = usage()
        let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        let t = now
        lastTick = t
        longestGap = 0
        action()
        let elapsed = now - t
        if settle > 0 { pump(max(12, settle - elapsed)) }
        let end = usage()
        let result: [String: Any] = [
            "case": name, "ms": elapsed, "gapMS": max(longestGap, now - lastTick),
            "cpuMS": Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu) / 1e6,
            "peakMiB": Double(end.ri_lifetime_max_phys_footprint) / 1048576,
            "residentMiB": Double(end.ri_phys_footprint) / 1048576,
            "writes": end.ri_logical_writes - start.ri_logical_writes,
            "energyMJ": Double(end.ri_energy_nj - start.ri_energy_nj) / 1e6,
            "wakeups": end.ri_pkg_idle_wkups - start.ri_pkg_idle_wkups
        ]
        print(String(decoding: try! JSONSerialization.data(withJSONObject: result), as: UTF8.self))
        fflush(stdout)
    }

    private func seed() throws {
        let prefs = Preferences.shared
        prefs.generateLinkPreviews = false
        prefs.soundEffects = false
        prefs.historyLimit = 500
        var rows: [ClipItem] = []
        try FileManager.default.createDirectory(at: Store.itemsDirectory, withIntermediateDirectories: true)
        for index in 0..<500 {
            var item = ClipItem()
            item.checksum = "\(index)"
            item.createdAt = Date(timeIntervalSince1970: 1700000000 - Double(index))
            item.title = "Sample \(index)"
            item.searchText = (index.isMultiple(of: 4) ? "资料检索 " : "项目文档 ")
                + (index.isMultiple(of: 10) ? "swift " : "")
                + String(repeating: "Demo 复制 123 ", count: index.isMultiple(of: 10) ? 235 : 11)
            item.text = item.searchText
            item.sourceBundleID = index.isMultiple(of: 3) ? "com.apple.TextEdit" : "com.apple.finder"
            rows.append(item)
        }
        if scenario == "images" {
            let image = NSImage(size: NSSize(width: 1600, height: 900), flipped: false) { frame in
                NSColor.white.setFill()
                frame.fill()
                for i in 0..<25 {
                    ("Sample image 文字截图 \(i)" as NSString).draw(at: .init(x: 25, y: i * 32),
                                                              withAttributes: [.font: NSFont.systemFont(ofSize: 24)])
                }
                return true
            }
            let bytes = ClipboardMonitor.pngData(from: image)!
            for i in stride(from: 0, to: 80, by: 3) {
                let name = "\(i).png"
                try bytes.write(to: Store.itemsDirectory.appendingPathComponent(name))
                rows[i].imageName = name
                rows[i].kind = .image
            }
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(Fixture(items: rows)).write(to: root.appendingPathComponent("library.json"))
        precondition(store.items.count == rows.count)
    }

    private func checkModel() {
        model.query = "资料"
        let rows = model.items
        for i in 0..<60 {
            measure("filteredMove") { model.moveSelection(by: 1) }
            precondition(model.current?.id == rows[i].id)
        }
        model.appFilter = "com.apple.TextEdit"
        for i in 0..<60 {
            model.query = i.isMultiple(of: 2) ? "资料" : "文档"
            measure("sourceSearch") { precondition(!model.items.isEmpty) }
        }
        model.query = ""
        model.clearFilters()
        model.preparePanel()
        for _ in 0..<30 {
            measure("firstSelected") {
                for _ in 0..<100 { precondition(model.current?.id == store.items.first?.id) }
            }
        }
        let queue = PasteStackModel(store: store)
        for size in [1, 20, 200, 500] {
            queue.clear()
            let ids = Array(store.items.suffix(size).map(\.id).reversed())
            queue.append(ids)
            for _ in 0..<30 {
                measure("queue\(size)") { precondition(queue.items.map(\.id) == ids) }
                measure("emptyCheck\(size)") { precondition(!queue.isEmpty) }
            }
        }
    }

    private func checkStorage() throws {
        for i in 0..<12 {
            var entry = store.items.last!
            entry.id = UUID()
            entry.checksum = "capture-\(i)"
            entry.createdAt = Date()
            measure("fullLibrary", settle: 630) {
                precondition(store.insert(entry).inserted)
            }
            let data = try Data(contentsOf: root.appendingPathComponent("library.json"))
            let backup = try Data(contentsOf: root.appendingPathComponent("library-backup.json"))
            precondition(data == backup && store.items.count == 500 && store.items.first?.id == entry.id)
        }
    }

    private func checkPanel() {
        let timer = Timer(timeInterval: 0.003, repeats: true) { [self] _ in
            MainActor.assumeIsolated {
                let time = now
                longestGap = max(longestGap, time - lastTick)
                lastTick = time
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate(); windows.hideAll() }
        let menu = AppDelegate()
        menu.installMenus()
        measure("firstOpen", settle: 500) { windows.showQuickPaste() }
        let panel = windows.quickPanel!
        if scenario == "hidden" {
            for _ in 0..<5 {
                windows.hideAll()
                pump(300)
                for _ in 0..<12 {
                    measure("hiddenPromotion", settle: 100) { store.moveToTop(store.items[100].id) }
                }
                pump(550)
                measure("reopen", settle: 350) { windows.showQuickPaste() }
                precondition(panel.isVisible && model.current?.id == store.items.first?.id)
            }
        } else if scenario == "paste" {
            for _ in 0..<12 {
                measure("hideForPaste") {
                    var done = false
                    windows.hideForPaste { done = $0 }
                    let deadline = now + 1500
                    while !done && now < deadline { pump(2) }
                    precondition(done && !panel.isVisible)
                }
                windows.showQuickPaste()
                pump(350)
            }
        } else {
            func move(_ key: UInt16) {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: key)!
                precondition(windows.handlePanelEvent(event))
            }
            for _ in 0..<24 {
                measure("arrow", settle: 80) { move(124) }
                precondition(panel.isVisible)
            }
            if scenario == "images" { return }
            model.isSearching = true
            model.searchFocusRequest += 1
            pump(240)
            for _ in 0..<2 {
                for term in ["资", "资料", "资料检", "资料检索", "资料检索 s", "资料检索 sw", "资料检索 swift", "资料检索 swiftx", "资料"] {
                    let editor = panel.firstResponder as! NSTextView
                    measure("search", settle: 110) {
                        editor.insertText(term, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                    }
                    precondition(panel.isVisible && model.query == term)
                }
            }
            for _ in 0..<22 {
                measure("filteredArrow", settle: 110) { move(125) }
                precondition(panel.isVisible)
            }
        }
    }

    @objc private func run() {
        do {
            try seed()
            switch scenario {
            case "model": checkModel()
            case "storage": try checkStorage()
            case "panel", "hidden", "images", "paste": checkPanel()
            default: exit(2)
            }
        } catch {
            print(error)
            exit(1)
        }
        try? FileManager.default.removeItem(at: root)
        UserDefaults.standard.removePersistentDomain(forName: "app.trove.test.\(root.lastPathComponent)")
        exit(0)
    }
}

if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--benchmark" {
    let benchmarkApp = NSApplication.shared
    let benchmark = MainActor.assumeIsolated { Benchmark() }
    benchmarkApp.delegate = benchmark
    benchmarkApp.setActivationPolicy(.accessory)
    benchmarkApp.run()
    exit(1)
}
if CommandLine.arguments.count < 2 || !["--selftest", "--check-store", "--check-capture", "--check-ocr", "--check-updates", "--check-panel"].contains(CommandLine.arguments[1]) {
    exit(2)
}
