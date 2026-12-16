import CoreImage
import XCTest
@testable import SpotterCore

/// The color graphs, skin tones, and picking something white.
final class SkinToneTests: XCTestCase {
    private func tone(_ r: Double, _ g: Double, _ b: Double) -> SkinTone { SkinTone(red: log2(r / g), blue: log2(b / g)) }

    /// Skin under neutral light, from light to deep.
    private let people: [(String, Double, Double, Double)] = [
        ("light", 188, 146, 127), ("light pink", 184, 140, 126), ("East Asian", 176, 136, 114), ("olive", 160, 126, 86),
        ("South Asian", 151, 110, 87), ("brown", 130, 92, 67), ("dark", 116, 82, 64), ("darker", 96, 65, 52), ("deep", 58, 49, 42)]

    func testEveryShadeOfSkinIsNatural() {
        for (name, r, g, b) in people {
            let t = tone(r, g, b)
            XCTAssertEqual(t.verdict, .natural, "\(name): \(t.place.angle) \(t.place.strength)")
        }
    }

    func testTintsAreNamed() {
        func words(_ r: Double, _ g: Double, _ b: Double) -> String { tone(r, g, b).verdict.words }
        XCTAssertEqual(words(200, 175, 120), "Skin looks a little too green.")
        XCTAssertEqual(words(200, 112, 140), "Skin looks too pink.")
        XCTAssertEqual(words(150, 148, 180), "Skin looks too blue.")
        XCTAssertEqual(words(150, 148, 149), "Skin looks gray, with hardly any color.")
        XCTAssertEqual(tone(90, 60, 220).verdict, .coloredLight)
        XCTAssertEqual(tone(60, 200, 70).verdict, .coloredLight)
    }

    func testTheTargetIsNatural() {
        for (_, r, g, b) in people {
            let green = tone(r, g * 1.2, b)
            XCTAssertEqual(green.target.place.angle, SkinTone.line, accuracy: 0.01)
            XCTAssertEqual(green.target.verdict, .natural)
            XCTAssertTrue((0.16...0.29).contains(green.target.place.strength), "as strong as skin usually is")
        }
    }

    func testEyesBeardAndShineAreLeftOut() throws {
        var px: [UInt8] = []
        for i in 0..<1000 { px += i % 10 < 2 ? [25, 22, 24, 255] : i % 10 == 2 ? [240, 238, 236, 255] : [151, 110, 87, 255] }
        let t = try XCTUnwrap(SkinTone(rgba: px))
        XCTAssertEqual(t.red, log2(151.0 / 110), accuracy: 0.01)
        XCTAssertEqual(t.blue, log2(87.0 / 110), accuracy: 0.01)
        XCTAssertNil(SkinTone(rgba: [UInt8](repeating: 0, count: 4000)), "too dark to say")
    }

    func testGraphs() throws {
        // Half deep gray, half a strong red.
        var px: [UInt8] = []
        for i in 0..<1000 { px += i < 500 ? [64, 64, 64, 255] : [200, 30, 30, 255] }
        let r = try XCTUnwrap(ColorReading(rgba: px))
        let side = ColorReading.colorSide
        XCTAssertEqual(r.colors[side / 2 * side + side / 2], 1, "gray is in the middle")
        let red = try XCTUnwrap(r.colors.indices.first { r.colors[$0] > 0 && $0 != side / 2 * side + side / 2 })
        XCTAssertLessThan(red / side, 4, "red is at the top")
        XCTAssertEqual(r.light[16], 1)
        XCTAssertNil(r.face)
        XCTAssertNotNil(r.skinFixRefusal)
        XCTAssertNotNil(ColorReading(rgba: [UInt8](repeating: 0, count: 400)), "a black picture still has a graph")
    }

    func testDarkSkinIsNotCalledDark() throws {
        var r = try XCTUnwrap(ColorReading(rgba: [UInt8](repeating: 60, count: 4000)))
        r.face = FaceReading(box: .zero, skin: tone(58, 49, 42), brightness: 0.2)
        XCTAssertEqual(r.lightWords, "The brightness of the face looks fine.")
        r.brightness = 0.5
        XCTAssertEqual(r.lightWords, "The face is darker than what's around it.")
        r.face?.tooBright = 0.2
        XCTAssertEqual(r.lightWords, "Part of the face is too bright to show detail.")
    }

    func testPicksTheRightFace() {
        let big = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.3), small = CGRect(x: 0.7, y: 0.2, width: 0.05, height: 0.08)
        XCTAssertEqual(FaceFinder.pick([big, small], target: nil), big)
        XCTAssertEqual(FaceFinder.pick([big, small], target: CGRect(x: 0.6, y: 0.15, width: 0.25, height: 0.5)), small)
        XCTAssertEqual(FaceFinder.pick([big, small], target: nil, last: small), small)
        XCTAssertNil(FaceFinder.pick([big], target: nil, last: small), "someone else's face isn't a stand-in")
    }

    // MARK: Changing the camera

    func testSpotsThatCantBeWhite() {
        func read(_ a: [UInt8], _ b: [UInt8]? = nil) -> WhiteSpot.Refusal? {
            var px: [UInt8] = []
            for i in 0..<576 { px += (i % 2 == 0 ? a : b ?? a) + [255] }
            if case .failure(let why) = WhiteSpot.read(rgba: px) { return why } else { return nil }
        }
        XCTAssertNil(read([200, 170, 130]), "white under a warm light")
        XCTAssertNil(read([90, 92, 95]), "gray works too")
        XCTAssertEqual(read([255, 255, 250]), .tooBright)
        XCTAssertEqual(read([12, 12, 12]), .tooDark)
        XCTAssertEqual(read([200, 60, 50]), .colored)
        XCTAssertEqual(read([220, 220, 220], [60, 60, 60]), .mixed)
    }

    private func area(_ p: PretendPicture, _ r: Double, _ g: Double, _ b: Double, _ meter: PictureMeter) -> [UInt8] {
        let image = CIImage(color: CIColor(red: r, green: g, blue: b)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        return meter.pixels(p.shown(image), area: CGRect(x: 0, y: 0, width: 1, height: 1), width: 24, height: 24)
    }

    func testPickingWhiteTakesTheTintOut() async throws {
        for manual in [true, false] {
            let cam = PretendPicture(), meter = PictureMeter()
            cam.setLight(red: 1.35, blue: 0.75)
            if manual { cam.set(.whiteBalance(.manual)) } else { cam.set(.whiteBalance(.indoor)) }
            let r = await PictureMatcher(camera: cam, settle: 0, parts: [.color], look: {
                guard case .success(let spot) = WhiteSpot.read(rgba: self.area(cam, 0.5, 0.5, 0.5, meter)) else { return nil }
                return (spot, spot.with(red: 0, blue: 0))
            }).run()
            XCTAssertEqual(r.outcome, .matched, "\(String(describing: r.end))")
            let px = area(cam, 0.5, 0.5, 0.5, meter)
            XCTAssertEqual(Double(px[0]), Double(px[1]), accuracy: 5)
            XCTAssertEqual(Double(px[2]), Double(px[1]), accuracy: 5)
            XCTAssertEqual(cam.current.brightness, 5, "only color changes")
            XCTAssertEqual(cam.current.colorStrength, 8)
        }
    }

    func testFixingSkinPutsItOnTheLine() async throws {
        for (name, r, g, b) in people {
            let cam = PretendPicture(), meter = PictureMeter()
            // A camera that's far too green.
            cam.setLight(red: 0.6, blue: 0.85)
            cam.set(.whiteBalance(.manual))
            let start = try XCTUnwrap(SkinTone(rgba: area(cam, r / 255, g / 255, b / 255, meter)))
            XCTAssertNotEqual(start.verdict, .natural, name)
            XCTAssertNotEqual(start.verdict, .coloredLight, name)
            let target = start.target
            let end = await PictureMatcher(camera: cam, settle: 0, parts: [.color], look: {
                let px = self.area(cam, r / 255, g / 255, b / 255, meter)
                guard let skin = SkinTone(rgba: px), let all = PictureReading(rgba: px) else { return nil }
                return (all.with(red: skin.red, blue: skin.blue), all.with(red: target.red, blue: target.blue))
            }).run()
            XCTAssertEqual(end.outcome, .matched, "\(name) \(String(describing: end.end))")
            let now = try XCTUnwrap(SkinTone(rgba: area(cam, r / 255, g / 255, b / 255, meter)))
            XCTAssertEqual(now.verdict, .natural, "\(name): \(now.place.angle)")
        }
    }
}
