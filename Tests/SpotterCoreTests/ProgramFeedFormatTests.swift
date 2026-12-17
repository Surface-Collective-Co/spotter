import XCTest
@testable import SpotterCore

final class ProgramFeedFormatTests: XCTestCase {
    func f(_ w: Int, _ h: Int, _ r: Double, _ i: Bool = false) -> VideoFormatInfo {
        VideoFormatInfo(width: w, height: h, maxRate: r, interlaced: i)
    }

    func testLabels() {
        XCTAssertEqual(f(1920, 1080, 29.97, true).label, "1080i59.94")
        XCTAssertEqual(f(1920, 1080, 59.94, true).label, "1080i59.94")
        XCTAssertEqual(f(1920, 1080, 30).label, "1080p30")
        XCTAssertEqual(f(1280, 720, 59.94).label, "720p59.94")
    }

    func testTries1080i5994FirstAndSkipsCurrent() {
        let formats = [f(1920, 1080, 30), f(1280, 720, 59.94), f(1920, 1080, 29.97, true), f(720, 486, 29.97, true), f(1920, 1080, 25, true)]
        let order = VideoFormatInfo.tryOrder(formats, current: 0)
        XCTAssertEqual(order.first, 2)
        XCTAssertFalse(order.contains(0))
        XCTAssertEqual(Set(order), [1, 2, 3, 4])
        XCTAssertEqual(order[1], 4) // still 1080 before the 720 and SD ones
    }

    func testSameFormatListedTwiceIsTriedOnce() {
        let formats = [f(1920, 1080, 30), f(1920, 1080, 29.97, true), f(1920, 1080, 29.97, true), f(1920, 1080, 30)]
        XCTAssertEqual(VideoFormatInfo.tryOrder(formats, current: 0), [1])
    }
}

final class FormatChoiceTests: XCTestCase {
    func testLabelsComeApart() {
        let p = VideoFormatInfo.parse("1080i59.94")
        XCTAssertEqual(p?.height, 1080)
        XCTAssertEqual(p?.interlaced, true)
        XCTAssertEqual(p?.rate ?? 0, 59.94, accuracy: 0.001)
        XCTAssertNil(VideoFormatInfo.parse("NTSC"))
    }

    func testMacRoundsRatesButScanAndSizeMustMatch() {
        // macOS lists 1080i59.94 as "1080i60".
        XCTAssertTrue(VideoFormatInfo.same("1080i59.94", "1080i60"))
        XCTAssertFalse(VideoFormatInfo.same("1080i59.94", "1080p59.94"))
        XCTAssertFalse(VideoFormatInfo.same("1080i59.94", "1080i50"))
        XCTAssertFalse(VideoFormatInfo.same("1080p59.94", "720p59.94"))
        XCTAssertTrue(VideoFormatInfo(width: 1920, height: 1080, maxRate: 30, interlaced: true).matches("1080i59.94"))
    }

    func testNearestPrefersTheExactFormat() {
        let offered = ["1080p60", "1080p59.94", "1080i59.94", "720p59.94"]
        XCTAssertEqual(VideoFormatInfo.nearest("1080p59.94", in: offered), "1080p59.94")
        XCTAssertEqual(VideoFormatInfo.nearest("1080i60", in: offered), "1080i59.94")
        XCTAssertNil(VideoFormatInfo.nearest("2160p60", in: offered))
    }

    func testMenuOrderPuts1080FirstAndDropsRepeats() {
        let menu = VideoFormatInfo.sorted(["486i59.94", "720p59.94", "1080p29.97", "1080i59.94", "1080i59.94", "1080p59.94"])
        XCTAssertEqual(menu, ["1080i59.94", "1080p59.94", "1080p29.97", "720p59.94", "486i59.94"])
    }

    func testOldSettingsWithoutAFormatMeanAutomatic() throws {
        let old = try JSONDecoder().decode(ProgramFeedConfig.self, from: Data(#"{"enabled":true,"input":"DeckLink Quad (8)"}"#.utf8))
        XCTAssertEqual(old.format, "")
        let new = try JSONDecoder().decode(ProgramFeedConfig.self, from: Data(#"{"input":"X","format":"1080i59.94"}"#.utf8))
        XCTAssertEqual(new.format, "1080i59.94")
    }
}

/// The direct DeckLink connection, against the pretend driver in Tests/FakeDeckLink.
final class DeckLinkDriverTests: XCTestCase {
    static var framework: String?

    override class func setUp() {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("spotter-fake-decklink-\(ProcessInfo.processInfo.processIdentifier)")
        let p = Process()
        p.executableURL = root.appendingPathComponent("scripts/fake-decklink.sh")
        p.arguments = [out.path]
        p.standardOutput = FileHandle.nullDevice
        if (try? p.run()) != nil {
            p.waitUntilExit()
            if p.terminationStatus == 0 { framework = out.appendingPathComponent("DeckLinkAPI.framework").path }
        }
        if let framework { DeckLinkDirect.useDriver(at: framework) }
    }

    override class func tearDown() {
        DeckLinkDirect.useDriver(at: "/Library/Frameworks/DeckLinkAPI.framework")
    }

    override func setUpWithError() throws {
        try XCTSkipIf(Self.framework == nil, "couldn't build the pretend driver")
    }

    /// 0.10.3 asked "is the driver there?" before loading it, so the answer was always no.
    func testTheFirstQuestionLoadsTheDriver() {
        XCTAssertTrue(DeckLinkDirect.driverPresent)
        XCTAssertEqual(DeckLinkDirect.inputNames(), ["DeckLink Fake (1)", "DeckLink Fake (2)"])
        XCTAssertTrue(DeckLinkDirect.has("Blackmagic DeckLink Fake (1)"))
        XCTAssertEqual(DeckLinkDirect.driverNote, "version 0.0 (pretend)")
    }

    /// Blackmagic's driver can crash the app when a device is let go of (it did in 0.16.0), so
    /// looking inputs up, over and over, must never let go of one.
    func testInputsAreNeverLetGoOf() throws {
        let library = try XCTUnwrap(dlopen(XCTUnwrap(Self.framework) + "/DeckLinkAPI", RTLD_NOW))
        let closed = unsafeBitCast(try XCTUnwrap(dlsym(library, "FakeDeckLinkConnectionsClosed")), to: (@convention(c) () -> Int32).self)
        for _ in 0..<50 {
            XCTAssertEqual(DeckLinkDirect.inputNames().count, 2)
            XCTAssertFalse(DeckLinkDirect.formats("DeckLink Fake (1)").isEmpty)
            XCTAssertNotNil(DeckLinkDirect().open("DeckLink Fake (2)"))   // another app has it
            XCTAssertNotNil(DeckLinkDirect().open("No such input"))
        }
        XCTAssertNil(pictures("DeckLink Fake (1)", format: nil, seconds: 0.2).error)
        XCTAssertEqual(closed(), 0)
    }

    func testAnInputListsItsFormats() {
        XCTAssertEqual(DeckLinkDirect.formats("DeckLink Fake (1)"),
                       ["486i59.94", "1080p23.98", "1080p29.97", "1080i50", "1080i59.94", "1080p59.94", "720p59.94"])
        XCTAssertEqual(DeckLinkDirect.formats("No such input"), [])
    }

    /// "Pictures are flowing", with room for a slow machine (GitHub's gets about 10 in 1.5 s).
    private let flowing = 3

    private func pictures(_ name: String, format: String?, seconds: TimeInterval = 1.5) -> (error: String?, good: Int, noSignal: Int, size: String) {
        let d = DeckLinkDirect()
        let lock = NSLock()
        var good = 0, none = 0, size = ""
        d.onFrame = { pb, noSignal in
            lock.withLock {
                if noSignal { none += 1 } else { good += 1 }
                size = "\(CVPixelBufferGetWidth(pb))x\(CVPixelBufferGetHeight(pb))"
            }
        }
        if let e = d.open(name, format: format) { return (e, 0, 0, "") }
        Thread.sleep(forTimeInterval: seconds)
        d.close()
        return lock.withLock { (nil, good, none, size) }
    }

    func testAutomaticGetsPictures() {
        let r = pictures("DeckLink Fake (1)", format: nil)
        XCTAssertNil(r.error)
        XCTAssertGreaterThan(r.good, flowing)
        XCTAssertEqual(r.size, "1920x1080")
    }

    func testAChosenFormatIsAskedForExactly() {
        let right = pictures("DeckLink Fake (1)", format: "1080i59.94")
        XCTAssertGreaterThan(right.good, flowing)
        // The pretend switcher sends 1080i59.94, so asking for 720p gets "no signal", as on a real card.
        let wrong = pictures("DeckLink Fake (1)", format: "720p59.94")
        XCTAssertNil(wrong.error)
        XCTAssertEqual(wrong.good, 0)
        XCTAssertGreaterThan(wrong.noSignal, flowing)
        XCTAssertEqual(wrong.size, "1280x720")
    }

    func testAFormatTheInputDoesntHaveIsRefusedInWords() {
        let r = pictures("DeckLink Fake (1)", format: "2160p60")
        XCTAssertTrue(r.error?.contains("no 2160p60 format") ?? false, r.error ?? "no error")
    }

    func testAnInputAnotherAppHoldsSaysSo() {
        let r = pictures("DeckLink Fake (2)", format: nil)
        XCTAssertTrue(r.error?.contains("another app") ?? false, r.error ?? "no error")
    }
}

final class DeckLinkNameTests: XCTestCase {
    func testMacAndDriverNamesMatch() {
        XCTAssertEqual(DeckLinkDirect.normalized("Blackmagic DeckLink Quad (8)"), DeckLinkDirect.normalized("DeckLink Quad (8)"))
        XCTAssertNotEqual(DeckLinkDirect.normalized("Blackmagic DeckLink Quad (8)"), DeckLinkDirect.normalized("DeckLink Quad (7)"))
    }

    func testNoDriverMeansNoDriverInputs() {
        // On a Mac without Desktop Video the driver isn't there, and nothing breaks.
        if !DeckLinkDirect.driverPresent { XCTAssertEqual(DeckLinkDirect.inputNames(), []) }
        XCTAssertFalse(DeckLinkDirect.has("FaceTime HD Camera"))
    }
}
