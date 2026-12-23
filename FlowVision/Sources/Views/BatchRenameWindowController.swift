//
//  BatchRenameWindowController.swift
//  FlowVision
//

import Foundation
import Cocoa
import AVFoundation

// MARK: - 元数据读取
// MARK: - Reading metadata

enum BatchRenameMetadataReader {

    private static let preservedNameAttribute = "foldervision.originalName"

    static func makeItem(url: URL) -> BatchRenameItem {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .creationDateKey, .contentModificationDateKey])
        // 包（如.photoslibrary）的扩展名必须保留，因此按文件处理
        // A package keeps its extension, so it is treated like a file
        var item = BatchRenameItem(url: url, isDirectory: (values?.isDirectory ?? false) && !(values?.isPackage ?? false))
        item.created = values?.creationDate
        item.modified = values?.contentModificationDate
        return item
    }

    // 只有RAW文件使用XMP附属文件；其他格式将XMP写在文件内
    // Only RAW files use XMP sidecars; other formats carry the XMP inside the file
    static func attachSidecars(to items: inout [BatchRenameItem]) {
        let selected = Set(items.map { BatchRenameEngine.key($0.url.path) })
        var listings: [URL: [String: String]] = [:]
        var claimed = Set<String>()
        for i in items.indices where !items[i].isDirectory && globalVar.HandledRawExtensions.contains(items[i].fileExtension.lowercased()) {
            let folder = items[i].url.deletingLastPathComponent()
            if listings[folder] == nil {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
                listings[folder] = Dictionary(names.filter { $0.lowercased().hasSuffix(".xmp") }.map { (BatchRenameEngine.key($0), $0) }, uniquingKeysWith: { first, _ in first })
            }
            guard let name = listings[folder]?[BatchRenameEngine.key(items[i].baseName + ".xmp")] else { continue }
            let sidecar = folder.appendingPathComponent(name)
            let key = BatchRenameEngine.key(sidecar.path)
            if !selected.contains(key) && claimed.insert(key).inserted {
                items[i].sidecar = sidecar
            }
        }
    }

    static func readMetadata(into item: inout BatchRenameItem) {
        item.preservedName = storedName(of: item.url)
        guard !item.isDirectory else { return }
        let ext = item.fileExtension.lowercased()

        if globalVar.HandledVideoExtensions.contains(ext), isNotFalseTsVideoFile(item.url) {
            if let (width, height, date) = getVideoResolutionAndDateFFmpeg(for: item.url) {
                if width > 0 && height > 0 {
                    item.metadata[.width] = String(width)
                    item.metadata[.height] = String(height)
                }
                item.taken = date
            }
            if item.taken == nil {
                item.taken = AVURLAsset(url: item.url).creationDate?.dateValue
            }
            return
        }

        guard globalVar.HandledImageAndRawExtensions.contains(ext),
              let source = CGImageSourceCreateWithURL(item.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return }
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]

        let dateText = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String
            ?? exif[kCGImagePropertyExifDateTimeDigitized as String] as? String
            ?? tiff[kCGImagePropertyTIFFDateTime as String] as? String
        if let dateText = dateText { item.taken = exifDateFormatter.date(from: dateText) }

        func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }
        func short(_ value: Double) -> String { String(format: "%g", (value * 10).rounded() / 10) }
        func text(_ value: Any?) -> String? {
            guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        item.metadata[.cameraMake] = text(tiff[kCGImagePropertyTIFFMake as String])
        item.metadata[.cameraModel] = text(tiff[kCGImagePropertyTIFFModel as String])
        item.metadata[.lens] = text(exif[kCGImagePropertyExifLensModel as String])
        if let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first { item.metadata[.iso] = iso.stringValue }
        if let aperture = number(exif[kCGImagePropertyExifFNumber as String]) { item.metadata[.aperture] = "f" + short(aperture) }
        if let time = number(exif[kCGImagePropertyExifExposureTime as String]), time > 0 {
            item.metadata[.shutterSpeed] = time < 0.3 ? "1-\(Int((1 / time).rounded()))s" : short(time) + "s"
        }
        if let length = number(exif[kCGImagePropertyExifFocalLength as String]) { item.metadata[.focalLength] = short(length) + "mm" }
        if let width = number(properties[kCGImagePropertyPixelWidth as String]) { item.metadata[.width] = String(Int(width)) }
        if let height = number(properties[kCGImagePropertyPixelHeight as String]) { item.metadata[.height] = String(Int(height)) }

        // Adobe Bridge保留的文件名
        // The name preserved by Adobe Bridge
        if item.preservedName == nil,
           let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
           let name = CGImageMetadataCopyStringValueWithPath(metadata, nil, "xmpMM:PreservedFileName" as CFString) as String?,
           !name.isEmpty {
            item.preservedName = (name as NSString).deletingPathExtension
        }
    }

    private static let exifDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter
    }()

    // 保存在扩展属性中，不改动文件内容
    // Kept in an extended attribute, so the content of the photo or video is not touched
    static func storeName(_ name: String, on url: URL) {
        let data = Array(name.utf8)
        if setxattr(url.path, preservedNameAttribute, data, data.count, 0, XATTR_NOFOLLOW) != 0 {
            log("Failed to remember the file name of \(url.lastPathComponent): errno \(errno)", level: .warn)
            return
        }
        for attribute in legacyNameAttributes(of: url) {
            removexattr(url.path, attribute, XATTR_NOFOLLOW)
        }
    }

    private static func storedName(of url: URL) -> String? {
        for attribute in [preservedNameAttribute] + legacyNameAttributes(of: url) {
            let size = getxattr(url.path, attribute, nil, 0, 0, XATTR_NOFOLLOW)
            guard size > 0 else { continue }
            var data = [UInt8](repeating: 0, count: size)
            let count = getxattr(url.path, attribute, &data, size, 0, XATTR_NOFOLLOW)
            guard count > 0 else { continue }
            return String(decoding: data.prefix(count), as: UTF8.self)
        }
        return nil
    }

    // 早期版本使用较长的属性名，仍可读取
    // Early versions used a longer attribute name, which can still be read
    private static func legacyNameAttributes(of url: URL) -> [String] {
        let size = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return [] }
        var data = [CChar](repeating: 0, count: size)
        let count = listxattr(url.path, &data, size, XATTR_NOFOLLOW)
        guard count > 0 else { return [] }
        return data.prefix(count).split(separator: 0)
            .map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
            .filter { $0.hasSuffix(".FolderVision.originalName") }
    }
}

// MARK: - 预设
// MARK: - Presets

struct BatchRenamePreset: Codable {
    var name: String
    var settings: BatchRenameSettings
}

enum BatchRenameStore {
    private static let settingsKey = "batchRenameLastSettings"
    private static let presetsKey = "batchRenamePresets"

    static var lastSettings: BatchRenameSettings {
        get { read(settingsKey) ?? .standard }
        set { write(newValue, settingsKey) }
    }

    static var presets: [BatchRenamePreset] {
        get { read(presetsKey) ?? [] }
        set { write(newValue, presetsKey) }
    }

    private static func read<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private static func write<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }
}

// 模态窗口期间也会在主线程执行
// Runs on the main thread, also while a modal window is open
func performOnMain(_ block: @escaping () -> Void) {
    RunLoop.main.perform(inModes: [.common, .modalPanel], block: block)
    CFRunLoopWakeUp(CFRunLoopGetMain())
}

// MARK: - 控件
// MARK: - Controls

private class ClosurePopUp: NSPopUpButton {
    private var onChange: ((Int) -> Void)?

    convenience init(_ titles: [String], selected: Int, onChange: @escaping (Int) -> Void) {
        self.init(frame: .zero, pullsDown: false)
        // 逐项添加：addItems会合并同名项
        // Added one by one, because addItems merges items with the same title
        for title in titles { menu?.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: "")) }
        selectItem(at: selected)
        self.onChange = onChange
        target = self
        action = #selector(changed)
    }

    @objc private func changed() { onChange?(indexOfSelectedItem) }
}

private class ClosureButton: NSButton {
    private var onClick: ((NSButton) -> Void)?

    convenience init(title: String, onClick: @escaping (NSButton) -> Void) {
        self.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        self.onClick = onClick
        target = self
        action = #selector(clicked)
    }

    convenience init(checkbox title: String, isOn: Bool, onClick: @escaping (Bool) -> Void) {
        self.init(frame: .zero)
        setButtonType(.switch)
        self.title = title
        state = isOn ? .on : .off
        self.onClick = { onClick($0.state == .on) }
        target = self
        action = #selector(clicked)
    }

    @objc private func clicked() { onClick?(self) }
}

private class ClosureTextField: NSTextField, NSTextFieldDelegate {
    private var onChange: ((String) -> Void)?

    convenience init(_ text: String, placeholder: String, width: CGFloat, onChange: @escaping (String) -> Void) {
        self.init(frame: .zero)
        stringValue = text
        placeholderString = placeholder
        usesSingleLineMode = true
        cell?.isScrollable = true
        cell?.wraps = false
        self.onChange = onChange
        delegate = self
        widthAnchor.constraint(equalToConstant: width).isActive = true
    }

    func controlTextDidChange(_ obj: Notification) { onChange?(stringValue) }
}

private class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - 窗口
// MARK: - Window

final class BatchRenameWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {

    // 在后台执行；进度与完成回调均在主线程
    // Runs in the background; progress and completion are called on the main thread
    typealias Performer = (_ plan: [BatchRenamePlanItem], _ settings: BatchRenameSettings, _ progress: @escaping (Int, Int) -> Void, _ completion: @escaping (BatchRenameEngine.Failure?) -> Void) -> Void

    private final class CancelFlag {
        private let lock = NSLock()
        private var value = false
        var isCancelled: Bool {
            get { lock.lock(); defer { lock.unlock() }; return value }
            set { lock.lock(); value = newValue; lock.unlock() }
        }
    }

    private var items: [BatchRenameItem]
    private let performer: Performer
    private var settings = BatchRenameStore.lastSettings
    private var destinationFolder: URL?
    private var plan: [BatchRenamePlanItem] = []
    private var isMetadataLoaded = false
    private var isMetadataLoading = false
    private var isBusy = false
    private let cancelFlag = CancelFlag()
    private var didSucceed = false

    private let presetPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let deletePresetButton = NSButton(title: NSLocalizedString("Delete", comment: "删除"), target: nil, action: nil)
    private let destinationPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let folderButton = NSButton(title: NSLocalizedString("Choose Folder…", comment: "选择文件夹"), target: nil, action: nil)
    private let folderLabel = NSTextField(labelWithString: "")
    private let elementsStack = NSStackView()
    private let elementsScrollView = NSScrollView()
    private let preserveCheckbox = NSButton(checkboxWithTitle: NSLocalizedString("Remember the current filename in the file's attributes", comment: "在文件属性中保留当前文件名"), target: nil, action: nil)
    private let windowsCheckbox = NSButton(checkboxWithTitle: NSLocalizedString("Compatible with Windows", comment: "兼容Windows"), target: nil, action: nil)
    private let tableView = NSTableView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let exportButton = NSButton(title: NSLocalizedString("Export to CSV…", comment: "导出CSV"), target: nil, action: nil)
    private let cancelButton = NSButton(title: NSLocalizedString("Cancel", comment: "取消"), target: nil, action: nil)
    private let renameButton = NSButton(title: NSLocalizedString("Rename", comment: "重命名"), target: nil, action: nil)

    init(urls: [URL], performer: @escaping Performer) {
        items = urls.map { BatchRenameMetadataReader.makeItem(url: $0) }
        BatchRenameMetadataReader.attachSidecars(to: &items)
        self.performer = performer
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 680), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = String(format: NSLocalizedString("Batch Rename (%d items)", comment: "批量重命名"), urls.count)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 860, height: 580)
        super.init(window: window)
        window.delegate = self
        buildInterface()
        showSettings()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // 返回是否已执行
    // Returns whether the files were renamed
    func runModal(over parent: NSWindow?) -> Bool {
        guard let window = window else { return false }
        if let parent = parent {
            let x = parent.frame.midX - window.frame.width / 2
            let y = parent.frame.midY - window.frame.height / 2
            window.setFrameOrigin(NSPoint(x: x, y: y))
        } else {
            window.center()
        }
        NSApp.runModal(for: window)
        cancelFlag.isCancelled = true
        window.orderOut(nil)
        return didSucceed
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !isBusy { NSApp.stopModal() }
        return false
    }

    // MARK: 界面
    // MARK: Interface

    private func heading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        return label
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        return stack
    }

    private func buildInterface() {
        guard let content = window?.contentView else { return }

        presetPopUp.target = self
        presetPopUp.action = #selector(presetChosen)
        deletePresetButton.target = self
        deletePresetButton.action = #selector(deletePreset)
        let savePresetButton = NSButton(title: NSLocalizedString("Save Preset…", comment: "保存预设"), target: self, action: #selector(savePreset))
        let presetRow = row([heading(NSLocalizedString("Preset:", comment: "预设")), presetPopUp, savePresetButton, deletePresetButton])

        destinationPopUp.addItems(withTitles: [
            NSLocalizedString("Rename in same folder", comment: "在同一文件夹中重命名"),
            NSLocalizedString("Move to other folder", comment: "移动到其他文件夹"),
            NSLocalizedString("Copy to other folder", comment: "复制到其他文件夹"),
        ])
        destinationPopUp.target = self
        destinationPopUp.action = #selector(destinationChanged)
        folderButton.target = self
        folderButton.action = #selector(chooseFolder)
        folderLabel.lineBreakMode = .byTruncatingMiddle
        folderLabel.textColor = .secondaryLabelColor
        folderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let destinationRow = row([heading(NSLocalizedString("Destination:", comment: "目标位置")), destinationPopUp, folderButton, folderLabel])

        elementsStack.orientation = .vertical
        elementsStack.alignment = .leading
        elementsStack.spacing = 8
        elementsStack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        elementsStack.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(elementsStack)
        elementsScrollView.documentView = document
        elementsScrollView.hasVerticalScroller = true
        elementsScrollView.autohidesScrollers = true
        elementsScrollView.borderType = .lineBorder
        elementsScrollView.drawsBackground = false
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: elementsScrollView.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: elementsScrollView.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: elementsScrollView.contentView.widthAnchor),
            elementsStack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            elementsStack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            elementsStack.topAnchor.constraint(equalTo: document.topAnchor),
            elementsStack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            elementsScrollView.heightAnchor.constraint(equalToConstant: 200),
        ])

        preserveCheckbox.target = self
        preserveCheckbox.action = #selector(optionChanged)
        windowsCheckbox.target = self
        windowsCheckbox.action = #selector(optionChanged)
        let optionRow = row([preserveCheckbox, windowsCheckbox])
        optionRow.spacing = 20

        for (id, title, width) in [
            ("old", NSLocalizedString("Current filename", comment: "当前文件名"), 240.0),
            ("new", NSLocalizedString("New filename", comment: "新文件名"), 275.0),
            ("note", NSLocalizedString("Remark", comment: "备注"), 325.0),
        ] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = CGFloat(width)
            column.minWidth = 80
            tableView.addTableColumn(column)
        }
        tableView.dataSource = self
        tableView.delegate = self
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.rowHeight = 20
        let tableScrollView = NSScrollView()
        tableScrollView.documentView = tableView
        tableScrollView.hasVerticalScroller = true
        tableScrollView.borderType = .lineBorder
        tableScrollView.setContentHuggingPriority(.defaultLow, for: .vertical)
        tableScrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

        exportButton.target = self
        exportButton.action = #selector(exportCSV)
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        cancelButton.keyEquivalent = "\u{1b}"
        renameButton.target = self
        renameButton.action = #selector(performRename)
        renameButton.keyEquivalent = "\r"
        statusLabel.maximumNumberOfLines = 2
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let footer = row([exportButton, statusLabel])
        // 取消和重命名按钮靠右
        // Cancel and rename sit on the right
        footer.setViews([cancelButton, renameButton], in: .trailing)

        let main = NSStackView(views: [
            presetRow, destinationRow,
            heading(NSLocalizedString("New filenames", comment: "新文件名")), elementsScrollView,
            optionRow,
            heading(NSLocalizedString("Preview", comment: "预览")), tableScrollView,
            footer,
        ])
        main.orientation = .vertical
        main.alignment = .leading
        main.spacing = 10
        main.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(main)
        var constraints = [
            main.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            main.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            main.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            main.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ]
        for view in [destinationRow, elementsScrollView, tableScrollView, footer] as [NSView] {
            constraints.append(view.widthAnchor.constraint(equalTo: main.widthAnchor))
        }
        NSLayoutConstraint.activate(constraints)
    }

    // 将设置显示到界面上
    // Shows the settings in the controls
    private func showSettings() {
        destinationPopUp.selectItem(at: BatchRenameDestination.allCases.firstIndex(of: settings.destination) ?? 0)
        preserveCheckbox.state = settings.preservesName ? .on : .off
        windowsCheckbox.state = settings.isWindowsCompatible ? .on : .off
        reloadPresets()
        rebuildElements()
        updatePreview()
    }

    private func reloadPresets() {
        let presets = BatchRenameStore.presets
        presetPopUp.removeAllItems()
        presetPopUp.menu?.addItem(NSMenuItem(title: NSLocalizedString("Custom", comment: "自定义"), action: nil, keyEquivalent: ""))
        for preset in presets { presetPopUp.menu?.addItem(NSMenuItem(title: preset.name, action: nil, keyEquivalent: "")) }
        presetPopUp.selectItem(at: (presets.firstIndex { $0.settings == settings } ?? -1) + 1)
        deletePresetButton.isEnabled = presetPopUp.indexOfSelectedItem > 0
    }

    private func rebuildElements() {
        for view in elementsStack.arrangedSubviews { view.removeFromSuperview() }
        for index in settings.elements.indices {
            elementsStack.addArrangedSubview(elementRow(index))
        }
    }

    private func change(_ index: Int, rebuild: Bool = false, _ update: (inout BatchRenameElement) -> Void) {
        guard settings.elements.indices.contains(index) else { return }
        update(&settings.elements[index])
        settingsChanged(rebuild: rebuild)
    }

    private func settingsChanged(rebuild: Bool) {
        if rebuild {
            // 等当前控件的动作结束后再移除它
            // Wait until the control that sent this action is done before removing it
            performOnMain { [weak self] in self?.rebuildElements() }
        }
        presetPopUp.selectItem(at: (BatchRenameStore.presets.firstIndex { $0.settings == settings } ?? -1) + 1)
        deletePresetButton.isEnabled = presetPopUp.indexOfSelectedItem > 0
        updatePreview()
    }

    private func label(_ text: String) -> NSTextField { NSTextField(labelWithString: text) }

    private func popUp<T: CaseIterable & Equatable>(_ selected: T, _ title: (T) -> String, _ onChange: @escaping (T) -> Void) -> NSPopUpButton {
        let all = Array(T.allCases)
        return ClosurePopUp(all.map(title), selected: all.firstIndex(of: selected) ?? 0) { onChange(all[$0]) }
    }

    private func casePopUp(_ index: Int) -> NSPopUpButton {
        popUp(settings.elements[index].letterCase, Self.title) { [weak self] value in self?.change(index) { $0.letterCase = value } }
    }

    private func elementRow(_ index: Int) -> NSView {
        let element = settings.elements[index]
        var controls: [NSView] = [
            popUp(element.kind, Self.title) { [weak self] kind in
                self?.change(index, rebuild: true) { $0 = BatchRenameElement(kind) }
            }
        ]
        var secondLine: [NSView] = []

        switch element.kind {
        case .text:
            controls.append(ClosureTextField(element.text, placeholder: NSLocalizedString("Text", comment: "文本"), width: 300) { [weak self] text in
                self?.change(index) { $0.text = text }
            })
        case .newExtension:
            controls.append(ClosureTextField(element.text, placeholder: "jpg", width: 80) { [weak self] text in
                self?.change(index) { $0.text = text }
            })
            controls.append(casePopUp(index))
        case .currentName, .preservedName, .folderName:
            controls.append(casePopUp(index))
        case .sequenceNumber:
            controls.append(label(NSLocalizedString("Start at:", comment: "起始值")))
            controls.append(ClosureTextField(String(element.start), placeholder: "1", width: 70) { [weak self] text in
                self?.change(index) { $0.start = min(max(Int(text) ?? 1, 0), 999_999_999) }
            })
            controls.append(label(NSLocalizedString("Digits:", comment: "位数")))
            controls.append(ClosurePopUp((1...6).map { BatchRenameEngine.number(at: 0, start: 1, digits: $0) }, selected: min(max(element.digits, 1), 6) - 1) { [weak self] choice in
                self?.change(index) { $0.digits = choice + 1 }
            })
        case .sequenceLetter:
            controls.append(label(NSLocalizedString("Start at:", comment: "起始值")))
            controls.append(ClosureTextField(element.startLetter, placeholder: "a", width: 60) { [weak self] text in
                self?.change(index) { $0.startLetter = text }
            })
            let cases: [BatchRenameLetterCase] = [.lower, .upper]
            controls.append(ClosurePopUp(cases.map(Self.title), selected: element.letterCase == .upper ? 1 : 0) { [weak self] choice in
                self?.change(index) { $0.letterCase = cases[choice] }
            })
        case .dateTime:
            controls.append(popUp(element.dateSource, Self.title) { [weak self] value in self?.change(index) { $0.dateSource = value } })
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            let titles = BatchRenameElement.dateFormats.map { format -> String in
                formatter.dateFormat = format
                return "\(format)  (\(formatter.string(from: Date())))"
            }
            controls.append(ClosurePopUp(titles, selected: BatchRenameElement.dateFormats.firstIndex(of: element.dateFormat) ?? 0) { [weak self] choice in
                self?.change(index) { $0.dateFormat = BatchRenameElement.dateFormats[choice] }
            })
        case .metadata:
            controls.append(popUp(element.field, Self.title) { [weak self] value in self?.change(index) { $0.field = value } })
        case .substitution:
            controls.append(popUp(element.source, Self.title) { [weak self] value in self?.change(index) { $0.source = value } })
            controls.append(ClosureTextField(element.find, placeholder: NSLocalizedString("Find", comment: "查找"), width: 130) { [weak self] text in
                self?.change(index) { $0.find = text }
            })
            controls.append(ClosureTextField(element.replacement, placeholder: NSLocalizedString("Replace with", comment: "替换为"), width: 130) { [weak self] text in
                self?.change(index) { $0.replacement = text }
            })
            secondLine = [
                ClosureButton(checkbox: NSLocalizedString("Replace all", comment: "全部替换"), isOn: element.replacesAll) { [weak self] on in self?.change(index) { $0.replacesAll = on } },
                ClosureButton(checkbox: NSLocalizedString("Ignore case", comment: "忽略大小写"), isOn: element.ignoresCase) { [weak self] on in self?.change(index) { $0.ignoresCase = on } },
                ClosureButton(checkbox: NSLocalizedString("Regular expression", comment: "正则表达式"), isOn: element.isRegex) { [weak self] on in self?.change(index) { $0.isRegex = on } },
            ]
        }

        let remove = ClosureButton(title: "−") { [weak self] _ in
            guard let self = self, self.settings.elements.count > 1, self.settings.elements.indices.contains(index) else { return }
            self.settings.elements.remove(at: index)
            self.settingsChanged(rebuild: true)
        }
        remove.isEnabled = settings.elements.count > 1
        remove.toolTip = NSLocalizedString("Remove", comment: "移除")
        let add = ClosureButton(title: "+") { [weak self] _ in
            guard let self = self, self.settings.elements.indices.contains(index) else { return }
            self.settings.elements.insert(BatchRenameElement(.text), at: index + 1)
            self.settingsChanged(rebuild: true)
        }
        add.toolTip = NSLocalizedString("Add", comment: "添加")
        controls += [remove, add]

        let first = row(controls)
        guard !secondLine.isEmpty else { return first }
        let second = row(secondLine)
        second.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
        let block = NSStackView(views: [first, second])
        block.orientation = .vertical
        block.alignment = .leading
        block.spacing = 4
        return block
    }

    // MARK: 标题
    // MARK: Titles

    private static func title(_ kind: BatchRenameElementKind) -> String {
        switch kind {
        case .text: return NSLocalizedString("Text", comment: "文本")
        case .newExtension: return NSLocalizedString("New Extension", comment: "新扩展名")
        case .currentName: return NSLocalizedString("Current Filename", comment: "当前文件名")
        case .preservedName: return NSLocalizedString("Preserved Filename", comment: "保留的文件名")
        case .sequenceNumber: return NSLocalizedString("Sequence Number", comment: "数字序号")
        case .sequenceLetter: return NSLocalizedString("Sequence Letter", comment: "字母序号")
        case .dateTime: return NSLocalizedString("Date Time", comment: "日期时间")
        case .metadata: return NSLocalizedString("Metadata", comment: "元数据")
        case .folderName: return NSLocalizedString("Folder Name", comment: "文件夹名")
        case .substitution: return NSLocalizedString("String Substitution", comment: "字符串替换")
        }
    }

    private static func title(_ letterCase: BatchRenameLetterCase) -> String {
        switch letterCase {
        case .original: return NSLocalizedString("Original Case", comment: "原大小写")
        case .lower: return NSLocalizedString("lowercase", comment: "小写")
        case .upper: return NSLocalizedString("UPPERCASE", comment: "大写")
        }
    }

    private static func title(_ source: BatchRenameDateSource) -> String {
        switch source {
        case .taken: return NSLocalizedString("Date Taken", comment: "拍摄日期")
        case .created: return NSLocalizedString("Date Created", comment: "创建日期")
        case .modified: return NSLocalizedString("Date Modified", comment: "修改日期")
        case .today: return NSLocalizedString("Today", comment: "今天")
        }
    }

    private static func title(_ field: BatchRenameMetadataField) -> String {
        switch field {
        case .cameraMake: return NSLocalizedString("Camera Make", comment: "相机品牌")
        case .cameraModel: return NSLocalizedString("Camera Model", comment: "相机型号")
        case .lens: return NSLocalizedString("Lens", comment: "镜头")
        case .iso: return "ISO"
        case .aperture: return NSLocalizedString("Aperture", comment: "光圈")
        case .shutterSpeed: return NSLocalizedString("Shutter Speed", comment: "快门速度")
        case .focalLength: return NSLocalizedString("Focal Length", comment: "焦距")
        case .width: return NSLocalizedString("Width in Pixels", comment: "像素宽度")
        case .height: return NSLocalizedString("Height in Pixels", comment: "像素高度")
        }
    }

    private static func title(_ source: BatchRenameSubstitutionSource) -> String {
        switch source {
        case .originalName: return NSLocalizedString("In original filename", comment: "在原文件名中")
        case .intermediateName: return NSLocalizedString("In new name so far", comment: "在目前生成的新名称中")
        }
    }

    private static func title(_ problem: BatchRenameProblem) -> String {
        switch problem {
        case .emptyName: return NSLocalizedString("Name is empty", comment: "名称为空")
        case .tooLong: return NSLocalizedString("Name is too long", comment: "名称过长")
        case .duplicate: return NSLocalizedString("Same name twice", comment: "名称重复")
        case .exists: return NSLocalizedString("Name already exists", comment: "名称已存在")
        case .insideSelectedFolder: return NSLocalizedString("Is in a folder that is also selected", comment: "位于同时选中的文件夹内")
        case .noCaptureDate: return NSLocalizedString("No date taken, file date used", comment: "无拍摄日期，使用文件日期")
        }
    }

    // MARK: 预览
    // MARK: Preview

    private var hasDestination: Bool { settings.destination == .sameFolder || destinationFolder != nil }

    private func updatePreview() {
        folderButton.isHidden = settings.destination == .sameFolder
        folderLabel.isHidden = settings.destination == .sameFolder
        folderLabel.stringValue = destinationFolder?.path ?? NSLocalizedString("No folder chosen", comment: "未选择文件夹")

        if settings.needsMetadata { loadMetadata() }
        plan = BatchRenameEngine.plan(items: items, settings: settings, destinationFolder: destinationFolder)
        tableView.reloadData()
        updateState()
    }

    private func updateState() {
        let waiting = settings.needsMetadata && !isMetadataLoaded
        let blocking = plan.filter { $0.problem?.isBlocking ?? false }.count
        let invalidRegex = settings.elements.contains { BatchRenameEngine.isInvalid($0) }
        let changes = plan.contains { $0.source.path != $0.target.path }

        statusLabel.textColor = .secondaryLabelColor
        if waiting {
            statusLabel.stringValue = NSLocalizedString("Reading dates and metadata…", comment: "正在读取日期和元数据")
        } else if !hasDestination {
            statusLabel.stringValue = NSLocalizedString("Choose a destination folder first.", comment: "请先选择目标文件夹")
        } else if invalidRegex {
            statusLabel.textColor = .systemRed
            statusLabel.stringValue = NSLocalizedString("The regular expression is not valid.", comment: "正则表达式无效")
        } else if blocking > 0 {
            statusLabel.textColor = .systemRed
            statusLabel.stringValue = String(format: NSLocalizedString("%d names cannot be used, see the preview.", comment: "有名称无法使用，请查看预览"), blocking)
        } else {
            statusLabel.stringValue = ""
        }
        renameButton.isEnabled = !isBusy && !waiting && hasDestination && !invalidRegex && blocking == 0 && changes
        exportButton.isEnabled = !isBusy && !waiting && hasDestination
        cancelButton.isEnabled = !isBusy
    }

    private func loadMetadata() {
        guard !isMetadataLoaded, !isMetadataLoading else { return }
        isMetadataLoading = true
        let flag = cancelFlag
        let snapshot = items
        DispatchQueue.global(qos: .userInitiated).async {
            var loaded = snapshot
            for i in loaded.indices {
                if flag.isCancelled { return }
                autoreleasepool { BatchRenameMetadataReader.readMetadata(into: &loaded[i]) }
            }
            let result = loaded
            performOnMain { [weak self] in
                guard let self = self else { return }
                self.items = result
                self.isMetadataLoaded = true
                self.isMetadataLoading = false
                self.updatePreview()
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { plan.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier, plan.indices.contains(row) else { return nil }
        let field: NSTextField
        if let reused = tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField {
            field = reused
        } else {
            field = NSTextField(labelWithString: "")
            field.identifier = id
            field.lineBreakMode = .byTruncatingMiddle
        }
        let entry = plan[row]
        let isBlocking = entry.problem?.isBlocking ?? false
        field.textColor = isBlocking ? .systemRed : .labelColor
        switch id.rawValue {
        case "old":
            field.stringValue = entry.source.lastPathComponent
            field.textColor = .labelColor
        case "new":
            field.stringValue = entry.problem == .emptyName ? "" : entry.target.lastPathComponent
        default:
            field.stringValue = entry.problem.map { Self.title($0) } ?? (entry.sidecarTarget != nil ? NSLocalizedString("Including XMP file", comment: "包括XMP文件") : "")
            if !isBlocking { field.textColor = .secondaryLabelColor }
        }
        field.toolTip = field.stringValue
        return field
    }

    // MARK: 操作
    // MARK: Actions

    @objc private func presetChosen() {
        let index = presetPopUp.indexOfSelectedItem - 1
        let presets = BatchRenameStore.presets
        if presets.indices.contains(index) { settings = presets[index].settings }
        showSettings()
    }

    @objc private func savePreset() {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Save Preset", comment: "保存预设")
        alert.informativeText = NSLocalizedString("A preset with the same name is replaced.", comment: "同名预设将被替换")
        alert.addButton(withTitle: NSLocalizedString("Save", comment: "保存"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "取消"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        if presetPopUp.indexOfSelectedItem > 0 { field.stringValue = presetPopUp.titleOfSelectedItem ?? "" }
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var presets = BatchRenameStore.presets.filter { $0.name != name }
        presets.append(BatchRenamePreset(name: name, settings: settings))
        presets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        BatchRenameStore.presets = presets
        reloadPresets()
    }

    @objc private func deletePreset() {
        let index = presetPopUp.indexOfSelectedItem - 1
        var presets = BatchRenameStore.presets
        guard presets.indices.contains(index) else { return }
        presets.remove(at: index)
        BatchRenameStore.presets = presets
        reloadPresets()
    }

    @objc private func destinationChanged() {
        settings.destination = BatchRenameDestination.allCases[destinationPopUp.indexOfSelectedItem]
        settingsChanged(rebuild: false)
        if !hasDestination { chooseFolder() }
    }

    @objc private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = destinationFolder ?? items.first?.url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        destinationFolder = url
        updatePreview()
    }

    @objc private func optionChanged() {
        settings.preservesName = preserveCheckbox.state == .on
        settings.isWindowsCompatible = windowsCheckbox.state == .on
        settingsChanged(rebuild: false)
    }

    @objc private func exportCSV() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "FolderVision.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = BatchRenameEngine.csv(plan, header: [NSLocalizedString("Current filename", comment: "当前文件名"), NSLocalizedString("New filename", comment: "新文件名")])
        do {
            // BOM让Excel识别UTF-8
            // The BOM makes Excel recognise UTF-8
            try ("\u{FEFF}" + text).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            showAlert(message: error.localizedDescription)
        }
    }

    @objc private func cancel() {
        if !isBusy { NSApp.stopModal() }
    }

    @objc private func performRename() {
        // 文件夹内容可能已变化，执行前重新检查
        // The folder may have changed in the meantime, so check again right before starting
        updatePreview()
        guard renameButton.isEnabled else { return }
        BatchRenameStore.lastSettings = settings
        isBusy = true
        updateState()
        performer(plan, settings, { [weak self] done, total in
            self?.statusLabel.stringValue = String(format: NSLocalizedString("%1$d of %2$d…", comment: "进度"), done, total)
        }, { [weak self] failure in
            guard let self = self else { return }
            self.isBusy = false
            if let failure = failure {
                Self.showFailure(failure)
                self.updatePreview()
            } else {
                self.didSucceed = true
                NSApp.stopModal()
            }
        })
    }

    static func showFailure(_ failure: BatchRenameEngine.Failure) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("The files were not renamed", comment: "文件未重命名")
        var text = failure.file.lastPathComponent + ": " + failure.underlying.localizedDescription + "\n\n"
        if failure.stranded.isEmpty {
            text += NSLocalizedString("All files have their old name again.", comment: "所有文件均已恢复原名")
        } else {
            text += NSLocalizedString("These files could not be put back:", comment: "以下文件无法恢复") + "\n"
            text += failure.stranded.prefix(10).map { $0.original.lastPathComponent + " → " + $0.current.path }.joined(separator: "\n")
            if failure.stranded.count > 10 { text += "\n…" }
        }
        alert.informativeText = text
        alert.addButton(withTitle: NSLocalizedString("OK", comment: "确定"))
        alert.runModal()
    }
}
