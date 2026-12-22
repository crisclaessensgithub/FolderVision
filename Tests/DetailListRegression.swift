
// Run with: python3 Tests/run_detail_list_regression.py

var failures = 0
var checks = 0
func expect<T: Equatable>(_ actual: T, _ expected: T, _ what: String) {
    checks += 1
    if actual != expected {
        failures += 1
        print("FAILED \(what)\n  expected \(expected)\n  actual   \(actual)")
    }
}
let us = Locale(identifier: "en_US")

expect(DetailListFormat.duration(0.4), "0:01", "very short video")
expect(DetailListFormat.duration(65.4), "1:05", "minutes")
expect(DetailListFormat.duration(3599.6), "1:00:00", "rounding up to an hour")
expect(DetailListFormat.duration(0), "", "no duration")
expect(DetailListFormat.duration(.nan), "", "invalid duration")

func video(_ width: Double, _ height: Double) -> String { DetailListFormat.resolution(width: width, height: height, isVideo: true, locale: us) }
expect(video(3840, 2160), "4K", "4K")
expect(video(2160, 3840), "4K", "4K portrait")
expect(video(4096, 2160), "4K", "DCI 4K")
expect(video(2720, 1530), "2.7K", "DJI 2.7K")
expect(video(5312, 2988), "5.3K", "GoPro 5.3K")
expect(video(7680, 4320), "8K", "8K")
expect(video(2560, 1440), "1440p", "1440p")
expect(video(1920, 1080), "1080p", "1080p")
expect(video(1920, 804), "1080p", "wide 1080p")
expect(video(1440, 1080), "1080p", "4:3 1080p")
expect(video(1280, 720), "720p", "720p")
expect(video(640, 480), "480p", "480p")
expect(DetailListFormat.resolution(width: 6000, height: 4000, isVideo: false, locale: us), "24.0 MP", "photo")
expect(DetailListFormat.resolution(width: 6000, height: 4000, isVideo: false, locale: Locale(identifier: "nl_BE")), "24,0 MP", "photo in Dutch")
expect(DetailListFormat.resolution(width: 200, height: 100, isVideo: false, locale: us), "0.02 MP", "tiny picture")
expect(DetailListFormat.resolution(width: 20, height: 20, isVideo: false, locale: us), "", "icon")
expect(DetailListFormat.dimensions(width: 6000, height: 4000), "6000 × 4000", "dimensions")

func ratio(_ width: Double, _ height: Double) -> String { DetailListFormat.ratio(width: width, height: height, locale: us) }
expect(ratio(6000, 4000), "3:2", "3:2")
expect(ratio(4000, 6000), "2:3", "2:3")
expect(ratio(4032, 3024), "4:3", "4:3")
expect(ratio(1080, 1920), "9:16", "9:16")
expect(ratio(1366, 768), "16:9", "almost 16:9")
expect(ratio(500, 500), "1:1", "square")
expect(ratio(1850, 1000), "1.85:1", "uncommon")
expect(ratio(1000, 4500), "1:4.50", "tall")
expect(ratio(0, 10), "", "unknown size")

let everything = Set(DetailListColumn.allCases)
for width in stride(from: 0.0, through: 3000.0, by: 7) {
    for visible in [everything, DetailListColumn.defaultVisible, [.name]] {
        let placed = DetailListFormat.place(visible, widths: [.kind: 400], totalWidth: width)
        var x = DetailListFormat.leadingSpace
        var isContiguous = placed.first?.column == .name
        for placement in placed {
            isContiguous = isContiguous && abs(placement.x - x) < 0.001 && placement.width >= 0
            x += placement.width
        }
        let end = max(DetailListFormat.leadingSpace, width - DetailListFormat.trailingSpace)
        expect(isContiguous && abs(x - end) < 0.001, true, "columns fill \(width) without gaps")
        if width > 250 { expect(placed[0].width >= DetailListColumn.name.defaultWidth - 0.001, true, "name stays readable at \(width)") }
    }
}
expect(DetailListFormat.place(everything, widths: [:], totalWidth: 3000).count, DetailListColumn.allCases.count, "all columns fit in a wide window")
expect(DetailListFormat.place(everything, widths: [:], totalWidth: 450).map { $0.column }.prefix(2), [.name, .modified], "first columns stay in a narrow window")

print(failures == 0 ? "All \(checks) checks passed" : "\(failures) of \(checks) checks failed")
exit(failures == 0 ? 0 : 1)
