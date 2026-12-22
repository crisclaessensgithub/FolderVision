//
//  DetailListView.swift
//  FlowVision
//

import Foundation
import Cocoa
import AVFoundation
import UniformTypeIdentifiers

// MARK: - 列设置
// MARK: - Column settings

extension Notification.Name {
    static let detailListColumnsDidChange = Notification.Name("FlowVisionDetailListColumnsDidChange")
}

enum DetailListSettings {
    private static let visibleKey = "detailListColumns"
    private static let widthsKey = "detailListColumnWidths"

    static private(set) var visible: Set<DetailListColumn> = {
        guard let names = UserDefaults.standard.stringArray(forKey: visibleKey) else { return DetailListColumn.defaultVisible }
        return Set(names.compactMap { DetailListColumn(rawValue: $0) }).union([.name])
    }()

    static private(set) var widths: [DetailListColumn: Double] = {
        var result: [DetailListColumn: Double] = [:]
        for (name, width) in UserDefaults.standard.dictionary(forKey: widthsKey) ?? [:] {
            if let column = DetailListColumn(rawValue: name), let width = width as? Double { result[column] = width }
        }
        return result
    }()

    static func toggle(_ column: DetailListColumn) {
        guard column != .name else { return }
        if visible.remove(column) == nil { visible.insert(column) }
        save()
    }

    static func setWidth(_ width: Double, of column: DetailListColumn) {
        widths[column] = max(DetailListColumn.minimumWidth, min(600, width))
        NotificationCenter.default.post(name: .detailListColumnsDidChange, object: nil)
    }

    static func reset() {
        visible = DetailListColumn.defaultVisible
        widths = [:]
        save()
    }

    static func save() {
        UserDefaults.standard.set(visible.map { $0.rawValue }.sorted(), forKey: visibleKey)
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: widths.map { ($0.key.rawValue, $0.value) }), forKey: widthsKey)
        NotificationCenter.default.post(name: .detailListColumnsDidChange, object: nil)
    }
}

extension CustomProfile {
    // 行高随缩略图大小设置变化
    // The row height follows the thumbnail size setting
    var detailRowHeight: CGFloat {
        return min(96, max(22, 16 + CGFloat(thumbSize / 32)))
    }
}

// MARK: - 时长
// MARK: - Duration

final class MediaDurationCache {
    static let shared = MediaDurationCache()

    private let lock = NSLock()
    private var durations: [String: Double] = [:]
    private var waiting: [String: [(Double) -> Void]] = [:]
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        return queue
    }()

    private func key(_ path: String, _ modDate: Date?) -> String {
        return path + "|" + String(modDate?.timeIntervalSince1970 ?? 0)
    }

    func cached(path: String, modDate: Date?) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return durations[key(path, modDate)]
    }

    // 完成后在主线程回调
    // Calls back on the main thread
    func request(path: String, modDate: Date?, completion: @escaping (Double) -> Void) {
        let key = key(path, modDate)
        lock.lock()
        let isRunning = waiting[key] != nil
        waiting[key, default: []].append(completion)
        lock.unlock()
        if isRunning { return }
        queue.addOperation { [weak self] in
            guard let self = self else { return }
            let duration = self.load(path: path, modDate: modDate)
            self.lock.lock()
            let completions = self.waiting.removeValue(forKey: key) ?? []
            self.lock.unlock()
            DispatchQueue.main.async { completions.forEach { $0(duration) } }
        }
    }

    // 同步读取；不是视频或无法读取时为0
    // Reads synchronously; 0 when it is not a video or cannot be read
    func load(path: String, modDate: Date?) -> Double {
        if let known = cached(path: path, modDate: modDate) { return known }
        var duration = 0.0
        if let url = URL(string: path) {
            let ext = url.pathExtension.lowercased()
            if globalVar.HandledVideoExtensions.contains(ext), isNotFalseTsVideoFile(url) {
                autoreleasepool {
                    if globalVar.HandledNativeSupportedVideoExtensions.contains(ext) {
                        duration = AVURLAsset(url: url).duration.seconds
                    }
                    if !duration.isFinite || duration <= 0 {
                        duration = getVideoDurationFFmpeg(for: url) ?? 0
                    }
                }
            }
        }
        lock.lock()
        durations[key(path, modDate)] = duration
        lock.unlock()
        return duration
    }

    private func getVideoDurationFFmpeg(for url: URL) -> Double? {
        guard FFmpegKitWrapper.shared.getIfLoaded(),
              let session = FFmpegKitWrapper.shared.executeFFprobeCommand([
                "-v", "error", "-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1", url.path
              ]),
              let output = FFmpegKitWrapper.shared.getOutput(from: session) else { return nil }
        return Double(output.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

// MARK: - 布局
// MARK: - Layout

class DetailListLayout: CachedCollectionViewLayout {
    private var itemCount = 0
    private var rowHeight: CGFloat = 32
    private var rowWidth: CGFloat = 0

    override func prepare() {
        super.prepare()
        guard let collectionView = collectionView, let viewController = getViewController(collectionView) else { return }
        itemCount = collectionView.numberOfItems(inSection: 0)
        rowHeight = viewController.publicVar.profile.detailRowHeight
        rowWidth = viewController.detailListWidth
    }

    override var collectionViewContentSize: NSSize {
        return NSSize(width: rowWidth, height: CGFloat(itemCount) * rowHeight)
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        guard itemCount > 0, !rect.isEmpty else { return [] }
        let first = max(0, min(CGFloat(itemCount), floor(rect.minY / rowHeight)))
        let last = max(-1, min(CGFloat(itemCount - 1), floor(rect.maxY / rowHeight)))
        guard first <= last else { return [] }
        return (Int(first)...Int(last)).compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard indexPath.item < itemCount else { return nil }
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attributes.frame = NSRect(x: 0, y: CGFloat(indexPath.item) * rowHeight, width: rowWidth, height: rowHeight)
        return attributes
    }
}

// MARK: - 行
// MARK: - Row

// 绘制一行的背景和各列文字；缩略图由条目自身的图像视图显示
// Draws the background and the column texts of one row; the thumbnail is shown by the item's own image view
class DetailListRowView: NSView {
    private var file: FileModel?
    private var selectionColor: NSColor?

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    private static var kinds: [String: String] = [:]

    override var isFlipped: Bool { return true }
    override func hitTest(_ point: NSPoint) -> NSView? { return nil }

    // 缩略图区域
    // Area of the thumbnail
    static func imageBox(rowHeight: CGFloat) -> NSRect {
        let height = rowHeight - 6
        return NSRect(x: CGFloat(DetailListFormat.leadingSpace), y: 3, width: round(height * 1.5), height: height)
    }

    func show(_ file: FileModel, selectionColor: NSColor?) {
        self.file = file
        self.selectionColor = selectionColor
        needsDisplay = true

        if DetailListSettings.visible.contains(.duration), file.type == .video, !file.doNotActualRead,
           MediaDurationCache.shared.cached(path: file.path, modDate: file.modDate) == nil {
            MediaDurationCache.shared.request(path: file.path, modDate: file.modDate) { [weak self] _ in
                if self?.file === file { self?.needsDisplay = true }
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let file = file else { return }
        if let selectionColor = selectionColor {
            selectionColor.setFill()
            bounds.fill()
        } else if file.id % 2 == 1 {
            NSColor.labelColor.withAlphaComponent(0.04).setFill()
            bounds.fill()
        }

        let mainColor = selectionColor == nil ? NSColor.labelColor : NSColor.white
        let otherColor = selectionColor == nil ? NSColor.secondaryLabelColor : NSColor.white
        let imageBox = Self.imageBox(rowHeight: bounds.height)
        for placement in DetailListFormat.place(DetailListSettings.visible, widths: DetailListSettings.widths, totalWidth: Double(bounds.width)) {
            var cell = NSRect(x: placement.x, y: 0, width: placement.width, height: Double(bounds.height)).insetBy(dx: 6, dy: 0)
            if placement.column == .name {
                cell = NSRect(x: imageBox.maxX + 8, y: 0, width: CGFloat(placement.x + placement.width) - imageBox.maxX - 14, height: bounds.height)
            }
            guard cell.width > 4 else { continue }
            Self.draw(Self.text(of: placement.column, for: file), in: cell,
                      color: placement.column == .name ? mainColor : otherColor,
                      alignment: placement.column.isNumeric ? .right : .left)
        }
    }

    static func draw(_ text: String, in cell: NSRect, color: NSColor, alignment: NSTextAlignment, font: NSFont = .monospacedDigitSystemFont(ofSize: 12, weight: .regular), truncation: NSLineBreakMode = .byTruncatingMiddle) {
        guard !text.isEmpty else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = truncation
        style.alignment = alignment
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        let height = ceil(string.size().height)
        string.draw(with: NSRect(x: cell.minX, y: cell.minY + floor((cell.height - height) / 2), width: cell.width, height: height),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private static func text(of column: DetailListColumn, for file: FileModel) -> String {
        var pixels: NSSize?
        if (file.type == .image || file.type == .video) && !file.isGetImageSizeFail { pixels = file.originalSize }

        switch column {
        case .name:
            return URL(string: file.path)?.lastPathComponent ?? ""
        case .modified:
            return file.modDate.map { dateFormatter.string(from: $0) } ?? ""
        case .created:
            return file.createDate.map { dateFormatter.string(from: $0) } ?? ""
        case .added:
            return file.addDate.map { dateFormatter.string(from: $0) } ?? ""
        case .size:
            guard !file.isDir, let size = file.fileSize else { return "" }
            return sizeFormatter.string(fromByteCount: Int64(size))
        case .duration:
            guard file.type == .video else { return "" }
            return MediaDurationCache.shared.cached(path: file.path, modDate: file.modDate).map { DetailListFormat.duration($0) } ?? ""
        case .dimensions:
            return pixels.map { DetailListFormat.dimensions(width: $0.width, height: $0.height) } ?? ""
        case .resolution:
            return pixels.map { DetailListFormat.resolution(width: $0.width, height: $0.height, isVideo: file.type == .video) } ?? ""
        case .ratio:
            return pixels.map { DetailListFormat.ratio(width: $0.width, height: $0.height) } ?? ""
        case .kind:
            return kind(of: file)
        case .rating:
            guard let rating = file.imageInfo?.rating, (1...5).contains(rating) else { return "" }
            return String(repeating: "★", count: rating)
        case .tags:
            return file.finderTags.joined(separator: ", ")
        }
    }

    private static func kind(of file: FileModel) -> String {
        let ext = file.isDir ? "/" : file.ext
        if let known = kinds[ext] { return known }
        let type = file.isDir ? UTType.folder : UTType(filenameExtension: ext)
        let kind = type?.localizedDescription ?? ext.uppercased()
        kinds[ext] = kind
        return kind
    }
}

// MARK: - 表头
// MARK: - Header

class DetailListHeaderView: NSView {
    static let height: CGFloat = 24

    weak var viewController: ViewController?

    private enum Drag {
        case resize(DetailListColumn, startX: CGFloat, startWidth: Double)
        case press(DetailListColumn)
    }
    private var drag: Drag?
    private let menuButton = NSButton()

    override var isFlipped: Bool { return true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        menuButton.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: NSLocalizedString("Columns", comment: "列"))
        menuButton.isBordered = false
        menuButton.refusesFirstResponder = true
        menuButton.toolTip = NSLocalizedString("Columns", comment: "列")
        menuButton.target = self
        menuButton.action = #selector(showColumnMenu)
        addSubview(menuButton)
        NotificationCenter.default.addObserver(self, selector: #selector(columnsDidChange), name: .detailListColumnsDidChange, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var listWidth: CGFloat { return viewController?.detailListWidth ?? bounds.width }

    private var placements: [DetailListPlacement] {
        return DetailListFormat.place(DetailListSettings.visible, widths: DetailListSettings.widths, totalWidth: Double(listWidth))
    }

    @objc private func columnsDidChange() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        viewController?.refreshDetailListRows()
    }

    override func layout() {
        super.layout()
        let space = CGFloat(DetailListFormat.trailingSpace)
        menuButton.frame = NSRect(x: listWidth - space + 2, y: 2, width: space - 4, height: bounds.height - 4)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
        needsDisplay = true
    }

    static func title(_ column: DetailListColumn) -> String {
        switch column {
        case .name: return NSLocalizedString("Name", comment: "名称")
        case .modified: return NSLocalizedString("Date Modified", comment: "修改日期")
        case .size: return NSLocalizedString("file-size", comment: "文件大小")
        case .duration: return NSLocalizedString("VideoMetadata-Duration", comment: "时长")
        case .dimensions: return NSLocalizedString("image-dimensions", comment: "图像尺寸")
        case .resolution: return NSLocalizedString("Resolution", comment: "分辨率")
        case .ratio: return NSLocalizedString("Aspect Ratio", comment: "宽高比")
        case .kind: return NSLocalizedString("Kind", comment: "种类")
        case .created: return NSLocalizedString("Date Created", comment: "创建日期")
        case .added: return NSLocalizedString("Date Added", comment: "添加日期")
        case .rating: return NSLocalizedString("Rating", comment: "评级")
        case .tags: return NSLocalizedString("sort-label-tag", comment: "Finder标签")
        }
    }

    // 升序与降序；宽高比不能排序
    // Ascending and descending; the aspect ratio cannot be sorted on
    private static func sortTypes(_ column: DetailListColumn) -> (up: SortType, down: SortType)? {
        switch column {
        case .name: return (.pathA, .pathZ)
        case .modified: return (.modDateA, .modDateZ)
        case .size: return (.sizeA, .sizeZ)
        case .duration: return (.durationA, .durationZ)
        case .dimensions, .resolution: return (.exifPixelA, .exifPixelZ)
        case .ratio: return nil
        case .kind: return (.extA, .extZ)
        case .created: return (.createDateA, .createDateZ)
        case .added: return (.addDateA, .addDateZ)
        // ratingA从高到低
        // ratingA runs from high to low
        case .rating: return (.ratingZ, .ratingA)
        case .tags: return (.tagA, .tagZ)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()

        let sortType = viewController?.publicVar.profile.sortType
        for placement in placements {
            var cell = NSRect(x: placement.x, y: 0, width: placement.width, height: Double(bounds.height) - 1)
            if placement.column != .name {
                NSColor.separatorColor.setFill()
                NSRect(x: cell.minX, y: 5, width: 1, height: bounds.height - 11).fill()
            }
            cell = cell.insetBy(dx: placement.column == .name ? 0 : 6, dy: 0)

            var isSorted = false
            if let types = Self.sortTypes(placement.column), let sortType = sortType, sortType == types.up || sortType == types.down {
                isSorted = true
                let arrow = sortType == types.up ? "▲" : "▼"
                let font = NSFont.systemFont(ofSize: 8)
                if placement.column.isNumeric {
                    DetailListRowView.draw(arrow, in: NSRect(x: cell.minX, y: 0, width: 10, height: cell.height), color: .secondaryLabelColor, alignment: .left, font: font)
                    cell.origin.x += 11
                } else {
                    DetailListRowView.draw(arrow, in: NSRect(x: cell.maxX - 10, y: 0, width: 10, height: cell.height), color: .secondaryLabelColor, alignment: .right, font: font)
                }
                cell.size.width -= 11
            }
            guard cell.width > 4 else { continue }
            DetailListRowView.draw(Self.title(placement.column), in: cell, color: isSorted ? .labelColor : .secondaryLabelColor,
                                   alignment: placement.column.isNumeric ? .right : .left,
                                   font: .systemFont(ofSize: 11, weight: isSorted ? .semibold : .regular), truncation: .byTruncatingTail)
        }
    }

    // MARK: 鼠标
    // MARK: Mouse

    private func divider(at x: CGFloat) -> DetailListPlacement? {
        return placements.first { $0.column != .name && abs(CGFloat($0.x) - x) <= 4 }
    }

    private func column(at x: CGFloat) -> DetailListColumn? {
        return placements.first { x >= CGFloat($0.x) && x < CGFloat($0.x + $0.width) }?.column
    }

    override func resetCursorRects() {
        for placement in placements where placement.column != .name {
            addCursorRect(NSRect(x: CGFloat(placement.x) - 4, y: 0, width: 8, height: bounds.height), cursor: .resizeLeftRight)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        if let placement = divider(at: x) {
            drag = .resize(placement.column, startX: x, startWidth: placement.width)
        } else {
            drag = column(at: x).map { .press($0) }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard case .resize(let column, let startX, let startWidth)? = drag else { return }
        let x = convert(event.locationInWindow, from: nil).x
        DetailListSettings.setWidth(startWidth + Double(startX - x), of: column)
    }

    override func mouseUp(with event: NSEvent) {
        defer { drag = nil }
        let point = convert(event.locationInWindow, from: nil)
        switch drag {
        case .resize?:
            DetailListSettings.save()
        case .press(let pressed)?:
            guard bounds.contains(point), column(at: point.x) == pressed, let types = Self.sortTypes(pressed),
                  let viewController = viewController else { return }
            let profile = viewController.publicVar.profile
            // 名称、种类和标签先升序，其余先降序
            // Name, kind and tags start ascending, the others start with the newest or largest
            let startsUp = pressed == .name || pressed == .kind || pressed == .tags
            let next: SortType
            if profile.sortType == types.up { next = types.down }
            else if profile.sortType == types.down { next = types.up }
            else { next = startsUp ? types.up : types.down }
            viewController.changeSortType(sortType: next, isSortFolderFirst: profile.isSortFolderFirst, isSortUseFullPath: profile.isSortUseFullPath)
            needsDisplay = true
        case nil:
            break
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { return makeColumnMenu() }

    private func makeColumnMenu() -> NSMenu {
        let menu = NSMenu()
        for column in DetailListColumn.allCases where column != .name {
            let item = NSMenuItem(title: Self.title(column), action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = column.rawValue
            item.state = DetailListSettings.visible.contains(column) ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(NSMenuItem.separator())
        let reset = NSMenuItem(title: NSLocalizedString("Reset Columns", comment: "重置列"), action: #selector(resetColumns), keyEquivalent: "")
        reset.target = self
        menu.addItem(reset)
        return menu
    }

    @objc private func showColumnMenu() {
        makeColumnMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: menuButton.bounds.height + 4), in: menuButton)
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let column = DetailListColumn(rawValue: name) else { return }
        DetailListSettings.toggle(column)
        let isMissing = DetailListSettings.visible.count > placements.count
        if isMissing && DetailListSettings.visible.contains(column) {
            viewController?.coreAreaView.showInfo(NSLocalizedString("Make the window wider to see all columns", comment: "加宽窗口以显示所有列"), timeOut: 2, cannotBeCleard: true)
        }
    }

    @objc private func resetColumns() { DetailListSettings.reset() }
}

// MARK: - 视图控制器
// MARK: - View controller

extension ViewController {

    var detailListWidth: CGFloat {
        return max(1, mainScrollView.bounds.width - publicVar.profile.ThumbnailScrollbarWidth)
    }

    func refreshDetailListRows() {
        guard publicVar.profile.layoutType == .detail else { return }
        for item in collectionView.visibleItems() {
            (item as? CustomCollectionViewItem)?.showDetailRow()
        }
    }

    // 详细信息视图中，表头位于列表上方；其他视图保持原布局
    // In the detail view the header sits above the list; other views keep the original layout
    func layoutDetailListHeader() {
        guard let scrollView = mainScrollView, let area = scrollView.superview else { return }
        let bounds = area.bounds

        guard publicVar.profile.layoutType == .detail else {
            guard let header = detailListHeaderView else { return }
            header.removeFromSuperview()
            detailListHeaderView = nil
            scrollView.automaticallyAdjustsContentInsets = !globalVar.autoHideToolbar
            scrollView.frame = bounds
            return
        }

        let header: DetailListHeaderView
        if let existing = detailListHeaderView {
            header = existing
        } else {
            header = DetailListHeaderView(frame: .zero)
            header.viewController = self
            header.autoresizingMask = [.width, .minYMargin]
            area.addSubview(header, positioned: .above, relativeTo: scrollView)
            detailListHeaderView = header
        }

        // 自动隐藏工具栏时没有安全区，为窗口按钮留出空间
        // With an auto-hidden toolbar there is no safe area, so leave room for the window buttons
        let topInset: CGFloat = globalVar.autoHideToolbar ? 28 : area.safeAreaInsets.top
        let height = DetailListHeaderView.height
        let listHeight = max(0, bounds.height - topInset - height)
        let headerFrame = NSRect(x: 0, y: listHeight, width: bounds.width, height: height)
        let listFrame = NSRect(x: 0, y: 0, width: bounds.width, height: listHeight)

        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        if scrollView.frame != listFrame { scrollView.frame = listFrame }
        if header.frame != headerFrame { header.frame = headerFrame }
        header.needsLayout = true
        header.needsDisplay = true
        view.window?.invalidateCursorRects(for: header)
    }
}
