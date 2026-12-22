//
//  BatchRename.swift
//  FlowVision
//

import Foundation
import Cocoa

// 最近一次批量重命名，用于撤销（仅在应用运行期间有效）
// The last batch rename, so it can be undone while the app is still running
enum BatchRenameHistory {
    static var last: [(source: URL, target: URL)] = []
}

extension ViewController {

    @discardableResult
    func handleBatchRename(urls: [URL]) -> Bool {
        guard !urls.isEmpty, NSApp.modalWindow == nil else { return false }

        let controller = BatchRenameWindowController(urls: urls) { [weak self] plan, settings, progress, completion in
            self?.performBatchRename(plan, settings: settings, progress: progress, completion: completion)
        }

        let isDone = controller.runModal(over: view.window)
        if isDone {
            refreshAfterBatchRename()
        }
        return isDone
    }

    private func performBatchRename(_ plan: [BatchRenamePlanItem], settings: BatchRenameSettings, progress: @escaping (Int, Int) -> Void, completion: @escaping (BatchRenameEngine.Failure?) -> Void) {
        let pairs = BatchRenameEngine.pairs(of: plan)
        let isCopy = settings.destination == .copy
        let sampleNames = plan.prefix(3).map { $0.source.lastPathComponent }.joined(separator: ", ") + (plan.count > 3 ? "..." : "")
        globalVar.operationLogs.append("[Rename] \(sampleNames) -> \(plan.first?.target.lastPathComponent ?? "")...")

        // 在文件操作期间抑制文件系统监控触发的刷新，操作完成后主动刷新
        // Suppress FS watcher refreshes during file operations, refresh explicitly after completion
        publicVar.isInFileOperation = true
        runFileActions(pairs, isCopy: isCopy, progress: progress) { [weak self] failure in
            self?.publicVar.isInFileOperation = false
            if failure == nil {
                if settings.preservesName {
                    for entry in plan where entry.source.path != entry.target.path {
                        BatchRenameMetadataReader.storeName(entry.oldBaseName, on: entry.target)
                    }
                }
                if !isCopy { BatchRenameHistory.last = pairs }
            }
            completion(failure)
        }
    }

    private func runFileActions(_ pairs: [(source: URL, target: URL)], isCopy: Bool, progress: @escaping (Int, Int) -> Void, completion: @escaping (BatchRenameEngine.Failure?) -> Void) {
        let state = FileOperationState()
        DispatchQueue.global(qos: .userInitiated).async {
            var failure: BatchRenameEngine.Failure?
            var done = 0
            let total = pairs.count
            func report(_ target: URL) {
                guard !target.lastPathComponent.hasPrefix(BatchRenameEngine.temporaryPrefix) else { return }
                done += 1
                let count = min(done, total)
                if isCopy || count % 25 == 0 { performOnMain { progress(count, total) } }
            }
            do {
                if isCopy {
                    try BatchRenameEngine.copy(pairs, using: { source, target in
                        try state.copyItem(at: source, to: target)
                        report(target)
                    }, removing: { try state.removeItem(at: $0) })
                } else {
                    try BatchRenameEngine.move(pairs, using: { source, target in
                        try state.moveItem(at: source, to: target)
                        report(target)
                    })
                }
            } catch let error as BatchRenameEngine.Failure {
                failure = error
                log("Batch rename failed: \(error.underlying)", level: .error)
            } catch {
                failure = BatchRenameEngine.Failure(file: pairs[0].source, underlying: error, stranded: [])
            }
            let result = failure
            performOnMain {
                state.updateIndex()
                completion(result)
            }
        }
    }

    func undoBatchRename() {
        let pairs = BatchRenameHistory.last
        guard !pairs.isEmpty, !publicVar.isInFileOperation else { return }

        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Undo the last batch rename?", comment: "撤销上次批量重命名？")
        alert.informativeText = String(format: NSLocalizedString("%d files get their old name back.", comment: "文件将恢复原名"), pairs.count)
        alert.addButton(withTitle: NSLocalizedString("Undo", comment: "撤销"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        BatchRenameHistory.last = []
        publicVar.isInFileOperation = true
        runFileActions(pairs.map { ($0.target, $0.source) }, isCopy: false, progress: { _, _ in }) { [weak self] failure in
            self?.publicVar.isInFileOperation = false
            if let failure = failure {
                BatchRenameHistory.last = pairs
                BatchRenameWindowController.showFailure(failure)
            }
            self?.refreshAfterBatchRename()
        }
    }

    private func refreshAfterBatchRename() {
        var ifRefresh = true
        fileDB.lock()
        let curFolder = fileDB.curFolder
        if publicVar.isRecursiveMode || curFolder.hasPrefix("file:///VirtualFinderTagsFolder") {
            ifRefresh = fileDB.db[SortKeyDir(curFolder)]?.files.count ?? 0 <= RESET_VIEW_FILE_NUM_THRESHOLD
        }
        fileDB.unlock()
        if ifRefresh {
            scheduledRefresh()
        }
    }
}
