import Foundation
import Combine
import AppKit
import UniformTypeIdentifiers

extension AppViewModel {
    // MARK: - Bookmarks CRUD, Subtree Operations & Lossless Save

    func syncBookmarksToStore() {
        if let docId = docInfo?.docId {
            DocumentStore.shared.setBookmarks(bookmarks, for: docId)
        }
    }

    func primarySelectedBookmarkIndex(preferLast: Bool = false) -> Int? {
        guard !selectedBookmarkIDs.isEmpty else { return nil }
        return preferLast
            ? bookmarks.lastIndex(where: { selectedBookmarkIDs.contains($0.id) })
            : bookmarks.firstIndex(where: { selectedBookmarkIDs.contains($0.id) })
    }

    func moveBookmarkSelection(delta: Int) {
        guard !bookmarks.isEmpty else { return }
        let curIdx: Int
        if let idx = primarySelectedBookmarkIndex(preferLast: delta > 0) {
            curIdx = idx
        } else {
            curIdx = delta > 0 ? -1 : bookmarks.count
        }
        let nextIdx = max(0, min(bookmarks.count - 1, curIdx + delta))
        let target = bookmarks[nextIdx]
        selectedBookmarkIDs = [target.id]
        lastClickedBookmarkIdx = nextIdx
        if activeMode == .scan {
            goToPage(target.page)
        }
    }

    func beginEditingSelectedBookmark() {
        guard let idx = primarySelectedBookmarkIndex() else { return }
        let bm = bookmarks[idx]
        editingBookmarkTitle = bm.title
        editingBookmarkPage = "\(bm.page)"
        editingBookmarkID = bm.id
    }

    func addBookmarkAtCurrentPage() {
        pushUndoSnapshot()
        let item = BookmarkItem(id: "bm_\(UUID().uuidString.prefix(8))", title: L10n.t("第 \(currentPage) 页", "Page \(currentPage)"), page: currentPage, level: 0)
        if let idx = primarySelectedBookmarkIndex() {
            bookmarks.insert(item, at: idx + 1)
        } else {
            bookmarks.append(item)
        }
        selectedBookmarkIDs = [item.id]
        editingBookmarkTitle = item.title
        editingBookmarkPage = "\(item.page)"
        editingBookmarkID = item.id
        syncBookmarksToStore()
    }

    func handleBookmarkClick(id: String, index: Int, shift: Bool, command: Bool) {
        if let eid = editingBookmarkID, eid != id {
            editingBookmarkID = nil
        }
        if shift, let last = lastClickedBookmarkIdx {
            let lo = min(last, index)
            let hi = max(last, index)
            for i in lo...hi where bookmarks.indices.contains(i) {
                selectedBookmarkIDs.insert(bookmarks[i].id)
            }
        } else if command {
            if selectedBookmarkIDs.contains(id) {
                selectedBookmarkIDs.remove(id)
            } else {
                selectedBookmarkIDs.insert(id)
            }
            lastClickedBookmarkIdx = index
        } else {
            selectedBookmarkIDs = [id]
            lastClickedBookmarkIdx = index
        }
        if activeMode == .scan, let bm = bookmarks.first(where: { $0.id == id }) {
            goToPage(bm.page)
        }
    }

    func selectAllBookmarks() {
        guard !bookmarks.isEmpty else { return }
        selectedBookmarkIDs = Set(bookmarks.map(\.id))
        showToast(L10n.t("已全选 \(bookmarks.count) 条书签", "Selected all \(bookmarks.count) bookmarks"), kind: .info)
    }

    func deleteSelectedBookmarks() {
        guard !selectedBookmarkIDs.isEmpty else { return }
        pushUndoSnapshot()
        var keep: [BookmarkItem] = []
        var i = 0
        while i < bookmarks.count {
            if selectedBookmarkIDs.contains(bookmarks[i].id) {
                let range = BookmarkEngine.subtreeRange(in: bookmarks, startingAt: i)
                i = range.upperBound + 1
            } else {
                keep.append(bookmarks[i])
                i += 1
            }
        }
        let removed = bookmarks.count - keep.count
        let remainingIDs = Set(keep.map(\.id))
        bookmarks = keep
        selectedBookmarkIDs.removeAll()
        if let eid = editingBookmarkID, !remainingIDs.contains(eid) {
            editingBookmarkID = nil
        }
        syncBookmarksToStore()
        showToast(L10n.t("已删除 \(removed) 条书签", "Deleted \(removed) bookmarks"), kind: .info)
    }

    func deleteBookmark(id: String) {
        guard let idx = bookmarks.firstIndex(where: { $0.id == id }) else { return }
        pushUndoSnapshot()
        let range = BookmarkEngine.subtreeRange(in: bookmarks, startingAt: idx)
        let removedIDs = Set(bookmarks[range].map(\.id))
        bookmarks.removeSubrange(range)
        selectedBookmarkIDs.subtract(removedIDs)
        if let eid = editingBookmarkID, removedIDs.contains(eid) {
            editingBookmarkID = nil
        }
        syncBookmarksToStore()
    }

    private func expandedSelectedBookmarkIndices() -> [Int] {
        var included = Set<Int>()
        for i in bookmarks.indices where selectedBookmarkIDs.contains(bookmarks[i].id) {
            if included.contains(i) { continue }
            for k in BookmarkEngine.subtreeRange(in: bookmarks, startingAt: i) {
                included.insert(k)
            }
        }
        return included.sorted()
    }

    func copySelectedBookmarks() {
        let idxs = expandedSelectedBookmarkIndices()
        guard !idxs.isEmpty else { return }
        let sel = idxs.map { bookmarks[$0] }
        let minLv = sel.map(\.level).min() ?? 0
        bookmarkClipboard = sel.map {
            BookmarkItem(id: $0.id, title: $0.title, page: $0.page, level: max(0, $0.level - minLv))
        }
        showToast(L10n.t("已复制 \(sel.count) 条书签", "Copied \(sel.count) bookmarks"), kind: .info)
    }

    func cutSelectedBookmarks() {
        let idxs = expandedSelectedBookmarkIndices()
        guard !idxs.isEmpty else { return }
        let sel = idxs.map { bookmarks[$0] }
        let minLv = sel.map(\.level).min() ?? 0
        bookmarkClipboard = sel.map {
            BookmarkItem(id: $0.id, title: $0.title, page: $0.page, level: max(0, $0.level - minLv))
        }
        deleteSelectedBookmarks()
        showToast(L10n.t("已剪切 \(sel.count) 条书签", "Cut \(sel.count) bookmarks"), kind: .info)
    }

    func pasteBookmarks() {
        guard !bookmarkClipboard.isEmpty else { return }
        pushUndoSnapshot()
        let insertIdx: Int
        let baseLevel: Int
        if let lastIdx = bookmarks.lastIndex(where: { selectedBookmarkIDs.contains($0.id) }) {
            let sub = BookmarkEngine.subtreeRange(in: bookmarks, startingAt: lastIdx)
            insertIdx = sub.upperBound + 1
            baseLevel = bookmarks[lastIdx].level
        } else {
            insertIdx = bookmarks.count
            baseLevel = 0
        }
        let clones = bookmarkClipboard.map {
            BookmarkItem(id: "bm_\(UUID().uuidString.prefix(8))", title: $0.title, page: $0.page, level: max(0, min(6, $0.level + baseLevel)))
        }
        bookmarks.insert(contentsOf: clones, at: insertIdx)
        selectedBookmarkIDs = Set(clones.map(\.id))
        syncBookmarksToStore()
        showToast(L10n.t("已粘贴 \(clones.count) 条书签", "Pasted \(clones.count) bookmarks"))
    }

    func adjustBookmarkLevel(delta: Int) {
        guard !selectedBookmarkIDs.isEmpty else { return }
        let indices = bookmarks.indices.filter { selectedBookmarkIDs.contains(bookmarks[$0].id) }
        guard !indices.isEmpty else { return }
        var visited = Set<Int>()
        var changed = false
        var updated = bookmarks

        for i in indices {
            if visited.contains(i) { continue }
            if delta > 0 {
                if i == 0 || updated[i].level > updated[i - 1].level { continue }
            } else if updated[i].level == 0 {
                continue
            }
            let sub = BookmarkEngine.subtreeRange(in: updated, startingAt: i)
            for k in sub {
                let nextLv = max(0, min(6, updated[k].level + delta))
                if nextLv != updated[k].level {
                    updated[k].level = nextLv
                    changed = true
                }
                visited.insert(k)
            }
        }
        guard changed else { return }
        pushUndoSnapshot()
        bookmarks = updated
        syncBookmarksToStore()
    }

    func applyBookmarkOffset() {
        guard let info = docInfo, bookmarkOffset != 0 else { return }
        pushUndoSnapshot()
        let useAll = selectedBookmarkIDs.isEmpty
        var count = 0
        for i in bookmarks.indices {
            if useAll || selectedBookmarkIDs.contains(bookmarks[i].id) {
                bookmarks[i].page = max(1, min(info.pageCount, bookmarks[i].page + bookmarkOffset))
                count += 1
            }
        }
        syncBookmarksToStore()
        showToast(L10n.t("已对 \(count) 条书签应用偏移 \(bookmarkOffset > 0 ? "+\(bookmarkOffset)" : "\(bookmarkOffset)")", "Applied offset \(bookmarkOffset > 0 ? "+\(bookmarkOffset)" : "\(bookmarkOffset)") to \(count) bookmarks"))
    }

    /// Moves one or more dragged bookmarks together with their entire subtrees.
    func moveBookmarks(from source: IndexSet, to destination: Int) {
        var included = Set<Int>()
        for idx in source.sorted() where bookmarks.indices.contains(idx) {
            if included.contains(idx) { continue }
            for k in BookmarkEngine.subtreeRange(in: bookmarks, startingAt: idx) {
                included.insert(k)
            }
        }
        let sorted = included.sorted()
        guard !sorted.isEmpty else { return }

        let moved = sorted.map { bookmarks[$0] }
        var remaining = bookmarks
        for idx in sorted.reversed() { remaining.remove(at: idx) }
        let removedBefore = sorted.filter { $0 < destination }.count
        let safeDest = max(0, min(remaining.count, destination - removedBefore))
        remaining.insert(contentsOf: moved, at: safeDest)

        if remaining.map(\.id) == bookmarks.map(\.id) { return }

        pushUndoSnapshot()
        bookmarks = remaining
        syncBookmarksToStore()
    }

    func importBookmarksText(_ text: String, replace: Bool) {
        let maxP = docInfo?.pageCount ?? 9999
        let detailed = BookmarkEngine.parseTextDetailed(text, maxPage: maxP)
        guard !detailed.items.isEmpty else {
            showToast(detailed.warnings.isEmpty ? L10n.t("请先输入或粘贴书签文本", "Enter or paste bookmark text first") : L10n.t("没有解析到有效书签条目", "No valid bookmarks found"), kind: .warning)
            return
        }
        pushUndoSnapshot()
        if replace {
            bookmarks = detailed.items
        } else {
            bookmarks.append(contentsOf: detailed.items)
        }
        selectedBookmarkIDs = Set(detailed.items.map(\.id))
        syncBookmarksToStore()
        let warnNote = detailed.warnings.isEmpty ? "" : L10n.t("（\(detailed.warnings.count) 条提示）", " (\(detailed.warnings.count) warnings)")
        showToast(L10n.t("\(replace ? "替换" : "追加")导入了 \(detailed.items.count) 条书签\(warnNote)", "\(replace ? "Replaced with" : "Appended") \(detailed.items.count) bookmarks\(warnNote)"))
    }

    func exportBookmarksJSON() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        let base = docInfo.map { Self.safeExportBaseName(from: URL(fileURLWithPath: $0.path)) } ?? "bookmarks"
        panel.nameFieldStringValue = "\(base)-bookmarks.json"
        panel.title = L10n.t("导出书签 JSON", "Export Bookmarks JSON")
        presentSavePanel(panel) { [weak self] url in
            guard let self else { return }
            do {
                let data = try BookmarkEngine.encodeJSON(self.bookmarks, source: self.docInfo?.name ?? base)
                try data.write(to: url)
                self.showToast(L10n.t("已导出 \(self.bookmarks.count) 条书签至 JSON", "Exported \(self.bookmarks.count) bookmarks to JSON"))
            } catch {
                self.showToast(L10n.t("导出失败：\(error.localizedDescription)", "Export failed: \(error.localizedDescription)"), kind: .error)
            }
        }
    }

    func importBookmarksJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.title = L10n.t("导入书签 JSON", "Import Bookmarks JSON")
        presentOpenPanel(panel) { [weak self] url in
            guard let self else { return }
            do {
                let data = try Data(contentsOf: url)
                let items = try BookmarkEngine.decodeJSON(data, maxPage: self.docInfo?.pageCount ?? 9999)
                self.pushUndoSnapshot()
                self.bookmarks = items
                self.syncBookmarksToStore()
                self.showToast(L10n.t("已从 JSON 导入 \(items.count) 条书签", "Imported \(items.count) bookmarks from JSON"))
            } catch {
                self.showToast(L10n.t("导入 JSON 失败：\(error.localizedDescription)", "Failed to import JSON: \(error.localizedDescription)"), kind: .error)
            }
        }
    }

    func saveBookmarksLosslessDialog() {
        guard let docId = docInfo?.docId, let entry = DocumentStore.shared.entry(for: docId) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let base = Self.safeExportBaseName(from: entry.url)
        panel.nameFieldStringValue = L10n.t("\(base)_书签.pdf", "\(base)_bookmarks.pdf")
        panel.title = L10n.t("无损保存书签至 PDF", "Save Bookmarks Losslessly to PDF")
        panel.prompt = L10n.t("导出 PDF", "Export PDF")
        presentSavePanel(panel) { [weak self] dest in
            guard let self else { return }
            let bms = self.bookmarks
            let src = entry.url
            let cdate = entry.creationDate
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                do {
                    try BookmarkEngine.saveBookmarks(sourceURL: src, destinationURL: dest, bookmarks: bms, preserveCreationDate: cdate)
                    DispatchQueue.main.async { [weak self] in
                        self?.showToast(L10n.t("书签已无损写回：\(dest.lastPathComponent)", "Saved bookmarks to \(dest.lastPathComponent)"))
                        NSWorkspace.shared.activateFileViewerSelecting([dest])
                    }
                } catch {
                    DispatchQueue.main.async { [weak self] in
                        self?.showToast(L10n.t("保存失败：\(error.localizedDescription)", "Save failed: \(error.localizedDescription)"), kind: .error)
                    }
                }
            }
        }
    }
}
