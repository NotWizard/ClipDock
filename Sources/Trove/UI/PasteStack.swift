import AppKit
import Combine
import SwiftUI

/// A queue of items that are pasted one at a time — handy for filling in forms
/// or moving several snippets between apps.
@MainActor
final class PasteStackModel: ObservableObject {
    @Published private(set) var queue: [UUID] = []
    @Published var feedback: String?

    private let store: Store
    private var itemsObserver: AnyCancellable?

    init(store: Store) {
        self.store = store
        // Read settled state after a synchronous Store mutation or rollback.
        itemsObserver = store.$items.receive(on: RunLoop.main).sink { [weak self] _ in self?.reconcile() }
    }

    var items: [ClipItem] {
        let records = store.items
        if queue.count <= 2 {
            return queue.compactMap { id in records.first { $0.id == id } }
        }
        // Index positions for this read only. An old manifest can contain repeated IDs.
        let positions = Dictionary(records.indices.lazy.map { (records[$0].id, $0) },
                                   uniquingKeysWith: { first, _ in first })
        return queue.compactMap { id in positions[id].map { records[$0] } }
    }

    private var firstLiveItem: ClipItem? {
        let records = store.items
        for id in queue {
            if let item = records.first(where: { $0.id == id }) { return item }
        }
        return nil
    }

    var isEmpty: Bool { queue.isEmpty || firstLiveItem == nil }

    private func reconcile() {
        guard !queue.isEmpty else { return }
        let valid = Set(store.items.map(\.id))
        let retained = queue.filter { valid.contains($0) }
        if retained != queue { queue = retained }
    }

    func append(_ ids: [UUID]) {
        reconcile()
        let valid = Set(store.items.map(\.id))
        for id in ids where valid.contains(id) && !queue.contains(id) {
            queue.append(id)
        }
    }

    func remove(_ id: UUID) {
        queue.removeAll { $0 == id }
    }

    func clear() {
        queue.removeAll()
    }

    func move(from source: IndexSet, to destination: Int) {
        reconcile()
        guard source.allSatisfy({ queue.indices.contains($0) }), (0...queue.count).contains(destination) else { return }
        queue.move(fromOffsets: source, toOffset: destination)
    }

    /// Pastes the head of the queue and advances.
    func pasteNext(hide: @escaping () -> Void) {
        reconcile()
        guard let first = firstLiveItem else { return }
        Paster.shared.rememberFrontmostTarget()
        let started = Paster.shared.paste(items: [first], hide: { done in
            hide()
            TroveWindows.shared.hideForPaste(completion: done)
        }) { [self] success in
            if success { queue.removeAll { $0 == first.id }; feedback = nil }
            else { feedback = Paster.shared.lastError ?? "粘贴已取消，条目仍保留在队列中。" }
        }
        if !started {
            feedback = Paster.shared.lastError ?? "已复制。直接粘贴尚不可用，条目仍保留在队列中。"
        }
    }

    func copyNext() {
        reconcile()
        guard let first = firstLiveItem else { return }
        if Paster.shared.copy(items: [first]) {
            queue.removeAll { $0 == first.id }
            feedback = "已复制并移出队列"
        } else {
            feedback = Paster.shared.lastError ?? "复制失败，条目已保留。"
        }
    }
}

struct PasteStackView: View {
    @ObservedObject var model: PasteStackModel
    @ObservedObject var store: Store
    var close: () -> Void

    var body: some View {
        let items = model.items
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "square.stack.3d.down.right.fill")
                    .foregroundStyle(Theme.accent)
                Text("Paste Stack")
                    .font(.system(size: 13, weight: .semibold))
                Text("\(items.count) queued")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Clear") { model.clear() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .disabled(items.isEmpty)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "square.stack.3d.down.right")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("The stack is empty")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("Select items in the main window and choose “Add to Paste Stack”.")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 300)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        HStack(spacing: 8) {
                            Text("\(index + 1)")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .foregroundStyle(.tertiary)
                                .frame(width: 14)
                            KindBadge(kind: item.kind, size: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).font(.system(size: 11)).lineLimit(1)
                                if let text = item.text, item.kind == .text {
                                    Text(text.replacingOccurrences(of: "\n", with: " "))
                                        .font(.system(size: 9))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            Button {
                                model.remove(item.id)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                    .onMove { model.move(from: $0, to: $1) }
                }
                .listStyle(.plain)
            }

            if let feedback = model.feedback {
                Text(feedback).font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 8)
            }
            Divider()

            HStack(spacing: 8) {
                Button {
                    Paster.shared.rememberFrontmostTarget()
                    model.pasteNext { TroveWindows.shared.hideAll() }
                } label: {
                    Label("Paste next", systemImage: "arrow.down.doc")
                        .font(.system(size: 11))
                }
                .keyboardShortcut(.return, modifiers: [])
                .disabled(items.isEmpty)

                Button("Copy next") { model.copyNext() }
                    .disabled(items.isEmpty)

                Spacer()
                Button("Done") { close() }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.bar)
        }
        .frame(width: 480, height: 380)
        .background(Theme.windowBackground)
    }
}
