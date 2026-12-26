import AppKit
import Combine

/// Storage regressions run in a fresh process and temporary library per case.
@MainActor
enum StoreChecks {
    static func run(_ name: String) -> Int32 {
        var failures = 0
        func check(_ label: String, _ passed: Bool) {
            print("\(passed ? "PASS" : "FAIL")  \(label)")
            if !passed { failures += 1 }
        }
        func text(_ value: String) -> ClipItem {
            var item = ClipItem()
            item.title = value; item.text = value; item.searchText = value
            item.checksum = UUID().uuidString
            item.payloads = Store.shared.storePayloads(for: item.id, captured: [
                (NSPasteboard.PasteboardType.string.rawValue, Data(value.utf8), 0)
            ])
            Store.shared.insert(item)
            return item
        }
        if name == "payload-lifetime" {
            let store = Store.shared
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let bytes = Data(repeating: 0x5a, count: 2 * 1024 * 1024)
            let type = NSPasteboard.PasteboardType("public.data")
            var item = ClipItem()
            item.checksum = UUID().uuidString
            item.payloads = store.storePayloads(for: item.id, captured: [(type.rawValue, bytes, 0)])
            store.insert(item)
            let retained = store.payloadData(for: item).first?.data
            let provider = Paster.shared.itemProvider(for: item)
            check("large clipboard representation is writable", Paster.shared.write(items: [item], store: store, pasteboard: board, promote: false))
            let directory = Store.itemsDirectory.appendingPathComponent(item.id.uuidString)
            check("deleting the card unlinks its payload", store.delete(ids: [item.id]) && !FileManager.default.fileExists(atPath: directory.path))
            check("retained bytes survive deletion", retained == bytes)
            check("pasteboard representation survives deletion", board.data(forType: type) == bytes)
            var exported: Data?
            provider.loadDataRepresentation(forTypeIdentifier: type.rawValue) { data, _ in
                DispatchQueue.main.async { exported = data }
            }
            let deadline = Date().addingTimeInterval(2)
            while exported == nil && Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
            check("delayed drag export survives deletion", exported == bytes)
            print(failures == 0 ? "STORAGE CHECK OK" : "STORAGE FAILURES: \(failures)")
            return failures == 0 ? 0 : 1
        }
        if name == "pinboard-create" {
            let fm = FileManager.default
            let store = Store.shared
            Preferences.shared.historyLimit = 0
            let card = text("move this card")
            _ = text("most recent")
            _ = text("next most recent")
            check("seed records are committed", store.save(immediately: true))
            let primary = Store.root.appendingPathComponent("library.json")
            let preserved = Store.root.appendingPathComponent("before-pinboard.json")
            let bytes = try! Data(contentsOf: primary)
            try! fm.moveItem(at: primary, to: preserved)
            try! fm.createDirectory(at: primary, withIntermediateDirectories: false)
            Preferences.shared.historyLimit = 1
            let original = store.items
            let failed = store.createPinboard(name: "must roll back", colorHex: "888888", containing: card.id)
            check("failed board creation rolls back the move and pending retention",
                  failed == nil && store.pinboards.isEmpty && store.items == original)
            check("rollback preserves the original manifest and every payload",
                  (try? Data(contentsOf: preserved)) == bytes && original.allSatisfy { !store.payloadData(for: $0).isEmpty })
            try! fm.removeItem(at: primary)
            try! fm.moveItem(at: preserved, to: primary)
            let board = store.createPinboard(name: "saved board", colorHex: "888888", containing: card.id)
            let data = try! Data(contentsOf: primary)
            let manifest = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
            let cards = manifest["items"] as! [[String: Any]]
            let boards = manifest["pinboards"] as! [[String: Any]]
            check("retry persists board, membership and pending cap in one snapshot",
                  board != nil && boards.count == 1 && boards[0]["id"] as? String == board?.id.uuidString &&
                  cards.count == 2 && cards.contains { $0["id"] as? String == card.id.uuidString &&
                      $0["pinboardID"] as? String == board?.id.uuidString && $0["pinned"] as? Bool == true })
            check("missing source does not leave an empty board",
                  store.createPinboard(name: "deleted", colorHex: "888888", containing: UUID()) == nil &&
                  store.pinboards.count == 1 && (try? Data(contentsOf: primary)) == data)
            print(failures == 0 ? "STORAGE CHECK OK" : "STORAGE FAILURES: \(failures)")
            return failures == 0 ? 0 : 1
        }
        if name == "pending-delete" {
            let store = Store.shared
            Preferences.shared.historyLimit = 0
            for index in 0..<5 { _ = text("pending history \(index)") }
            store.save(immediately: true)
            let primary = Store.root.appendingPathComponent("library.json")
            let preserved = Store.root.appendingPathComponent("before-pending.json")
            try! FileManager.default.moveItem(at: primary, to: preserved)
            try! FileManager.default.createDirectory(at: primary, withIntermediateDirectories: false)
            Preferences.shared.historyLimit = 1
            check("failed cap leaves a pending policy without data loss", store.items.count == 5)
            try! FileManager.default.removeItem(at: primary)
            try! FileManager.default.moveItem(at: preserved, to: primary)
            var mutations = 0
            let observer = store.$items.dropFirst().sink { _ in mutations += 1 }
            let explicit = store.items.first!.id
            check("explicit deletion and pending cap commit together", store.delete(ids: [explicit]) && store.items.count == 1 && !store.items.contains { $0.id == explicit })
            check("pending deletion publishes one atomic mutation", mutations == 1)
            check("remaining record keeps its payload", store.items.allSatisfy { !store.payloadData(for: $0).isEmpty })
            observer.cancel()
            print(failures == 0 ? "STORAGE CHECK OK" : "STORAGE FAILURES: \(failures)")
            return failures == 0 ? 0 : 1
        }
        if name == "dynamic-limit" {
            let store = Store.shared
            let prefs = Preferences.shared
            prefs.historyLimit = 0
            let pinned = text("protected pin")
            store.togglePin(pinned.id)
            let board = store.createPinboard(name: "protected", colorHex: "4C8BF5")
            let member = text("protected member")
            store.setPinboard(member.id, to: board.id)
            for i in 0..<5 { _ = text("history \(i)") }
            prefs.historyLimit = 2
            check("lowering the cap applies before another capture", store.items.filter { !$0.pinned && $0.pinboardID == nil }.count == 2)
            check("lowering cap preserves fixed and board records", store.items.contains { $0.id == pinned.id } && store.items.contains { $0.id == member.id })
            store.togglePin(pinned.id)
            check("unpinning reapplies the cap", store.items.filter { !$0.pinned && $0.pinboardID == nil }.count == 2)
            store.deletePinboard(board.id)
            check("deleting a board reapplies the cap", store.items.count == 2)
            let retained = store.items.first!
            store.setPinboard(retained.id, to: UUID())
            check("stale board identifiers cannot hide records", store.items.first(where: { $0.id == retained.id }) == retained)
            prefs.historyLimit = 0
            for i in 0..<3 { _ = text("unlimited \(i)") }
            check("zero cap permits unlimited ordinary history", store.items.count == 5)
            store.save(immediately: true)
            let primary = Store.root.appendingPathComponent("library.json")
            let preserved = Store.root.appendingPathComponent("before-limit.json")
            try! FileManager.default.moveItem(at: primary, to: preserved)
            try! FileManager.default.createDirectory(at: primary, withIntermediateDirectories: false)
            prefs.historyLimit = 1
            check("failed immediate trimming keeps all original records", store.items.count == 5 && store.items.allSatisfy { !store.payloadData(for: $0).isEmpty })
            try! FileManager.default.removeItem(at: primary)
            try! FileManager.default.moveItem(at: preserved, to: primary)
            check("retrying save reapplies the pending cap", store.save(immediately: true) && store.items.count == 1)
            print(failures == 0 ? "STORAGE CHECK OK" : "STORAGE FAILURES: \(failures)")
            return failures == 0 ? 0 : 1
        }
        if name == "dedupe" {
            let store = Store.shared
            let first = text("duplicate bytes")
            for _ in 0..<100 {
                var duplicate = first; duplicate.id = UUID()
                duplicate.payloads = store.storePayloads(for: duplicate.id, captured: [(NSPasteboard.PasteboardType.string.rawValue, Data("duplicate bytes".utf8), 0)])
                duplicate.imageName = store.storeImage(for: duplicate.id, data: Data([1,2,3]))
                let result = store.insert(duplicate)
                check("duplicate uses original ID", !result.inserted && result.id == first.id)
            }
            let directories = try! FileManager.default.contentsOfDirectory(at: Store.itemsDirectory, includingPropertiesForKeys: nil)
            check("100 duplicate captures retain exactly one directory", directories.count == 1)
            _ = store.insert(first)
            check("reinserting the same ID keeps original bytes", store.payloadData(for: first).contains { $0.data == Data("duplicate bytes".utf8) })
            _ = store.eraseHistory(keepingPinned: false)
            check("erase leaves no duplicate payload directories", (try! FileManager.default.contentsOfDirectory(at: Store.itemsDirectory, includingPropertiesForKeys: nil)).isEmpty)
            print(failures == 0 ? "STORAGE CHECK OK" : "STORAGE FAILURES: \(failures)")
            return failures == 0 ? 0 : 1
        }
        if name == "matching-manifests" || name == "distinct-manifests" {
            struct Snapshot: Encodable {
                let version = 1
                let pinboards: [Pinboard] = []
                let items: [ClipItem]
            }
            let fm = FileManager.default
            let primary = ClipItem()
            let other = ClipItem()
            let current = Store.itemsDirectory.appendingPathComponent(primary.id.uuidString)
            let older = Store.itemsDirectory.appendingPathComponent(other.id.uuidString)
            for directory in [current, older] {
                try! fm.createDirectory(at: directory, withIntermediateDirectories: true)
                try! Data([42]).write(to: directory.appendingPathComponent("attachment.bin"))
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try! encoder.encode(Snapshot(items: [primary]))
            let distinct = name == "distinct-manifests"
            let backup = distinct ? try! encoder.encode(Snapshot(items: [other])) : data
            let backupURL = Store.root.appendingPathComponent("library-backup.json")
            try! data.write(to: Store.root.appendingPathComponent("library.json"))
            try! backup.write(to: backupURL)
            let store = Store.shared
            check("startup uses the primary snapshot", !store.isReadOnly && store.items.map(\.id) == [primary.id])
            check("startup retains referenced files only", fm.fileExists(atPath: current.path) && fm.fileExists(atPath: older.path) == distinct)
            check("startup does not rewrite the backup", (try? Data(contentsOf: backupURL)) == backup)
            print(failures == 0 ? "STORAGE CHECK OK" : "STORAGE FAILURES: \(failures)")
            return failures == 0 ? 0 : 1
        }
        if ["startup-cleanup", "missing-manifest", "recovery-cleanup"].contains(name) {
            let fm = FileManager.default
            let orphanID = UUID()
            let orphan = Store.itemsDirectory.appendingPathComponent(orphanID.uuidString)
            try! fm.createDirectory(at: orphan, withIntermediateDirectories: true)
            try! Data("orphan bytes".utf8).write(to: orphan.appendingPathComponent("payload.bin"))
            let primary = Store.root.appendingPathComponent("library.json")
            let empty = try! JSONSerialization.data(withJSONObject: ["version":1,"pinboards":[],"items":[]])
            if name != "missing-manifest" { try! empty.write(to: primary) }
            if name == "recovery-cleanup" {
                try! empty.write(to: Store.root.appendingPathComponent("library-backup.json"))
                try! Data("{broken".utf8).write(to: primary)
            }
            let foreign = Store.itemsDirectory.appendingPathComponent("foreign-cache")
            try! fm.createDirectory(at: foreign, withIntermediateDirectories: false)
            let store = Store.shared
            if name == "startup-cleanup" {
                check("healthy startup cleans legacy orphan directories", !fm.fileExists(atPath: orphan.path))
            } else {
                check("recovery does not discard unindexed content", fm.fileExists(atPath: orphan.path))
                check("missing or damaged metadata is visible", store.notice != nil)
            }
            check("non-UUID folders are never cleaned automatically", fm.fileExists(atPath: foreign.path))
            print(failures == 0 ? "STORAGE CHECK OK" : "STORAGE FAILURES: \(failures)")
            return failures == 0 ? 0 : 1
        }
        if ["delete-failure", "erase-failure", "trim-failure", "backup-failure"].contains(name) {
            let store = Store.shared
            let first = text("first durable payload")
            let second = text("second durable payload")
            let queue = PasteStackModel(store: store)
            queue.append([first.id, second.id])
            store.save(immediately: true)
            let fm = FileManager.default
            let path = Store.root.appendingPathComponent(name == "backup-failure" ? "library-backup.json" : "library.json")
            let preserved = Store.root.appendingPathComponent("before-failure.json")
            try! fm.moveItem(at: path, to: preserved)
            try! fm.createDirectory(at: path, withIntermediateDirectories: false)
            if name == "trim-failure" {
                Preferences.shared.historyLimit = 1
                _ = text("new capture while full")
                check("failed trim retains existing records", store.items.contains { $0.id == first.id } && store.items.contains { $0.id == second.id })
            } else {
                let success = name == "erase-failure" ? store.eraseHistory(keepingPinned: false) : store.delete(ids: [first.id])
                if name == "backup-failure" {
                    check("primary commit can succeed with a stale backup", success && !store.items.contains { $0.id == first.id })
                } else {
                    check("failed destructive save reports failure", !success)
                    check("failed destructive save restores in-memory records", store.items.contains { $0.id == first.id } && store.items.contains { $0.id == second.id })
                }
            }
            if name != "backup-failure" {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                check("rolled-back deletion preserves queued records", queue.queue == [first.id, second.id])
            }
            check("failure retains the original payload bytes", store.payloadData(for: first).contains { $0.data == Data("first durable payload".utf8) })
            check("failure provides visible feedback", store.notice != nil)
            try! fm.removeItem(at: path)
            try! fm.moveItem(at: preserved, to: path)
            check("saving works again after the fault is repaired", store.save(immediately: true))
            print(failures == 0 ? "STORAGE CHECK OK" : "STORAGE FAILURES: \(failures)")
            return failures == 0 ? 0 : 1
        }
        if name == "future-version" {
            let fm = FileManager.default
            let primary = Store.root.appendingPathComponent("library.json")
            let backup = Store.root.appendingPathComponent("library-backup.json")
            let directory = Store.itemsDirectory.appendingPathComponent(UUID().uuidString)
            let payload = directory.appendingPathComponent("attachment.bin")
            try! fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try! Data([42]).write(to: payload)
            let healthy = Data(#"{"version":1,"items":[],"pinboards":[]}"#.utf8)
            // The new record format cannot be decoded by the v1 ClipItem model.
            let future = Data(#"{"version":2,"items":[{"kind":"attachment"}]}"#.utf8)
            let broken = Data("{broken".utf8)
            let cases: [(String, Data?, Data?)] = [
                ("future primary, valid backup", future, healthy),
                ("future primary alone", future, nil),
                ("valid primary, future backup", healthy, future),
                ("corrupt primary, future backup", broken, future),
                ("future backup alone", nil, future),
                ("both future", future, future)
            ]
            for (label, primaryData, backupData) in cases {
                for (url, data) in [(primary, primaryData), (backup, backupData)] {
                    if let data { try! data.write(to: url) }
                    else if fm.fileExists(atPath: url.path) { try! fm.removeItem(at: url) }
                }
                let store = Store.shared
                store.reload()
                check("\(label): protected mode survives reload", store.isReadOnly && store.notice != nil)
                let incoming = ClipItem()
                check("\(label): capture and cleanup are refused",
                      !store.insert(incoming).inserted && !store.eraseHistory(keepingPinned: false))
                check("\(label): writes cannot change either manifest", !store.save(immediately: true)
                      && (try? Data(contentsOf: primary)) == primaryData && (try? Data(contentsOf: backup)) == backupData)
                let files = try! fm.contentsOfDirectory(atPath: Store.root.path)
                check("\(label): no corruption copy or payload loss",
                      !files.contains(where: { $0.hasPrefix("library-corrupt-") }) && (try? Data(contentsOf: payload)) == Data([42]))
            }
            try! healthy.write(to: primary)
            try! healthy.write(to: backup)
            Store.shared.reload()
            check("repaired manifests can be reopened and saved", !Store.shared.isReadOnly && Store.shared.save(immediately: true))
            print(failures == 0 ? "STORAGE CHECK OK" : "STORAGE FAILURES: \(failures)")
            return failures == 0 ? 0 : 1
        }
        let recoveryCases = ["corrupt", "backup-recovery", "missing-primary", "unreadable"]
        if recoveryCases.contains(name) {
            let fm = FileManager.default
            try! fm.createDirectory(at: Store.root, withIntermediateDirectories: true)
            let primary = Store.root.appendingPathComponent("library.json")
            let backup = Store.root.appendingPathComponent("library-backup.json")
            let bad = Data("{broken library".utf8)
            var fixture = ClipItem()
            fixture.title = "recovered record"; fixture.text = fixture.title
            let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
            let record = try! JSONSerialization.jsonObject(with: encoder.encode(fixture))
            func snapshot() -> Data {
                try! JSONSerialization.data(withJSONObject: ["version": 1, "pinboards": [], "items": [record]])
            }
            switch name {
            case "corrupt": try! bad.write(to: primary)
            case "backup-recovery": try! bad.write(to: primary); try! snapshot().write(to: backup)
            case "missing-primary": try! snapshot().write(to: backup)
            case "unreadable": try! fm.createDirectory(at: primary, withIntermediateDirectories: false)
            default: break
            }
            let store = Store.shared
            if ["backup-recovery", "missing-primary"].contains(name) {
                check("valid backup restores existing record", !store.isReadOnly && store.items.first?.id == fixture.id)
                check("backup recovery is visible to the user", store.notice != nil)
                if name == "backup-recovery" {
                    let originals = try! fm.contentsOfDirectory(at: Store.root, includingPropertiesForKeys: nil)
                    check("damaged original is preserved before replacement", originals.contains { $0.lastPathComponent.hasPrefix("library-corrupt-") && (try? Data(contentsOf: $0)) == bad })
                }
                check("recovered library can be committed", store.save(immediately: true))
                check("successful save mirrors the current backup", (try? Data(contentsOf: primary)) == (try? Data(contentsOf: backup)))
            } else {
                check("failed load enters visible read-only mode", store.isReadOnly && store.notice != nil)
                var incoming = ClipItem(); incoming.title = "must not overwrite"
                check("read-only mode refuses capture insertion", !store.insert(incoming).inserted && store.items.isEmpty)
                check("read-only mode refuses payload writes", store.storePayloads(for: incoming.id, captured: [("public.data", Data([1]), 0)]).isEmpty)
                store.eraseHistory(keepingPinned: false)
                check("read-only save is refused", !store.save(immediately: true))
                if name == "corrupt" {
                    check("corrupt file is unchanged after save and erase", (try? Data(contentsOf: primary)) == bad)
                    try! snapshot().write(to: primary)
                    store.reload()
                    check("retry reopens a manually repaired library", !store.isReadOnly && store.items.first?.id == fixture.id)
                } else {
                    var directory: ObjCBool = false
                    check("unreadable original is preserved", fm.fileExists(atPath: primary.path, isDirectory: &directory) && directory.boolValue)
                }
            }
            print(failures == 0 ? "STORAGE CHECK OK" : "STORAGE FAILURES: \(failures)")
            return failures == 0 ? 0 : 1
        }
        guard name == "retention" else { print("FAIL unknown storage check: \(name)"); return 1 }
        let store = Store.shared
        Preferences.shared.historyLimit = 2
        let pinned = text("protected pin")
        store.togglePin(pinned.id)
        let board = store.createPinboard(name: "protected board", colorHex: "4C8BF5")
        let member = text("protected board member")
        store.setPinboard(member.id, to: board.id)
        for index in 0..<3 { _ = text("ordinary history \(index)") }
        check("history cap preserves individual pins", store.items.contains { $0.id == pinned.id && $0.pinned })
        check("history cap preserves board members", store.items.contains { $0.id == member.id && $0.pinboardID == board.id })
        check("history cap counts only unpinned loose entries", store.items.filter { !$0.pinned && $0.pinboardID == nil }.count == 2)
        check("protected pin keeps its original payload", store.payloadData(for: pinned).contains { $0.data == Data("protected pin".utf8) })
        store.save(immediately: true)
        let data = try? Data(contentsOf: Store.root.appendingPathComponent("library.json"))
        let manifest = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let saved = manifest?["items"] as? [[String: Any]] ?? []
        check("protected pin and board are committed to disk", saved.contains { $0["id"] as? String == pinned.id.uuidString && $0["pinned"] as? Bool == true } && saved.contains { $0["id"] as? String == member.id.uuidString })
        print(failures == 0 ? "STORAGE CHECK OK" : "STORAGE FAILURES: \(failures)")
        return failures == 0 ? 0 : 1
    }
}
