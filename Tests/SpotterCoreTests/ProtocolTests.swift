import XCTest
@testable import SpotterCore

final class ViscaTests: XCTestCase {
    func testPanTiltDrive() {
        XCTAssertEqual(Visca.panTiltDrive(panSpeed: 0x10, tiltSpeed: 0x05, pan: .left, tilt: .up),
                       [0x81, 0x01, 0x06, 0x01, 0x10, 0x05, 0x01, 0x01, 0xFF])
        XCTAssertEqual(Visca.panTiltStop(), [0x81, 0x01, 0x06, 0x01, 0x01, 0x01, 0x03, 0x03, 0xFF])
        // Speeds are clamped into the camera's 1...0x18 range.
        XCTAssertEqual(Visca.panTiltDrive(panSpeed: 0, tiltSpeed: 0x40, pan: .right, tilt: .stop)[4...5], [0x01, 0x18])
    }

    func testAbsolutePositionUsesTwosComplementNibbles() {
        let m = Visca.absolutePosition(panSpeed: 0x0C, tiltSpeed: 0x0A, pan: -1, tilt: 0x3840)
        XCTAssertEqual(m, [0x81, 0x01, 0x06, 0x02, 0x0C, 0x0A, 0x0F, 0x0F, 0x0F, 0x0F, 0x03, 0x08, 0x04, 0x00, 0xFF])
        // Out-of-range positions are clamped to the camera's limits.
        let clamped = Visca.absolutePosition(panSpeed: 1, tiltSpeed: 1, pan: 99999, tilt: -99999)
        XCTAssertEqual(Array(clamped[6..<10]), Visca.nibbles(0x6A40))
        XCTAssertEqual(Array(clamped[10..<14]), Visca.nibbles(UInt16(bitPattern: Int16(-0x12C0))))
    }

    func testZoomAndPresets() {
        XCTAssertEqual(Visca.zoomTele(speed: 3), [0x81, 0x01, 0x04, 0x07, 0x23, 0xFF])
        XCTAssertEqual(Visca.zoomWide(speed: 9), [0x81, 0x01, 0x04, 0x07, 0x37, 0xFF])
        XCTAssertEqual(Visca.zoomDirect(0x4000), [0x81, 0x01, 0x04, 0x47, 0x04, 0x00, 0x00, 0x00, 0xFF])
        XCTAssertEqual(Visca.presetRecall(5), [0x81, 0x01, 0x04, 0x3F, 0x02, 0x05, 0xFF])
        XCTAssertEqual(Visca.presetRecall(130), [0x81, 0x01, 0x04, 0x3F, 0x12, 0x02, 0xFF])
        XCTAssertEqual(Visca.presetSet(1), [0x81, 0x01, 0x04, 0x3F, 0x01, 0x01, 0xFF])
    }

    func testReplies() {
        XCTAssertEqual(ViscaReply([0x90, 0x41, 0xFF]), .ack(socket: 1))
        XCTAssertEqual(ViscaReply([0x90, 0x51, 0xFF]), .completion(socket: 1))
        XCTAssertEqual(ViscaReply([0x90, 0x60, 0x02, 0xFF]), .error(code: 2))
        XCTAssertEqual(ViscaReply([0x90, 0x50, 0x02, 0xFF]), .inquiryData([0x02]))
        XCTAssertNotNil(ViscaReply([0x90, 0x60, 0x41, 0xFF]).errorDescription)
        XCTAssertEqual(ViscaReply([0x12]), .unknown([0x12]))
    }

    func testPositionParsing() {
        let data: [UInt8] = [0x0F, 0x0F, 0x0F, 0x0E, 0x00, 0x01, 0x00, 0x00]
        let pt = PTZPosition.parsePanTilt(data)
        XCTAssertEqual(pt?.pan, -2)
        XCTAssertEqual(pt?.tilt, 0x100)
        XCTAssertEqual(PTZPosition.parseZoom([0x02, 0x00, 0x00, 0x00]), 0x2000)
    }

    func testViscaIPFraming() {
        let m = ViscaIP.Message(type: .command, sequence: 0x0102_0304, payload: Visca.home())
        let bytes = ViscaIP.encode(m)
        XCTAssertEqual(Array(bytes[0..<8]), [0x01, 0x00, 0x00, 0x05, 0x01, 0x02, 0x03, 0x04])
        XCTAssertEqual(ViscaIP.decode(bytes), m)
        XCTAssertNil(ViscaIP.decode([0x01, 0x00, 0x00]))
        XCTAssertNil(ViscaIP.decode([0x09, 0x09, 0x00, 0x01, 0, 0, 0, 1, 0xFF]))  // unknown payload type
    }

    func testSpeedCurveIsGentleForSmallMoves() {
        XCTAssertEqual(viscaSpeed(0, max: 24), 1)
        XCTAssertEqual(viscaSpeed(1, max: 24), 24)
        XCTAssertEqual(viscaSpeed(-1, max: 20), 20)
        XCTAssertLessThan(viscaSpeed(0.3, max: 24), 4)
        XCTAssertEqual(viscaZoomSpeed(1), 7)
        XCTAssertEqual(viscaZoomSpeed(0.1), 0)
    }

    func testDriveMessageDirections() {
        XCTAssertEqual(ViscaPTZ.driveMessage((0, 0), maxPan: 24, maxTilt: 20), Visca.panTiltStop())
        let right = ViscaPTZ.driveMessage((0.5, 0), maxPan: 24, maxTilt: 20)
        XCTAssertEqual(right[6], 0x02)
        XCTAssertEqual(right[7], 0x03)
        let downLeft = ViscaPTZ.driveMessage((-0.5, -0.5), maxPan: 24, maxTilt: 20)
        XCTAssertEqual(downLeft[6], 0x01)
        XCTAssertEqual(downLeft[7], 0x02)
        XCTAssertEqual(ViscaPTZ.zoomMessage(0.5), Visca.zoomTele(speed: 3))
        XCTAssertEqual(ViscaPTZ.zoomMessage(-1), Visca.zoomWide(speed: 7))
        XCTAssertEqual(ViscaPTZ.zoomMessage(0.01), Visca.zoomStop())
    }
}

final class RossTests: XCTestCase {
    func testCommands() {
        XCTAssertEqual(RossTalk.take(me: 1, source: "IN:3", smooth: true), ["XPT ME:1:PST:IN:3", "MEAUTO ME:1"])
        XCTAssertEqual(RossTalk.take(me: 2, source: "MS:1", smooth: false), ["XPT ME:2:PST:MS:1", "MECUT ME:2"])
        XCTAssertEqual(RossTalk.program(me: 1, source: "BK"), "XPT ME:1:PGM:BK")
        XCTAssertEqual(RossTalk.keyAutoOn(me: 1, key: 2), "KEYAUTOON ME:1:2")
        XCTAssertEqual(RossTalk.transitionRate(me: 1, frames: 30), "TRANSRATE ME:1:30")
        XCTAssertEqual(RossTalk.customControl(bank: 1, number: 5), "CC 1:05")
        XCTAssertEqual(RossTalk.inputNumber("IN:12"), 12)
        XCTAssertNil(RossTalk.inputNumber("MS:1"))
    }

    func testTSLRoundTrip() {
        let e = TallyEntry(address: 3, program: true, preview: false, label: "CAM 3")
        let bytes = TSL31.encode(e)
        XCTAssertEqual(bytes.count, 18)
        XCTAssertEqual(bytes[0], 0x83)
        XCTAssertEqual(TSL31.parse(bytes), e)
    }

    func testTSLTallyBits() {
        // Ross: tally 1 = preview, tally 2 = program.
        var m = TSL31.encode(TallyEntry(address: 1, program: false, preview: false, label: ""))
        m[1] = 0x01
        XCTAssertEqual(TSL31.parse(m)?.preview, true)
        XCTAssertEqual(TSL31.parse(m)?.program, false)
        m[1] = 0x02
        XCTAssertEqual(TSL31.parse(m)?.program, true)
    }

    func testTSLStreamResyncsAfterJunk() {
        let a = TSL31.encode(TallyEntry(address: 1, program: true, preview: false, label: "CAM 1"))
        let b = TSL31.encode(TallyEntry(address: 2, program: false, preview: true, label: "CAM 2"))
        var buffer: [UInt8] = [0x01, 0x02, 0x41] + a + b.prefix(7)
        let first = TSL31.split(&buffer)
        XCTAssertEqual(first.map(\.address), [1])
        buffer += b.dropFirst(7)
        XCTAssertEqual(TSL31.split(&buffer).map(\.address), [2])
        XCTAssertTrue(buffer.isEmpty)
    }

    func testTallyBoard() {
        let board = TallyBoard()
        XCTAssertFalse(board.isReceiving())
        board.apply(TallyEntry(address: 2, program: true, preview: false, label: "CAM 2"))
        board.apply(TallyEntry(address: 110, program: true, preview: false, label: "PGM"))
        XCTAssertTrue(board.isReceiving())
        XCTAssertTrue(board.isOnProgram(input: 2))
        XCTAssertFalse(board.isOnProgram(input: 1))
        XCTAssertEqual(board.programInputs, [2])
    }
}
