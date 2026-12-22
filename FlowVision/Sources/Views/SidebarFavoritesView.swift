//
//  SidebarFavoritesView.swift
//  FlowVision
//

import Foundation
import Cocoa

extension Notification.Name {
    static let favoritesDidChange = Notification.Name("FlowVisionFavoritesDidChange")
}

// 点击时不抢走键盘焦点
// Clicking it does not take keyboard focus away from the browser
private class SidebarFavoritesTableView: NSTableView {
    override var acceptsFirstResponder: Bool { return false }
}

private class SidebarFavoritesCellView: NSTableCellView {

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        let icon = NSImageView()
        icon.imageScaling = .scaleProportionallyDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        imageView = icon

        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        textField = label

        // 侧栏可收起到宽度0，因此右侧约束不能是必需的
        // The sidebar can collapse to zero width, so the trailing constraint must not be required
        let trailing = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
        trailing.priority = .defaultHigh
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailing,
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// 侧栏顶部的收藏目录列表：点击某项后，目录树只从该目录开始显示
// Favorites list at the top of the sidebar: clicking an entry makes the directory tree start at that folder
class SidebarFavoritesView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {

    private static let cellId = NSUserInterfaceItemIdentifier("SidebarFavoritesCellView")
    private static let rowHeight: CGFloat = 28
    private static let bottomSpace: CGFloat = 5

    weak var viewController: ViewController?

    private let scrollView = NSScrollView()
    private let tableView = SidebarFavoritesTableView()
    private let separatorLine = NSBox()

    // 不含第一行“所有目录”
    // Does not include the first "All Folders" row
    private var favorites: [String] = []

    var hasContent: Bool {
        return !favorites.isEmpty || viewController?.activeDirTreeRoot != nil
    }

    var preferredHeight: CGFloat {
        return CGFloat(favorites.count + 1) * Self.rowHeight + Self.bottomSpace
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("SidebarFavoritesColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.rowHeight = Self.rowHeight
        tableView.intercellSpacing = .zero
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.backgroundColor = NSColor(named: "OutlineViewBgColor") ?? .controlBackgroundColor
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked(_:))

        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.backgroundColor = tableView.backgroundColor
        addSubview(scrollView)

        separatorLine.boxType = .separator
        addSubview(separatorLine)

        NotificationCenter.default.addObserver(self, selector: #selector(favoritesDidChange), name: .favoritesDidChange, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        separatorLine.frame = NSRect(x: 0, y: 2, width: bounds.width, height: 1)
        scrollView.frame = NSRect(x: 0, y: Self.bottomSpace, width: bounds.width, height: max(0, bounds.height - Self.bottomSpace))
    }

    func reload() {
        favorites = globalVar.myFavoritesArray.filter { $0.hasPrefix("file://") }
        tableView.reloadData()
        selectActiveRoot()
        viewController?.layoutSidebarFavorites()
    }

    @objc private func favoritesDidChange() {
        reload()
    }

    private func selectActiveRoot() {
        var row = 0
        if let root = viewController?.activeDirTreeRoot {
            guard let index = favorites.firstIndex(of: root.absoluteString) else {
                tableView.deselectAll(nil)
                return
            }
            row = index + 1
        }
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    // MARK: - Actions

    @objc private func rowClicked(_ sender: Any) {
        let row = tableView.clickedRow
        if row == 0 {
            viewController?.setDirTreeRoot(nil)
        } else if row > 0, row <= favorites.count {
            viewController?.openFavoriteRoot(favorites[row - 1])
        }
        // 高亮始终表示当前的树根
        // The highlight always marks the current tree root
        selectActiveRoot()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = tableView.clickedRow
        guard row > 0, row <= favorites.count else { return }
        let item = menu.addItem(withTitle: NSLocalizedString("Remove from Favorites", comment: "从收藏夹移除"), action: #selector(removeFavorite(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = favorites[row - 1]
    }

    @objc private func removeFavorite(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        globalVar.myFavoritesArray.removeAll { $0 == path }
        UserDefaults.standard.set(globalVar.myFavoritesArray, forKey: "globalVar.myFavoritesArray")
        for pane in getAllViewControllers() where pane.dirTreeRoot == path {
            pane.setDirTreeRoot(nil)
        }
    }

    // MARK: - NSTableViewDataSource & Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        return favorites.count + 1
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row <= favorites.count else { return nil }
        let cell: SidebarFavoritesCellView
        if let existing = tableView.makeView(withIdentifier: Self.cellId, owner: self) as? SidebarFavoritesCellView {
            cell = existing
        } else {
            cell = SidebarFavoritesCellView(frame: .zero)
            cell.identifier = Self.cellId
        }

        if row == 0 {
            cell.textField?.stringValue = NSLocalizedString("All Folders", comment: "所有目录")
            cell.imageView?.image = NSImage(systemSymbolName: "list.bullet.indent", accessibilityDescription: nil)
            cell.toolTip = nil
            return cell
        }

        let path = favorites[row - 1]
        let url = URL(string: path)
        let isTag = path.hasPrefix("file:///VirtualFinderTagsFolder")
        let localizedName = isTag ? nil : (try? url?.resourceValues(forKeys: [.localizedNameKey]))?.localizedName
        cell.textField?.stringValue = localizedName ?? url?.lastPathComponent ?? path
        cell.imageView?.image = isTag ? NSImage(systemSymbolName: "tag.fill", accessibilityDescription: nil) : NSImage(named: NSImage.folderName)
        cell.toolTip = url?.path
        return cell
    }
}

extension ViewController {

    func setupSidebarFavorites() {
        guard let sidebar = outlineScrollView.superview else { return }
        let favoritesView = SidebarFavoritesView(frame: NSRect(x: 0, y: 0, width: sidebar.bounds.width, height: 0))
        favoritesView.viewController = self
        favoritesView.autoresizingMask = [.width, .minYMargin]
        sidebar.addSubview(favoritesView)
        sidebarFavoritesView = favoritesView
        favoritesView.reload()
    }

    // 有收藏时，上方显示收藏列表，目录树占用剩余空间；否则保持原布局
    // With favorites the list sits on top and the tree takes the rest; otherwise the original layout is kept
    func layoutSidebarFavorites() {
        guard let favoritesView = sidebarFavoritesView, let sidebar = outlineScrollView?.superview else { return }
        let bounds = sidebar.bounds

        guard favoritesView.hasContent else {
            favoritesView.isHidden = true
            outlineScrollView.automaticallyAdjustsContentInsets = !globalVar.autoHideToolbar
            if outlineScrollView.frame != bounds { outlineScrollView.frame = bounds }
            return
        }

        // 自动隐藏工具栏时没有安全区，为窗口按钮留出空间
        // With an auto-hidden toolbar there is no safe area, so leave room for the window buttons
        let topInset: CGFloat = globalVar.autoHideToolbar ? 28 : sidebar.safeAreaInsets.top
        let available = max(0, bounds.height - topInset)
        let height = min(favoritesView.preferredHeight, round(available * 0.4))
        let favoritesFrame = NSRect(x: 0, y: available - height, width: bounds.width, height: height)
        let treeFrame = NSRect(x: 0, y: 0, width: bounds.width, height: available - height)

        favoritesView.isHidden = false
        outlineScrollView.automaticallyAdjustsContentInsets = false
        outlineScrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        if favoritesView.frame != favoritesFrame { favoritesView.frame = favoritesFrame }
        if outlineScrollView.frame != treeFrame { outlineScrollView.frame = treeFrame }
    }

    // 目录不存在时（例如外置磁盘未连接）回退为显示所有目录
    // Falls back to all folders while the folder is unavailable, e.g. its external disk is not connected
    var activeDirTreeRoot: URL? {
        guard !dirTreeRoot.isEmpty, let url = URL(string: dirTreeRoot) else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        return url
    }

    // 只影响本窗格；nil表示显示所有目录
    // Only affects this pane; nil shows all folders again
    func setDirTreeRoot(_ path: String?) {
        dirTreeRoot = path ?? ""
        globalVar.dirTreeRoot = dirTreeRoot
        UserDefaults.standard.set(dirTreeRoot, forKey: "dirTreeRoot")
        reloadDirTreeFromRoot()
    }

    // 新窗格沿用来源窗格的起始目录
    // A new pane starts with the root of the pane it was split from
    func inheritDirTreeRoot(from pane: ViewController) {
        guard dirTreeRoot != pane.dirTreeRoot else { return }
        dirTreeRoot = pane.dirTreeRoot
        reloadDirTreeFromRoot()
    }

    private func reloadDirTreeFromRoot() {
        outlineViewManager.ifActWhenSelected = false
        outlineView.deselectAll(nil)
        treeViewData.initData(path: treeRootFolder)
        outlineView.reloadData()
        if activeDirTreeRoot != nil, let rootItem = outlineView.item(atRow: 0) {
            outlineView.expandItem(rootItem)
        }
        outlineViewManager.ifActWhenSelected = true

        if globalVar.dirTreeAutoExpand {
            fileDB.lock()
            let curFolder = fileDB.curFolder
            fileDB.unlock()
            treeReLocate(path: curFolder, doCollapse: false, expandLast: false)
        }
        outlineViewManager.adjustColumnWidth()
        sidebarFavoritesView?.reload()
    }

    func openFavoriteRoot(_ path: String) {
        // 编辑图像时不响应，避免丢失未保存的编辑
        // Ignore while editing an image so unsaved edits are not lost
        if publicVar.isInLargeView && largeImageView.isInEditMode { return }

        if !path.hasPrefix("file:///VirtualFinderTagsFolder") {
            guard let url = URL(string: path), FileManager.default.fileExists(atPath: url.path) else {
                coreAreaView.showInfo(NSLocalizedString("Directory does not exist", comment: "目录不存在"), timeOut: 1.5, cannotBeCleard: true)
                return
            }
            setDirTreeRoot(path)
        }
        if publicVar.isInLargeView {
            closeLargeImage(0)
        }
        switchDirByDirection(direction: .zero, dest: path, doCollapse: false, expandLast: true, skip: false, stackDeep: 0)
    }

    func addFavoriteRoot(_ path: String) {
        if !globalVar.myFavoritesArray.contains(path) {
            globalVar.myFavoritesArray.append(path)
            UserDefaults.standard.set(globalVar.myFavoritesArray, forKey: "globalVar.myFavoritesArray")
        }
        openFavoriteRoot(path)
    }
}
