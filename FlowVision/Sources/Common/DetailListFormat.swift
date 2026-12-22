//
//  DetailListFormat.swift
//  FlowVision
//
//  Texts and column arrangement of the detail list.
//  Foundation only, so it can be compiled and tested without the app (see Tests/DetailListRegression.swift).
//

import Foundation

// 顺序即显示顺序；空间不足时从末尾开始隐藏
// The order is the display order; when space runs out the last columns are left out first
enum DetailListColumn: String, CaseIterable {
    case name
    case modified
    case size
    case duration
    case dimensions
    case resolution
    case ratio
    case kind
    case created
    case added
    case rating
    case tags

    static let defaultVisible: Set<DetailListColumn> = [.name, .modified, .size, .duration, .dimensions, .resolution, .ratio, .kind]

    static let minimumWidth: Double = 45

    var defaultWidth: Double {
        switch self {
        case .name: return 180
        case .modified, .created, .added: return 135
        case .size: return 75
        case .duration: return 65
        case .dimensions: return 95
        case .resolution: return 75
        case .ratio: return 80
        case .kind: return 130
        case .rating: return 95
        case .tags: return 110
        }
    }

    // 数字列右对齐
    // Columns with numbers are aligned to the right
    var isNumeric: Bool {
        switch self {
        case .size, .duration, .dimensions, .resolution, .ratio: return true
        default: return false
        }
    }
}

struct DetailListPlacement: Equatable {
    var column: DetailListColumn
    var x: Double
    var width: Double
}

enum DetailListFormat {

    static let leadingSpace: Double = 8
    // 表头右侧的列选择按钮
    // Room for the column menu button at the right end of the header
    static let trailingSpace: Double = 26

    // 名称列占用剩余宽度。空间不足时先压缩其他列，再从末尾隐藏
    // The name column takes the remaining width. When space is short the other columns shrink first, then the last ones are left out.
    static func place(_ visible: Set<DetailListColumn>, widths: [DetailListColumn: Double], totalWidth: Double) -> [DetailListPlacement] {
        let available = max(0, totalWidth - leadingSpace - trailingSpace)
        let room = max(0, available - DetailListColumn.name.defaultWidth)
        func width(_ column: DetailListColumn) -> Double { max(DetailListColumn.minimumWidth, widths[column] ?? column.defaultWidth) }

        var columns = DetailListColumn.allCases.filter { $0 != .name && visible.contains($0) }
        var sum = columns.reduce(0) { $0 + width($1) }
        // 最多压缩8%，否则日期和尺寸会被截断
        // Shrink by at most 8%, otherwise dates and dimensions get cut off
        while !columns.isEmpty, sum * 0.92 > room {
            columns.removeLast()
            sum = columns.reduce(0) { $0 + width($1) }
        }
        let scale = sum > room && sum > 0 ? room / sum : 1

        var x = leadingSpace + available - sum * scale
        var result = [DetailListPlacement(column: .name, x: leadingSpace, width: max(0, x - leadingSpace))]
        for column in columns {
            let columnWidth = width(column) * scale
            result.append(DetailListPlacement(column: column, x: x, width: columnWidth))
            x += columnWidth
        }
        return result
    }

    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0, seconds < 1_000_000_000 else { return "" }
        let total = max(1, Int(seconds.rounded()))
        let hours = total / 3600, minutes = total % 3600 / 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }

    static func dimensions(width: Double, height: Double) -> String {
        guard width >= 1, height >= 1 else { return "" }
        return "\(Int(width)) × \(Int(height))"
    }

    // 视频用常见名称，照片用百万像素
    // The usual name for a video, megapixels for a photo
    static func resolution(width: Double, height: Double, isVideo: Bool, locale: Locale = .current) -> String {
        guard width >= 1, height >= 1 else { return "" }
        guard isVideo else {
            let megapixels = width * height / 1_000_000
            if megapixels < 0.005 { return "" }
            return String(format: megapixels < 0.1 ? "%.2f MP" : "%.1f MP", locale: locale, megapixels)
        }
        let long = max(width, height), short = min(width, height)
        if long >= 7680 || short >= 4320 { return "8K" }
        if long >= 5000 { return String(format: "%.1fK", locale: locale, long / 1000) }
        if long >= 3840 || short >= 2160 { return "4K" }
        if long >= 2688 || short >= 1512 { return String(format: "%.1fK", locale: locale, 2.7) }
        if long >= 2560 || short >= 1440 { return "1440p" }
        if long >= 1920 || short >= 1080 { return "1080p" }
        if long >= 1280 || short >= 720 { return "720p" }
        return "\(Int(short))p"
    }

    private static let commonRatios: [(Double, Double)] = [(1, 1), (5, 4), (4, 3), (3, 2), (16, 10), (5, 3), (16, 9), (17, 9), (2, 1), (21, 9), (3, 1)]

    // 与常见比例相差1%以内时显示该比例，否则显示如1.85:1
    // A common ratio when it is within 1%, otherwise something like 1.85:1
    static func ratio(width: Double, height: Double, locale: Locale = .current) -> String {
        guard width >= 1, height >= 1 else { return "" }
        let value = max(width, height) / min(width, height)
        let isPortrait = height > width
        let best = commonRatios.min { abs($0.0 / $0.1 - value) < abs($1.0 / $1.1 - value) }!
        if abs(best.0 / best.1 - value) / value <= 0.01 {
            return isPortrait ? "\(Int(best.1)):\(Int(best.0))" : "\(Int(best.0)):\(Int(best.1))"
        }
        let text = String(format: "%.2f", locale: locale, value)
        return isPortrait ? "1:\(text)" : "\(text):1"
    }
}
