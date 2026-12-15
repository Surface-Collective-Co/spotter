import XCTest
@testable import SpotterCore

final class ProgramMatcherTests: XCTestCase {
    /// A made-up picture with detail everywhere (seeded, so tests repeat).
    func picture(_ seed: UInt64) -> Thumb {
        var x = seed &* 6364136223846793005 &+ 1442695040888963407
        var luma: [Float] = []
        for _ in 0..<(Thumb.width * Thumb.height) {
            x = x &* 6364136223846793005 &+ 1442695040888963407
            luma.append(Float((x >> 33) % 1000) / 1000)
        }
        return Thumb(luma: luma)
    }

    /// The program feed's version: brighter, flatter, and lyrics over the bottom third.
    func onProgram(_ t: Thumb) -> Thumb {
        var l = t.luma.map { 0.05 + 0.85 * $0 }
        for y in (Thumb.height * 2 / 3)..<Thumb.height {
            for x in 0..<Thumb.width { l[y * Thumb.width + x] = x % 8 < 5 ? 0.95 : 0.05 }
        }
        return Thumb(luma: l)
    }

    func mix(_ a: Thumb, _ b: Thumb) -> Thumb { Thumb(luma: zip(a.luma, b.luma).map { ($0 + $1) / 2 }) }

    let cam1 = UUID(), cam2 = UUID(), cam3 = UUID()

    func matcher() -> ProgramMatcher {
        var m = ProgramMatcher()
        m.addCamera(cam1, picture(1), at: 0)
        m.addCamera(cam2, picture(2), at: 0)
        m.addCamera(cam3, picture(3), at: 0)
        return m
    }

    func testFindsTheCameraUnderLyrics() {
        var m = matcher()
        XCTAssertEqual(m.judge(program: onProgram(picture(2)), at: 0), .unsure)   // once isn't enough
        XCTAssertEqual(m.lastReading, .camera(cam2))
        XCTAssertEqual(m.judge(program: onProgram(picture(2)), at: 0.25), .camera(cam2))
        XCTAssertEqual(m.cameraOnAir, cam2)
        XCTAssertGreaterThan(m.scores[cam2]!, 0.9)
        XCTAssertLessThan(m.scores[cam1]!, 0.35)
    }

    func testSomethingElseAndBlack() {
        var m = matcher()
        m.judge(program: picture(2), at: 0)
        m.judge(program: picture(2), at: 0.25)
        // Slides: like none of the cameras.
        m.judge(program: picture(99), at: 0.5)
        XCTAssertEqual(m.judge(program: picture(99), at: 0.75), .other)
        XCTAssertNil(m.cameraOnAir)
        // Black is believed at once.
        XCTAssertEqual(m.judge(program: Thumb(luma: Array(repeating: 0.01, count: Thumb.width * Thumb.height)), at: 1), .black)
        // A dim stage, with some detail, is not black.
        let dim = Thumb(luma: picture(1).luma.map { 0.02 + 0.1 * $0 })
        m.judge(program: dim, at: 1.25)
        XCTAssertNotEqual(m.lastReading, .black)
    }

    func testAMixIsUnsureThenLetsGo() {
        var m = matcher()
        m.judge(program: picture(1), at: 0)
        m.judge(program: picture(1), at: 0.25)
        XCTAssertEqual(m.judge(program: mix(picture(1), picture(2)), at: 0.5), .camera(cam1))   // keeps what it had
        XCTAssertEqual(m.lastReading, .unsure)
        XCTAssertEqual(m.judge(program: mix(picture(1), picture(2)), at: 3.6), .unsure)        // too long: lets go
    }

    func testOnlyRecentCameraPicturesCount() {
        var m = ProgramMatcher()
        m.addCamera(cam1, picture(1), at: 0)
        m.addCamera(cam1, picture(5), at: 5)   // the first is now too old
        m.judge(program: picture(1), at: 5)
        XCTAssertEqual(m.lastReading, .other)
    }

    func testFrozenOnlyWhenTheCameraMovesOn() {
        var m = ProgramMatcher()
        m.addCamera(cam1, picture(1), at: 0)
        for i in 0...48 { m.judge(program: picture(1), at: Double(i) * 0.25) }
        XCTAssertFalse(m.frozen, "a still camera on a still program is fine")
        m.addCamera(cam1, picture(7), at: 12)
        m.judge(program: picture(1), at: 12.25)
        XCTAssertTrue(m.frozen)
        m.judge(program: picture(7), at: 12.5)
        XCTAssertFalse(m.frozen)
    }

    func testSettingsWithoutAProgramFeedStillLoad() throws {
        let old = #"{"cameras":[],"jobs":{},"switcher":{},"mode":"manual"}"#
        let s = try JSONDecoder().decode(SpotterSettings.self, from: Data(old.utf8))
        XCTAssertEqual(s.programFeed, ProgramFeedConfig())
        let c = try JSONDecoder().decode(ProgramFeedConfig.self, from: Data(#"{"input":"DeckLink Quad (8)"}"#.utf8))
        XCTAssertEqual(c.input, "DeckLink Quad (8)")
        XCTAssertFalse(c.enabled)
    }
}
