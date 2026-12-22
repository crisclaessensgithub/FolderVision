//
//  LargeImageArea.swift
//  FlowVision
//

import Foundation
import Cocoa

// 大图只占用目录树右侧的内容区域，浏览大图时目录树保持可见、可用
// The large image only covers the content area next to the directory tree, so the tree stays visible and usable
extension ViewController {

    // 便携模式和全屏下大图仍占满整个区域
    // In portable mode and full screen the large image still covers everything
    var keepsDirTreeBesideLargeImage: Bool {
        if globalVar.portableMode { return false }
        return view.window?.styleMask.contains(.fullScreen) != true
    }

    // 目录树（含分隔线）占去的宽度
    // Width taken by the directory tree (including the divider)
    var largeImageSideInset: CGFloat {
        return max(0, coreAreaView.bounds.width - largeImageView.frame.width)
    }

    func setupLargeImageArea() {
        // 位置完全由layoutLargeImageArea决定，关闭自动缩放以免重复计算
        // Frames are fully driven by layoutLargeImageArea; disable autoresizing so changes are not applied twice
        let areaViews: [NSView] = [largeImageBgEffectView, largeImageView]
        for areaView in areaViews {
            areaView.translatesAutoresizingMaskIntoConstraints = true
            areaView.autoresizingMask = []
        }
        // 放大后的图像不能画到目录树上
        // A zoomed image must not be drawn over the directory tree
        largeImageView.clipsToBounds = true
        layoutLargeImageArea()
    }

    func layoutLargeImageArea() {
        guard let coreAreaView = coreAreaView, let largeImageView = largeImageView,
              let largeImageBgEffectView = largeImageBgEffectView,
              let contentPane = mainScrollView?.superview else { return }

        var target = coreAreaView.bounds
        if keepsDirTreeBesideLargeImage {
            let paneFrame = coreAreaView.convert(contentPane.bounds, from: contentPane)
            target.origin.x = paneFrame.minX
            target.size.width = paneFrame.width
        }
        guard largeImageView.frame != target || largeImageBgEffectView.frame != target else { return }

        let oldInset = largeImageSideInset
        let wasFitted = isLargeImageFittedToArea
        largeImageBgEffectView.frame = target
        largeImageView.frame = target

        // 目录树宽度变化时，原本适应窗口的图像重新适应；用户缩放过的保持不变
        // When the tree width changes, refit an image that was fitted; leave a user-zoomed one alone
        if oldInset != largeImageSideInset && publicVar.isInLargeView
            && (wasFitted || largeImageRefitWorkItem != nil) {
            scheduleLargeImageRefit()
        }
    }

    private var isLargeImageFittedToArea: Bool {
        let imageSize = largeImageView.imageView.frame.size
        let areaSize = largeImageView.bounds.size
        return imageSize.width <= areaSize.width + 1 && imageSize.height <= areaSize.height + 1
            && (abs(imageSize.width - areaSize.width) <= 1 || abs(imageSize.height - areaSize.height) <= 1)
    }

    private func scheduleLargeImageRefit() {
        largeImageRefitWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            largeImageRefitWorkItem = nil
            guard publicVar.isInLargeView, !largeImageView.isInEditMode, !publicVar.isLaunchFromFile_changeLargeImage,
                  largeImageView.file.type == .image, !largeImageView.file.path.isEmpty else { return }
            if publicVar.openFromFinderPath == "" {
                fileDB.lock()
                let exists = fileDB.db[SortKeyDir(fileDB.curFolder)]?.files.elementSafe(atOffset: currLargeImagePos) != nil
                fileDB.unlock()
                guard currLargeImagePos >= 0, exists else { return }
            }
            changeLargeImage(firstShowThumb: false, resetSize: true, triggeredByLongPress: false)
        }
        largeImageRefitWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: workItem)
    }
}
