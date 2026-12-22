//
//  BatchRenameEngine.swift
//  FlowVision
//
//  Naming rules and file moves of the batch rename window.
//  Foundation only, so it can be compiled and tested without the app (see Tests/BatchRename).
//

import Foundation

// MARK: - 命名规则
// MARK: - Naming rules

enum BatchRenameElementKind: String, Codable, CaseIterable {
    case text
    case newExtension
    case currentName
    case preservedName
    case sequenceNumber
    case sequenceLetter
    case dateTime
    case metadata
    case folderName
    case substitution
}

enum BatchRenameLetterCase: String, Codable, CaseIterable {
    case original
    case lower
    case upper
}

enum BatchRenameDateSource: String, Codable, CaseIterable {
    case taken
    case created
    case modified
    case today
}

enum BatchRenameMetadataField: String, Codable, CaseIterable {
    case cameraMake
    case cameraModel
    case lens
    case iso
    case aperture
    case shutterSpeed
    case focalLength
    case width
    case height
}

enum BatchRenameSubstitutionSource: String, Codable, CaseIterable {
    case originalName
    case intermediateName
}

struct BatchRenameElement: Codable, Equatable {
    var kind: BatchRenameElementKind
    // 文本、新扩展名
    // Text and new extension
    var text = ""
    // 原文件名、保留的文件名、文件夹名、字母序号
    // Current name, preserved name, folder name and sequence letter
    var letterCase = BatchRenameLetterCase.original
    // 数字序号
    // Sequence number
    var start = 1
    var digits = 3
    // 字母序号
    // Sequence letter
    var startLetter = "a"
    // 日期时间
    // Date and time
    var dateSource = BatchRenameDateSource.taken
    var dateFormat = "yyyyMMdd"
    // 元数据
    // Metadata
    var field = BatchRenameMetadataField.cameraModel
    // 字符串替换
    // String substitution
    var find = ""
    var replacement = ""
    var source = BatchRenameSubstitutionSource.originalName
    var isRegex = false
    var ignoresCase = false
    var replacesAll = true

    init(_ kind: BatchRenameElementKind) {
        self.kind = kind
    }

    static let dateFormats = [
        "yyyyMMdd", "yyyy-MM-dd", "yyMMdd", "ddMMyyyy", "dd-MM-yyyy", "ddMMyy", "MMddyyyy",
        "yyyyMMdd_HHmmss", "yyyy-MM-dd_HH-mm-ss",
        "yyyy", "yy", "MM", "dd", "HHmmss", "HHmm", "HH", "mm", "ss",
    ]
}

enum BatchRenameDestination: String, Codable, CaseIterable {
    case sameFolder
    case move
    case copy
}

struct BatchRenameSettings: Codable, Equatable {
    var elements: [BatchRenameElement]
    var destination = BatchRenameDestination.sameFolder
    var preservesName = false
    var isWindowsCompatible = true

    static var standard: BatchRenameSettings {
        var separator = BatchRenameElement(.text)
        separator.text = "_"
        return BatchRenameSettings(elements: [BatchRenameElement(.dateTime), separator, BatchRenameElement(.sequenceNumber)])
    }

    var needsMetadata: Bool {
        elements.contains { $0.kind == .metadata || ($0.kind == .dateTime && $0.dateSource == .taken) || $0.kind == .preservedName }
    }
}

struct BatchRenameItem {
    var url: URL
    var isDirectory = false
    var created: Date?
    var modified: Date?
    // 以下由后台读取
    // The fields below are read in the background
    var taken: Date?
    var preservedName: String?
    var metadata: [BatchRenameMetadataField: String] = [:]
    // RAW文件旁的XMP附属文件，随之一起重命名
    // XMP sidecar next to a RAW file, renamed along with it
    var sidecar: URL?

    init(url: URL, isDirectory: Bool = false) {
        self.url = url
        self.isDirectory = isDirectory
    }

    var fileExtension: String { isDirectory ? "" : url.pathExtension }
    var baseName: String {
        fileExtension.isEmpty ? url.lastPathComponent : (url.lastPathComponent as NSString).deletingPathExtension
    }
}

enum BatchRenameProblem: Equatable {
    // 以下问题会阻止执行
    // These block the rename
    case emptyName
    case tooLong
    case duplicate
    case exists
    case insideSelectedFolder
    // 仅提示
    // Only a remark
    case noCaptureDate

    var isBlocking: Bool { self != .noCaptureDate }
}

struct BatchRenamePlanItem {
    var source: URL
    var target: URL
    // 不含扩展名的旧名称
    // Old name without extension
    var oldBaseName: String
    var sidecar: URL?
    var sidecarTarget: URL?
    var problem: BatchRenameProblem?
}

enum BatchRenameEngine {

    static func letters(at index: Int, start: String) -> String {
        // a...z, aa, ab...
        var value = 0
        for scalar in start.lowercased().unicodeScalars where scalar.value >= 97 && scalar.value <= 122 && value < 1_000_000 {
            value = value * 26 + Int(scalar.value) - 96
        }
        value = max(value, 1) + index
        var result = ""
        while value > 0 {
            value -= 1
            result = String(UnicodeScalar(UInt8(97 + value % 26))) + result
            value /= 26
        }
        return result
    }

    static func number(at index: Int, start: Int, digits: Int) -> String {
        // 超出位数时继续增加位数，而不是截断
        // Grows beyond the chosen digits instead of being cut off
        let text = String(max(start, 0) + index)
        return String(repeating: "0", count: max(0, digits - text.count)) + text
    }

    static func apply(_ letterCase: BatchRenameLetterCase, to text: String) -> String {
        switch letterCase {
        case .original: return text
        case .lower: return text.lowercased()
        case .upper: return text.uppercased()
        }
    }

    static func regex(for element: BatchRenameElement) -> NSRegularExpression? {
        guard !element.find.isEmpty else { return nil }
        let pattern = element.isRegex ? element.find : NSRegularExpression.escapedPattern(for: element.find)
        return try? NSRegularExpression(pattern: pattern, options: element.ignoresCase ? [.caseInsensitive] : [])
    }

    // 正则表达式无效
    // The regular expression cannot be parsed
    static func isInvalid(_ element: BatchRenameElement) -> Bool {
        element.kind == .substitution && element.isRegex && !element.find.isEmpty && regex(for: element) == nil
    }

    static func substitute(_ element: BatchRenameElement, regex: NSRegularExpression?, in text: String) -> String {
        guard let regex = regex else { return text }
        let template = element.isRegex ? element.replacement : NSRegularExpression.escapedTemplate(for: element.replacement)
        var range = NSRange(text.startIndex..., in: text)
        if !element.replacesAll {
            guard let first = regex.firstMatch(in: text, range: range) else { return text }
            let replaced = regex.replacementString(for: first, in: text, offset: 0, template: template)
            range = first.range
            return (text as NSString).replacingCharacters(in: range, with: replaced)
        }
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    static func sanitize(_ name: String, windows: Bool) -> String {
        var illegal = CharacterSet(charactersIn: "/:").union(.controlCharacters).union(.newlines)
        if windows { illegal.insert(charactersIn: "<>\"\\|?*") }
        return String(String.UnicodeScalarView(name.unicodeScalars.map { illegal.contains($0) ? "-" : $0 }))
    }

    private static let windowsReserved: Set<String> = {
        var names: Set<String> = ["con", "prn", "aux", "nul"]
        for i in 1...9 { names.insert("com\(i)"); names.insert("lpt\(i)") }
        return names
    }()

    // 每个文件的新文件名（含扩展名），以及是否缺少拍摄日期
    // New file name with extension for every item, and whether its capture date was missing
    static func newNames(for items: [BatchRenameItem], settings: BatchRenameSettings, now: Date = Date()) -> [(name: String, missedCaptureDate: Bool)] {
        let regexes = settings.elements.map { $0.kind == .substitution ? regex(for: $0) : nil }
        var formatters: [String: DateFormatter] = [:]
        for element in settings.elements where element.kind == .dateTime && formatters[element.dateFormat] == nil {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = element.dateFormat
            formatters[element.dateFormat] = formatter
        }

        return items.enumerated().map { index, item in
            var base = ""
            var ext = item.fileExtension
            var missed = false

            for (position, element) in settings.elements.enumerated() {
                switch element.kind {
                case .text:
                    base += element.text
                case .newExtension:
                    // 只改名称，不转换格式
                    // Only the name changes, the format is not converted
                    if !item.isDirectory {
                        let new = element.text.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                        ext = apply(element.letterCase, to: new.isEmpty ? ext : new)
                    }
                case .currentName:
                    base += apply(element.letterCase, to: item.baseName)
                case .preservedName:
                    base += apply(element.letterCase, to: item.preservedName ?? item.baseName)
                case .sequenceNumber:
                    base += number(at: index, start: element.start, digits: element.digits)
                case .sequenceLetter:
                    let text = letters(at: index, start: element.startLetter)
                    base += element.letterCase == .upper ? text.uppercased() : text
                case .dateTime:
                    var date: Date?
                    switch element.dateSource {
                    case .taken:
                        date = item.taken
                        if date == nil {
                            missed = true
                            // 复制的文件创建日期较新，取较早的日期
                            // A copied file has a new creation date, so take the earlier of the two
                            date = [item.created, item.modified].compactMap { $0 }.min()
                        }
                    case .created: date = item.created ?? item.modified
                    case .modified: date = item.modified
                    case .today: date = now
                    }
                    if let date = date { base += formatters[element.dateFormat]?.string(from: date) ?? "" }
                case .metadata:
                    base += item.metadata[element.field] ?? ""
                case .folderName:
                    base += apply(element.letterCase, to: item.url.deletingLastPathComponent().lastPathComponent)
                case .substitution:
                    switch element.source {
                    case .originalName:
                        base += substitute(element, regex: regexes[position], in: item.baseName)
                    case .intermediateName:
                        base = substitute(element, regex: regexes[position], in: base)
                    }
                }
            }

            base = sanitize(base, windows: settings.isWindowsCompatible)
            ext = sanitize(ext, windows: settings.isWindowsCompatible)
            base = base.trimmingCharacters(in: .whitespaces)
            // 避免生成隐藏文件
            // Never turn a visible file into a hidden one
            if !item.baseName.hasPrefix(".") {
                while base.hasPrefix(".") { base.removeFirst() }
            }
            if settings.isWindowsCompatible {
                if ext.isEmpty { while base.hasSuffix(".") || base.hasSuffix(" ") { base.removeLast() } }
                if windowsReserved.contains(base.lowercased()) { base += "_" }
            }
            return (base.isEmpty ? "" : (ext.isEmpty ? base : base + "." + ext), missed)
        }
    }

    // 不区分大小写及Unicode组合形式的比较键
    // Key that ignores letter case and Unicode composition, like the default macOS file system
    static func key(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased()
    }

    static func plan(items: [BatchRenameItem], settings: BatchRenameSettings, destinationFolder: URL?, now: Date = Date()) -> [BatchRenamePlanItem] {
        let names = newNames(for: items, settings: settings, now: now)
        var plan: [BatchRenamePlanItem] = []
        for (item, new) in zip(items, names) {
            let folder = settings.destination == .sameFolder ? item.url.deletingLastPathComponent() : (destinationFolder ?? item.url.deletingLastPathComponent())
            guard !new.name.isEmpty else {
                plan.append(BatchRenamePlanItem(source: item.url, target: item.url, oldBaseName: item.baseName, problem: .emptyName))
                continue
            }
            var entry = BatchRenamePlanItem(source: item.url, target: folder.appendingPathComponent(new.name, isDirectory: item.isDirectory), oldBaseName: item.baseName)
            if let sidecar = item.sidecar {
                let base = (new.name as NSString).deletingPathExtension
                entry.sidecar = sidecar
                entry.sidecarTarget = folder.appendingPathComponent(base + "." + sidecar.pathExtension)
            }
            if new.name.utf8.count > 255 {
                entry.problem = .tooLong
            } else if new.missedCaptureDate {
                entry.problem = .noCaptureDate
            }
            plan.append(entry)
        }

        // 冲突检查
        // Conflict check
        var counts: [String: Int] = [:]
        for entry in plan where entry.problem != .emptyName {
            counts[key(entry.target.path), default: 0] += 1
            if let sidecar = entry.sidecarTarget { counts[key(sidecar.path), default: 0] += 1 }
        }
        // 移动或原地重命名时，源文件会腾出名称；复制时不会
        // Sources free up their names when renaming or moving, but not when copying
        var freed = Set<String>()
        if settings.destination != .copy {
            for item in items {
                freed.insert(key(item.url.path))
                if let sidecar = item.sidecar { freed.insert(key(sidecar.path)) }
            }
        }
        var listings: [String: Set<String>] = [:]
        func exists(_ target: URL) -> Bool {
            let folder = target.deletingLastPathComponent().path
            if listings[folder] == nil {
                listings[folder] = Set((try? FileManager.default.contentsOfDirectory(atPath: folder))?.map(key) ?? [])
            }
            return listings[folder]!.contains(key(target.lastPathComponent)) && !freed.contains(key(target.path))
        }
        let folders = items.filter { $0.isDirectory }.map { key($0.url.path) + "/" }
        for i in plan.indices where !(plan[i].problem?.isBlocking ?? false) {
            let targets = [plan[i].target, plan[i].sidecarTarget].compactMap { $0 }
            if folders.contains(where: { folder in key(plan[i].source.path).hasPrefix(folder) || targets.contains { key($0.path).hasPrefix(folder) } }) {
                plan[i].problem = .insideSelectedFolder
            } else if targets.contains(where: { counts[key($0.path)]! > 1 }) {
                plan[i].problem = .duplicate
            } else if targets.contains(where: exists) {
                plan[i].problem = .exists
            }
        }
        return plan
    }

    // MARK: - 执行
    // MARK: - Carrying out

    struct Failure: Error {
        var file: URL
        var underlying: Error
        // 回滚失败、仍为临时名称的文件
        // Files that could not be put back, with the place they are at now
        var stranded: [(original: URL, current: URL)]
    }

    typealias FileAction = (_ source: URL, _ target: URL) throws -> Void

    static func fileExists(_ url: URL) -> Bool {
        // 包括失效的符号链接
        // Also true for a broken symbolic link
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    // 若文件的旧名称正是本批中某个新名称，先改为临时名称让位；其余直接改名。
    // 任何一步失败都会全部还原，且绝不覆盖已有文件
    // A file whose old name is a new name within this batch first steps aside to a temporary name; the others move directly.
    // Any failure puts everything back, and an existing file is never overwritten.
    static func move(_ pairs: [(source: URL, target: URL)], using action: FileAction) throws {
        var journal: [(original: URL, current: URL)] = []

        func rollback(_ file: URL, _ error: Error) -> Failure {
            // 先退回临时名称，避免互换名称时相互阻挡
            // Back to temporary names first, so files that swapped names do not block each other
            var stranded: [(original: URL, current: URL)] = []
            var parked: [(original: URL, current: URL)] = []
            for entry in journal.reversed() where entry.current != entry.original {
                if entry.current.lastPathComponent.hasPrefix(temporaryPrefix) {
                    parked.append(entry)
                    continue
                }
                let temporary = temporaryURL(in: entry.original.deletingLastPathComponent())
                do {
                    try action(entry.current, temporary)
                    parked.append((entry.original, temporary))
                } catch {
                    stranded.append(entry)
                }
            }
            for entry in parked {
                do {
                    guard !fileExists(entry.original) else { throw CocoaError(.fileWriteFileExists) }
                    try action(entry.current, entry.original)
                } catch {
                    stranded.append(entry)
                }
            }
            return Failure(file: file, underlying: error, stranded: stranded)
        }

        let wanted = Set(pairs.map { key($0.target.path) })
        for pair in pairs {
            guard wanted.contains(key(pair.source.path)) else {
                journal.append((pair.source, pair.source))
                continue
            }
            let temporary = temporaryURL(in: pair.source.deletingLastPathComponent())
            do {
                try action(pair.source, temporary)
                journal.append((pair.source, temporary))
            } catch {
                throw rollback(pair.source, error)
            }
        }
        for (index, pair) in pairs.enumerated() {
            do {
                guard !fileExists(pair.target) else { throw CocoaError(.fileWriteFileExists) }
                try action(journal[index].current, pair.target)
                journal[index].current = pair.target
            } catch {
                throw rollback(pair.source, error)
            }
        }
    }

    // 复制；失败时删除本次已生成的副本，原文件不受影响
    // Copy. On failure the copies made so far are removed again; the originals are never touched.
    static func copy(_ pairs: [(source: URL, target: URL)], using action: FileAction, removing remove: (URL) throws -> Void) throws {
        var made: [URL] = []
        for pair in pairs {
            do {
                guard !fileExists(pair.target) else { throw CocoaError(.fileWriteFileExists) }
                try action(pair.source, pair.target)
                made.append(pair.target)
            } catch {
                for url in made { try? remove(url) }
                throw Failure(file: pair.source, underlying: error, stranded: [])
            }
        }
    }

    static let temporaryPrefix = "temp_rename_"

    private static func temporaryURL(in folder: URL) -> URL {
        folder.appendingPathComponent(temporaryPrefix + UUID().uuidString)
    }

    // 计划中需要执行的文件操作；名称未变的文件跳过
    // The file actions of a plan; files that keep their name are left out
    static func pairs(of plan: [BatchRenamePlanItem]) -> [(source: URL, target: URL)] {
        var pairs: [(source: URL, target: URL)] = []
        for entry in plan {
            if entry.source.path != entry.target.path { pairs.append((entry.source, entry.target)) }
            if let sidecar = entry.sidecar, let target = entry.sidecarTarget, sidecar.path != target.path { pairs.append((sidecar, target)) }
        }
        return pairs
    }

    // MARK: - CSV

    static func csv(_ plan: [BatchRenamePlanItem], header: [String]) -> String {
        func field(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let rows = [header] + plan.map { [$0.source.path, $0.target.path] }
        return rows.map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }
}
