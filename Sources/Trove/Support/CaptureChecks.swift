import AppKit

@MainActor
enum CaptureChecks {
    static func run() async -> Int32 {
        var failures = 0
        func check(_ label: String, _ passed: Bool) {
            print("\(passed ? "PASS" : "FAIL")  \(label)")
            if !passed { failures += 1 }
        }
        let pasteboard = NSPasteboard.withUniqueName()
        let store = Store.shared
        let prefs = Preferences.shared
        prefs.generateLinkPreviews = false
        let monitor = ClipboardMonitor(store: store, prefs: prefs, pasteboard: pasteboard)
        defer { monitor.stop(); pasteboard.releaseGlobally() }
        func write(_ value: String, marker: String? = nil) async {
            let entry = NSPasteboardItem()
            entry.setString(value, forType: .string)
            if let marker { entry.setData(Data(), forType: NSPasteboard.PasteboardType(marker)) }
            pasteboard.clearContents(); pasteboard.writeObjects([entry])
            try? await Task.sleep(for: .milliseconds(450))
        }
        monitor.start()
        await write("before pause")
        check("monitor records changes before pause", store.items.first?.text == "before pause")
        monitor.pause(for: nil)
        await write("private manual pause")
        check("manual pause ignores content", !store.items.contains { $0.text == "private manual pause" })
        monitor.resume()
        try? await Task.sleep(for: .milliseconds(450))
        check("manual resume does not backfill", !store.items.contains { $0.text == "private manual pause" })
        await write("after manual resume")
        check("new copy after resume is captured", store.items.first?.text == "after manual resume")
        monitor.pause(for: 0.1)
        await write("private timed pause")
        check("timed pause expires without backfill", !monitor.isPaused && !store.items.contains { $0.text == "private timed pause" })
        await write("after timed resume")
        check("new copy after timed resume is captured", store.items.first?.text == "after timed resume")
        await write("concealed", marker: "org.nspasteboard.ConcealedType")
        await write("transient", marker: "org.nspasteboard.TransientType")
        check("privacy markers remain effective after resumes", !store.items.contains { ["concealed", "transient"].contains($0.text ?? "") })
        var capturedIDs: [UUID] = []
        monitor.onCapture = { capturedIDs.append($0.id) }
        await write("duplicate capture")
        // Creating and deleting even a short-lived sidecar directory changes its parent's mtime.
        let markerDate = Date(timeIntervalSince1970: 1_000_000)
        try! FileManager.default.setAttributes([.modificationDate: markerDate], ofItemAtPath: Store.itemsDirectory.path)
        await write("duplicate capture")
        let attributes = try? FileManager.default.attributesOfItem(atPath: Store.itemsDirectory.path)
        check("duplicate capture skips writing temporary payload directories", attributes?[.modificationDate] as? Date == markerDate)
        check("duplicate notifications use the retained record ID", capturedIDs.count == 2 && Set(capturedIDs).count == 1 && store.items.contains { $0.id == capturedIDs[0] })
        let directories = (try? FileManager.default.contentsOfDirectory(at: Store.itemsDirectory, includingPropertiesForKeys: nil)) ?? []
        check("duplicate capture leaves no unreferenced directories", directories.count == store.items.count)
        // Compare the single-bitmap path to the previous TIFF round trip with transparent pixels.
        let sample = NSImage(size: NSSize(width: 24, height: 12), flipped: false) { rect in
            NSColor.systemRed.withAlphaComponent(0.45).setFill()
            rect.fill()
            return true
        }
        for space in [NSColorSpace.sRGB, .displayP3] {
            guard let tiff = sample.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                  let tagged = bitmap.retagging(with: space),
                  let bytes = tagged.representation(using: .png, properties: [:]),
                  let input = NSImage(data: bytes), let legacy = input.tiffRepresentation,
                  let reference = NSBitmapImageRep(data: legacy)?.representation(using: .png, properties: [:])
            else { check("prepare color profile fixture", false); continue }
            check("preview retains color and alpha for \(space.localizedName ?? "RGB")",
                  ClipboardMonitor.pngData(from: input) == reference)
        }
        capturedIDs.removeAll()
        pasteboard.clearContents()
        pasteboard.setString("just copied", forType: .string)
        monitor.refreshForPanel()
        check("opening immediately sees a plain text copy", store.items.first?.text == "just copied")
        monitor.refreshForPanel()
        try? await Task.sleep(for: .milliseconds(450))
        check("the following timer does not echo the early capture", capturedIDs.count == 1)
        pasteboard.clearContents()
        pasteboard.setString("own write", forType: .string)
        monitor.suppressNextChange()
        monitor.refreshForPanel()
        monitor.pause(for: nil)
        pasteboard.clearContents()
        pasteboard.setString("paused copy", forType: .string)
        monitor.refreshForPanel()
        monitor.resume()
        monitor.refreshForPanel()
        check("opening respects suppression and pause boundaries", capturedIDs.count == 1)
        monitor.stop()
        pasteboard.clearContents()
        pasteboard.setString("stopped", forType: .string)
        monitor.refreshForPanel()
        check("an inactive monitor ignores panel refresh", capturedIDs.count == 1)
        print(failures == 0 ? "CAPTURE CHECK OK" : "CAPTURE FAILURES: \(failures)")
        return failures == 0 ? 0 : 1
    }
    static func checkOCR() async -> Int32 {
        var failures = 0
        func check(_ label: String, _ passed: Bool) {
            print("\(passed ? "PASS" : "FAIL")  \(label)")
            if !passed { failures += 1 }
        }
        let store = Store.shared
        Preferences.shared.generateLinkPreviews = false
        OCRService.shared.prewarm()
        let samples: [(String, [String], NSSize)] = [
            ("English", ["CLIPDOCK OCR 2468"], NSSize(width: 1000, height: 200)),
            ("Chinese", ["中文截图检索测试"], NSSize(width: 1000, height: 200)),
            ("mixed", ["CLIPDOCK OCR 2468", "中文截图检索测试"], NSSize(width: 1000, height: 260)),
            ("wide", ["中文截图检索测试"], NSSize(width: 2000, height: 300)),
            ("tall", ["中文截图检索测试"], NSSize(width: 800, height: 2000))
        ]
        var lastData = Data()
        var lastID = UUID()
        for (label, lines, size) in samples {
            let image = NSImage(size: size, flipped: false) { rect in
                NSColor.white.setFill(); rect.fill()
                for (index, line) in lines.enumerated() {
                    (line as NSString).draw(at: NSPoint(x: 20, y: size.height - 80 - CGFloat(index * 80)),
                                           withAttributes: [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black])
                }
                return true
            }
            let data = ClipboardMonitor.pngData(from: image)!
            var item = ClipItem(); item.kind = .image; item.searchText = "image png"; item.checksum = UUID().uuidString
            item.imageName = store.storeImage(for: item.id, data: data)
            store.insert(item)
            let start = Date()
            await OCRService.shared.recognize(imageData: data, itemID: item.id)
            print("INFO OCR \(label): \(Date().timeIntervalSince(start)) seconds")
            let query = label == "English" ? "CLIPDOCK 2468" : "中文 截图"
            check("\(label) OCR is searchable through Store", store.items(in: nil, query: query, kind: .image, bundleID: nil, since: nil).contains { $0.id == item.id })
            lastData = data; lastID = item.id
        }
        let before = store.items.first(where: { $0.id == lastID })!.searchText
        await OCRService.shared.recognize(imageData: lastData, itemID: lastID)
        check("repeated OCR does not duplicate index text", store.items.first(where: { $0.id == lastID })?.searchText == before)
        await OCRService.shared.recognize(imageData: Data([0,1,2]), itemID: lastID)
        check("invalid image bytes preserve the existing index", store.items.first(where: { $0.id == lastID })?.searchText == before)
        let pending = Task { await OCRService.shared.recognize(imageData: lastData, itemID: lastID) }
        await Task.yield()
        store.delete(ids: [lastID])
        await pending.value
        check("OCR cannot resurrect a deleted image", !store.items.contains { $0.id == lastID })
        print(failures == 0 ? "OCR CHECK OK" : "OCR FAILURES: \(failures)")
        return failures == 0 ? 0 : 1
    }

}
