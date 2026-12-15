import XCTest
@testable import SpotterCore

final class SDPTests: XCTestCase {
    func testH264WithParameterSets() {
        let sdp = """
        v=0\r
        o=- 0 0 IN IP4 192.168.1.101\r
        s=Session\r
        m=audio 0 RTP/AVP 97\r
        a=rtpmap:97 MPEG4-GENERIC/48000/2\r
        a=control:track2\r
        m=video 0 RTP/AVP 96\r
        a=rtpmap:96 H264/90000\r
        a=fmtp:96 packetization-mode=1;profile-level-id=640028;sprop-parameter-sets=Z2QAKKzZQHgCJ+X/,aOvjyyLA\r
        a=control:track1\r
        """
        let v = SDPVideo.parse(sdp)
        XCTAssertEqual(v?.codec, .h264)
        XCTAssertEqual(v?.payloadType, 96)
        XCTAssertEqual(v?.control, "track1")
        XCTAssertEqual(v?.parameterSets.count, 2)
        XCTAssertEqual(v?.parameterSets.first.map { NALU.h264Type($0) }, 7)
        XCTAssertEqual(v?.parameterSets.last.map { NALU.h264Type($0) }, 8)
    }

    func testH265() {
        let sdp = """
        m=video 0 RTP/AVP 98
        a=rtpmap:98 H265/90000
        a=fmtp:98 sprop-vps=QAEMAf//AWAAAAMAAAMAAAMAAAMAlqwJ; sprop-sps=QgEBAWAAAAMAAAMAAAMAAAMAlqADwIARB8u602SS; sprop-pps=RAHA8vA8kAA=
        a=control:rtsp://10.0.0.5:8554/hevc/trackID=0
        """
        let v = SDPVideo.parse(sdp)
        XCTAssertEqual(v?.codec, .h265)
        XCTAssertEqual(v?.parameterSets.count, 3)
        XCTAssertEqual(v?.parameterSets.map { NALU.h265Type($0) }, [32, 33, 34])
        XCTAssertEqual(RTSPURL.resolve(control: v?.control, base: "rtsp://x/"), "rtsp://10.0.0.5:8554/hevc/trackID=0")
    }

    func testNoVideo() {
        XCTAssertNil(SDPVideo.parse("m=audio 0 RTP/AVP 97\na=rtpmap:97 PCMU/8000\n"))
    }
}

final class RTSPPartsTests: XCTestCase {
    func testURLWithCredentials() {
        let u = RTSPURL("rtsp://admin:99%2099@192.168.1.101:8557/h264")
        XCTAssertEqual(u?.host, "192.168.1.101")
        XCTAssertEqual(u?.port, 8557)
        XCTAssertEqual(u?.user, "admin")
        XCTAssertEqual(u?.password, "99 99")
        XCTAssertEqual(u?.requestURL, "rtsp://192.168.1.101:8557/h264")
        XCTAssertEqual(RTSPURL("rtsp://cam/live/av0", user: "a", password: "b")?.port, 554)
        XCTAssertNil(RTSPURL("http://cam/"))
    }

    func testResolveControl() {
        XCTAssertEqual(RTSPURL.resolve(control: "track1", base: "rtsp://h/live/av0"), "rtsp://h/live/av0/track1")
        XCTAssertEqual(RTSPURL.resolve(control: "track1", base: "rtsp://h/live/av0/"), "rtsp://h/live/av0/track1")
        XCTAssertEqual(RTSPURL.resolve(control: "*", base: "rtsp://h/x"), "rtsp://h/x")
        XCTAssertEqual(RTSPURL.resolve(control: nil, base: "rtsp://h/x"), "rtsp://h/x")
    }

    /// The worked example from RFC 2617.
    func testDigestMatchesRFC2617() {
        let challenge = "Digest realm=\"testrealm@host.com\", qop=\"auth,auth-int\", nonce=\"dcd98b7102dd2f0e8b11d0f600bfb0c093\", opaque=\"5ccc069c403ebaf9f0171e9517f40e41\""
        var a = RTSPAuth(challenge: challenge, user: "Mufasa", password: "Circle Of Life")!
        let h = a.header(method: "GET", uri: "/dir/index.html", cnonce: "0a4f113b")
        XCTAssertTrue(h.contains("response=\"6629fae49393a05397450978507c4ef1\""), h)
        XCTAssertTrue(h.contains("nc=00000001"))
        XCTAssertTrue(h.contains("opaque=\"5ccc069c403ebaf9f0171e9517f40e41\""))
    }

    func testDigestWithoutQop() {
        var a = RTSPAuth(challenge: "Digest realm=\"IP Camera\", nonce=\"abc\"", user: "admin", password: "9999")!
        let h = a.header(method: "DESCRIBE", uri: "rtsp://c/h264")
        let ha1 = RTSPAuth.md5("admin:IP Camera:9999"), ha2 = RTSPAuth.md5("DESCRIBE:rtsp://c/h264")
        XCTAssertTrue(h.contains("response=\"\(RTSPAuth.md5("\(ha1):abc:\(ha2)"))\""))
        XCTAssertFalse(h.contains("qop"))
    }

    func testBasicAuthAndChallengePreference() {
        var a = RTSPAuth(challenge: "Basic realm=\"cam\"", user: "admin", password: "admin")!
        XCTAssertEqual(a.header(method: "DESCRIBE", uri: "x"), "Basic YWRtaW46YWRtaW4=")
        XCTAssertEqual(RTSPClient.pickChallenge("Basic realm=\"a\", Digest realm=\"b\", nonce=\"n\""), "Digest realm=\"b\", nonce=\"n\"")
    }

    func testStreamParserSplitsResponsesAndRTP() {
        var p = RTSPStreamParser()
        let response = Array("RTSP/1.0 200 OK\r\nCSeq: 2\r\nContent-Length: 4\r\nContent-Base: rtsp://h/x/\r\n\r\nv=0\n".utf8)
        let rtp: [UInt8] = [0x24, 0x00, 0x00, 0x03, 0xAA, 0xBB, 0xCC]
        let all = response + rtp + Array("RTSP/1.0 401 Unauthorized\r\nCSeq: 3\r\n\r\n".utf8)
        // Feed it in awkward pieces, as TCP may deliver it.
        var items: [RTSPStreamParser.Item] = []
        for chunk in stride(from: 0, to: all.count, by: 5) {
            items += p.push(Array(all[chunk..<min(all.count, chunk + 5)]))
        }
        XCTAssertEqual(items.count, 3)
        if case .response(let r) = items[0] {
            XCTAssertEqual(r.status, 200)
            XCTAssertEqual(r.cseq, 2)
            XCTAssertEqual(r.headers["content-base"], "rtsp://h/x/")
            XCTAssertEqual(String(decoding: r.body, as: UTF8.self), "v=0\n")
        } else { XCTFail("expected a response") }
        if case .interleaved(let ch, let payload) = items[1] {
            XCTAssertEqual(ch, 0)
            XCTAssertEqual(payload, [0xAA, 0xBB, 0xCC])
        } else { XCTFail("expected RTP") }
        if case .response(let r) = items[2] { XCTAssertEqual(r.status, 401) } else { XCTFail() }
    }
}

final class DepacketizerTests: XCTestCase {
    func packet(_ payload: [UInt8], seq: UInt16, ts: UInt32 = 1000, marker: Bool = false) -> RTPPacket {
        RTPPacket(marker: marker, payloadType: 96, sequence: seq, timestamp: ts, payload: payload)
    }

    func testRTPHeaderRoundTrip() {
        let p = packet([1, 2, 3], seq: 65535, ts: 0xDEADBEEF, marker: true)
        XCTAssertEqual(RTPPacket(p.encoded()), p)
        XCTAssertNil(RTPPacket([0x00, 0x00]))
    }

    func testH264SingleStapAndFU() {
        var d = RTPDepacketizer(codec: .h264)
        let sps: [UInt8] = [0x67, 1, 2], pps: [UInt8] = [0x68, 3]
        let stap: [UInt8] = [0x78, 0x00, 0x03] + sps + [0x00, 0x02] + pps
        XCTAssertTrue(d.push(packet(stap, seq: 1)).isEmpty)
        // IDR split in three fragments: indicator 0x7C (NRI 3, type 28), header S/E + type 5.
        XCTAssertTrue(d.push(packet([0x7C, 0x85, 0xA1, 0xA2], seq: 2)).isEmpty)
        XCTAssertTrue(d.push(packet([0x7C, 0x05, 0xA3], seq: 3)).isEmpty)
        let units = d.push(packet([0x7C, 0x45, 0xA4], seq: 4, marker: true))
        XCTAssertEqual(units.count, 1)
        XCTAssertEqual(units[0].nalus, [sps, pps, [0x65, 0xA1, 0xA2, 0xA3, 0xA4]])
        XCTAssertTrue(NALU.isKeyframe(units[0].nalus[2], codec: .h264))
        // A plain single-NAL packet.
        let next = d.push(packet([0x41, 0x09], seq: 5, ts: 4000, marker: true))
        XCTAssertEqual(next.first?.nalus, [[0x41, 0x09]])
    }

    func testLostFragmentDropsThatPicture() {
        var d = RTPDepacketizer(codec: .h264)
        _ = d.push(packet([0x7C, 0x85, 0xA1], seq: 10))
        // seq 11 lost
        XCTAssertTrue(d.push(packet([0x7C, 0x45, 0xA3], seq: 12, marker: true)).isEmpty)
        // The next whole picture comes through.
        XCTAssertEqual(d.push(packet([0x41, 0x01], seq: 13, ts: 2000, marker: true)).count, 1)
    }

    func testTimestampChangeFinishesPictureWithoutMarker() {
        var d = RTPDepacketizer(codec: .h264)
        _ = d.push(packet([0x41, 0x01], seq: 1, ts: 100))
        let units = d.push(packet([0x41, 0x02], seq: 2, ts: 200))
        XCTAssertEqual(units.first?.timestamp, 100)
    }

    func testH265Fragmentation() {
        var d = RTPDepacketizer(codec: .h265)
        // NAL type 19 (IDR_W_RADL): header 0x26 0x01. FU payload header type 49: 0x62 0x01.
        _ = d.push(packet([0x62, 0x01, 0x80 | 19, 0xB1], seq: 1))
        let units = d.push(packet([0x62, 0x01, 0x40 | 19, 0xB2], seq: 2, marker: true))
        XCTAssertEqual(units.first?.nalus, [[0x26, 0x01, 0xB1, 0xB2]])
        XCTAssertTrue(NALU.isKeyframe([0x26, 0x01], codec: .h265))
    }

    func testAnnexBSplit() {
        let b: [UInt8] = [0, 0, 0, 1, 0x67, 1, 0, 0, 1, 0x68, 2, 0, 0, 0, 1, 0x65, 3, 4]
        XCTAssertEqual(NALU.splitAnnexB(b), [[0x67, 1], [0x68, 2], [0x65, 3, 4]])
    }
}
