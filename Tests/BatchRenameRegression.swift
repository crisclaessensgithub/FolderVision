
// Run with: python3 Tests/run_batch_rename_regression.py

var failures = 0
var checks = 0
func expect<T: Equatable>(_ actual: T, _ expected: T, _ what: String) {
    checks += 1
    if actual != expected {
        failures += 1
        print("FAILED \(what)\n  expected \(expected)\n  actual   \(actual)")
    }
}

func element(_ kind: BatchRenameElementKind, _ update: (inout BatchRenameElement) -> Void = { _ in }) -> BatchRenameElement {
    var element = BatchRenameElement(kind)
    update(&element)
    return element
}
func text(_ value: String) -> BatchRenameElement { element(.text) { $0.text = value } }

let parser = DateFormatter()
parser.locale = Locale(identifier: "en_US_POSIX")
parser.dateFormat = "yyyy-MM-dd HH:mm:ss"
let shot = parser.date(from: "2026-12-22 14:05:09")!

func photo(_ name: String, in folder: String = "/photos") -> BatchRenameItem {
    var item = BatchRenameItem(url: URL(fileURLWithPath: folder + "/" + name, isDirectory: false))
    item.taken = shot
    return item
}
func names(_ items: [BatchRenameItem], _ elements: [BatchRenameElement], windows: Bool = true) -> [String] {
    BatchRenameEngine.newNames(for: items, settings: BatchRenameSettings(elements: elements, isWindowsCompatible: windows)).map { $0.name }
}

// MARK: Naming

let two = [photo("DSC_1.JPG"), photo("DSC_2.mov")]
expect(names(two, [element(.dateTime), text("_holiday-"), element(.sequenceNumber)]),
       ["20261222_holiday-001.JPG", "20261222_holiday-002.mov"], "date, text and padded number")
expect(names(two, [text("a"), element(.sequenceNumber) { $0.digits = 1; $0.start = 9 }]), ["a9.JPG", "a10.mov"], "number without leading zeros")
expect(names(two, [text("a"), element(.sequenceNumber) { $0.digits = 2; $0.start = 99 }]), ["a99.JPG", "a100.mov"], "number grows beyond its digits")
expect(names(two, [element(.sequenceNumber) { $0.digits = 6; $0.start = 0 }]), ["000000.JPG", "000001.mov"], "six digits from zero")
expect((0..<4).map { BatchRenameEngine.letters(at: $0, start: "y") }, ["y", "z", "aa", "ab"], "letters")
expect(BatchRenameEngine.letters(at: 0, start: "?"), "a", "letters with an unusable start")
expect(names(two, [element(.sequenceLetter) { $0.letterCase = .upper }]), ["A.JPG", "B.mov"], "upper case letters")
expect(names(two, [element(.currentName) { $0.letterCase = .lower }, element(.newExtension) { $0.letterCase = .lower }]), ["dsc_1.jpg", "dsc_2.mov"], "lower case name and extension")
expect(names([two[0]], [element(.currentName), element(.newExtension) { $0.text = ".jpeg" }]), ["DSC_1.jpeg"], "new extension")
expect(names([two[0]], [element(.dateTime) { $0.dateFormat = "yyyy-MM-dd_HH-mm-ss" }]), ["2026-12-22_14-05-09.JPG"], "date and time")
expect(names([two[0]], [element(.folderName), text("-"), element(.currentName)]), ["photos-DSC_1.JPG"], "folder name")

var described = two[0]
described.metadata[.cameraModel] = "X/T5"
described.preservedName = "P1"
expect(names([described], [element(.metadata), text(" "), element(.preservedName)]), ["X-T5 P1.JPG"], "metadata and preserved name")
expect(names(two, [element(.metadata)]), ["", ""], "missing metadata gives an empty name")

func substitution(_ find: String, _ replacement: String, _ update: (inout BatchRenameElement) -> Void = { _ in }) -> BatchRenameElement {
    var result = element(.substitution) { $0.find = find; $0.replacement = replacement }
    update(&result)
    return result
}
let dotted = photo("a.b.A.jpg")
expect(names([dotted], [substitution("a", "$1")]), ["$1.b.A.jpg"], "plain replacement is literal")
expect(names([dotted], [substitution("a", "x") { $0.ignoresCase = true }]), ["x.b.x.jpg"], "ignore case")
expect(names([dotted], [substitution(".", "-") { $0.replacesAll = false }]), ["a-b.A.jpg"], "replace the first only")
expect(names([two[0]], [substitution("([A-Z]+)_(\\d)", "$2-$1") { $0.isRegex = true }]), ["1-DSC.JPG"], "regular expression")
expect(names([two[0]], [substitution("([A-Z])", "<$1>") { $0.isRegex = true; $0.replacesAll = false }], windows: false), ["<D>SC_1.JPG"], "regular expression, first only")
expect(names([two[0]], [text("holiday "), element(.currentName), substitution("DSC_", "") { $0.source = .intermediateName }]), ["holiday 1.JPG"], "substitution in the new name")
expect(BatchRenameEngine.isInvalid(substitution("(", "") { $0.isRegex = true }), true, "invalid expression")
expect(BatchRenameEngine.isInvalid(substitution("(", "")), false, "plain text is never invalid")

expect(names([two[0]], [text("a/b:c?d")]), ["a-b-c-d.JPG"], "illegal characters on Windows")
expect(names([two[0]], [text("a/b:c?d")], windows: false), ["a-b-c?d.JPG"], "illegal characters on macOS")
expect(names([two[0]], [text("con")]), ["con_.JPG"], "reserved name on Windows")
expect(names([two[0]], [text("..a")]), ["a.JPG"], "never hidden")
expect(names([two[0]], [text("été 🏝️")]), ["été 🏝️.JPG"], "accents and emoji")
expect(names([BatchRenameItem(url: URL(fileURLWithPath: "/photos/2024.01 trip"), isDirectory: true)], [element(.currentName), text("x")]), ["2024.01 tripx"], "folder has no extension")
expect(names([photo("README")], [text("x")]), ["x"], "file without extension")

var undated = photo("a.jpg")
undated.taken = nil
undated.created = shot
let fallback = BatchRenameEngine.newNames(for: [undated], settings: .standard)[0]
expect(fallback.name, "20261222_001.jpg", "file date when there is no capture date")
undated.modified = parser.date(from: "2024-05-06 10:00:00")!
expect(BatchRenameEngine.newNames(for: [undated], settings: .standard)[0].name, "20240506_001.jpg", "earlier file date of a copied file")
expect(fallback.missedCaptureDate, true, "missing capture date is reported")
expect(try! JSONDecoder().decode(BatchRenameSettings.self, from: JSONEncoder().encode(BatchRenameSettings.standard)), .standard, "settings survive saving")

// MARK: Files

let fm = FileManager.default
let base = fm.temporaryDirectory.appendingPathComponent("batch-rename-\(UUID().uuidString)", isDirectory: true)
try fm.createDirectory(at: base, withIntermediateDirectories: true)

func folder(_ files: [String]) -> URL {
    let url = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try! fm.createDirectory(at: url, withIntermediateDirectories: true)
    for file in files { try! Data(file.utf8).write(to: url.appendingPathComponent(file)) }
    return url
}
// Every file holds its original name, so a mix-up shows
func contents(_ url: URL) -> [String: String] {
    Dictionary(uniqueKeysWithValues: try! fm.contentsOfDirectory(atPath: url.path).map { ($0, try! String(contentsOf: url.appendingPathComponent($0), encoding: .utf8)) })
}
func items(_ folder: URL, _ files: [String]) -> [BatchRenameItem] {
    files.map { BatchRenameItem(url: folder.appendingPathComponent($0)) }
}
let move: BatchRenameEngine.FileAction = { try fm.moveItem(at: $0, to: $1) }
let copy: BatchRenameEngine.FileAction = { try fm.copyItem(at: $0, to: $1) }
func number(_ start: Int) -> [BatchRenameElement] { [element(.sequenceNumber) { $0.digits = 1; $0.start = start }] }

let shift = folder(["1.jpg", "2.jpg", "3.jpg", "other.jpg"])
let shiftItems = items(shift, ["1.jpg", "2.jpg", "3.jpg"])
let shiftPlan = BatchRenameEngine.plan(items: shiftItems, settings: BatchRenameSettings(elements: number(2)), destinationFolder: nil)
expect(shiftPlan.compactMap { $0.problem }, [], "shifting numbers is no conflict")
let shiftPairs = BatchRenameEngine.pairs(of: shiftPlan)
try BatchRenameEngine.move(shiftPairs, using: move)
expect(contents(shift), ["2.jpg": "1.jpg", "3.jpg": "2.jpg", "4.jpg": "3.jpg", "other.jpg": "other.jpg"], "shifting numbers")
try BatchRenameEngine.move(shiftPairs.map { ($0.target, $0.source) }, using: move)
expect(contents(shift), ["1.jpg": "1.jpg", "2.jpg": "2.jpg", "3.jpg": "3.jpg", "other.jpg": "other.jpg"], "undo")

let swap = folder(["a", "b"])
let swapPairs = [(source: swap.appendingPathComponent("a"), target: swap.appendingPathComponent("b")), (source: swap.appendingPathComponent("b"), target: swap.appendingPathComponent("a"))]
try BatchRenameEngine.move(swapPairs, using: move)
expect(contents(swap), ["a": "b", "b": "a"], "swapping names")

let letterCase = folder(["IMG.JPG"])
let casePlan = BatchRenameEngine.plan(items: items(letterCase, ["IMG.JPG"]), settings: BatchRenameSettings(elements: [element(.currentName) { $0.letterCase = .lower }, element(.newExtension) { $0.letterCase = .lower }]), destinationFolder: nil)
expect(casePlan[0].problem, nil, "changing only the case is no conflict")
try BatchRenameEngine.move(BatchRenameEngine.pairs(of: casePlan), using: move)
expect(contents(letterCase), ["img.jpg": "IMG.JPG"], "changing only the case")

let taken = folder(["x.jpg", "y.jpg", "New.jpg"])
let sameName = BatchRenameSettings(elements: [text("new")])
expect(BatchRenameEngine.plan(items: items(taken, ["x.jpg"]), settings: sameName, destinationFolder: nil)[0].problem, .exists, "existing file, other case")
expect(BatchRenameEngine.plan(items: items(taken, ["x.jpg", "y.jpg"]), settings: sameName, destinationFolder: nil).map { $0.problem }, [.duplicate, .duplicate], "same name twice")
expect(BatchRenameEngine.plan(items: items(taken, ["x.jpg"]), settings: BatchRenameSettings(elements: [text(String(repeating: "a", count: 260))]), destinationFolder: nil)[0].problem, .tooLong, "name too long")
expect(BatchRenameEngine.plan(items: items(taken, ["x.jpg"]), settings: BatchRenameSettings(elements: [text("")]), destinationFolder: nil)[0].problem, .emptyName, "empty name")
expect(BatchRenameEngine.plan(items: items(taken, ["x.jpg"]), settings: BatchRenameSettings(elements: [element(.currentName)], destination: .copy), destinationFolder: taken)[0].problem, .exists, "copy onto itself")
do {
    try BatchRenameEngine.move([(taken.appendingPathComponent("x.jpg"), taken.appendingPathComponent("New.jpg"))], using: move)
    expect(false, true, "must refuse to overwrite")
} catch {}
expect(contents(taken), ["x.jpg": "x.jpg", "y.jpg": "y.jpg", "New.jpg": "New.jpg"], "nothing overwritten")

var nested = items(base, ["outer/in.jpg"])
nested.insert(BatchRenameItem(url: base.appendingPathComponent("outer", isDirectory: true), isDirectory: true), at: 0)
expect(BatchRenameEngine.plan(items: nested, settings: BatchRenameSettings(elements: number(1)), destinationFolder: nil).map { $0.problem }, [nil, .insideSelectedFolder], "file inside a selected folder")

// Fail at every possible step and check that everything is put back
let sources = ["1.jpg", "2.jpg", "3.jpg", "z.jpg"]
let original = Dictionary(uniqueKeysWithValues: sources.map { ($0, $0) })
var step = 1
while true {
    let broken = folder(sources)
    let plan = BatchRenameEngine.plan(items: items(broken, sources), settings: BatchRenameSettings(elements: number(2)), destinationFolder: nil)
    var count = 0
    var failed = false
    do {
        try BatchRenameEngine.move(BatchRenameEngine.pairs(of: plan)) { source, target in
            count += 1
            if count == step { throw CocoaError(.fileWriteNoPermission) }
            try fm.moveItem(at: source, to: target)
        }
    } catch let failure as BatchRenameEngine.Failure {
        failed = true
        expect(failure.stranded.count, 0, "nothing stranded after failing at step \(step)")
        expect(contents(broken), original, "everything back after failing at step \(step)")
    }
    if !failed { break }
    step += 1
}
expect(step > 5, true, "several failure points were tried")

let raw = folder(["r.cr2", "r.xmp"])
var rawItem = items(raw, ["r.cr2"])[0]
rawItem.sidecar = raw.appendingPathComponent("r.xmp")
let destination = folder([])
let rawPlan = BatchRenameEngine.plan(items: [rawItem], settings: BatchRenameSettings(elements: number(7), destination: .copy), destinationFolder: destination)
try BatchRenameEngine.copy(BatchRenameEngine.pairs(of: rawPlan), using: copy, removing: { try fm.removeItem(at: $0) })
expect(contents(destination), ["7.cr2": "r.cr2", "7.xmp": "r.xmp"], "copy with sidecar")
expect(contents(raw), ["r.cr2": "r.cr2", "r.xmp": "r.xmp"], "copying keeps the originals")

let partial = folder([])
do {
    try BatchRenameEngine.copy([(raw.appendingPathComponent("r.cr2"), partial.appendingPathComponent("1")), (raw.appendingPathComponent("missing"), partial.appendingPathComponent("2"))], using: copy, removing: { try fm.removeItem(at: $0) })
    expect(false, true, "copying a missing file must fail")
} catch {}
expect(contents(partial), [:], "failed copy is cleaned up")

let movedTo = folder([])
let movePlan = BatchRenameEngine.plan(items: [rawItem], settings: BatchRenameSettings(elements: number(1), destination: .move), destinationFolder: movedTo)
try BatchRenameEngine.move(BatchRenameEngine.pairs(of: movePlan), using: move)
expect(contents(movedTo), ["1.cr2": "r.cr2", "1.xmp": "r.xmp"], "move to another folder")
expect(contents(raw), [:], "moved files are gone from the old folder")

let many = folder((1...3000).map { "IMG_\($0).jpg" })
let manyItems = items(many, (1...3000).map { "IMG_\($0).jpg" })
let started = Date()
let manyPlan = BatchRenameEngine.plan(items: manyItems, settings: .standard, destinationFolder: nil)
print("Preview of 3000 files: \(Int(Date().timeIntervalSince(started) * 1000)) ms (debug build)")
expect(Set(manyPlan.map { $0.target.path }).count, 3000, "3000 different names")

expect(BatchRenameEngine.csv([BatchRenamePlanItem(source: URL(fileURLWithPath: "/a\"b"), target: URL(fileURLWithPath: "/c"), oldBaseName: "")], header: ["o", "n"]), "\"o\",\"n\"\r\n\"/a\"\"b\",\"/c\"\r\n", "CSV")

try? fm.removeItem(at: base)
print(failures == 0 ? "All \(checks) checks passed" : "\(failures) of \(checks) checks failed")
exit(failures == 0 ? 0 : 1)
