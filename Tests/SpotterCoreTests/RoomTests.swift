import XCTest
@testable import SpotterCore

final class RoomLearnerTests: XCTestCase {
    let pulpit = PTZPosition(pan: 1000, tilt: -300, zoom: 9000)
    let piano = PTZPosition(pan: -4000, tilt: -200, zoom: 7000)

    /// Readings every `step` seconds at `p`, from `start` for `seconds`, with a little wobble.
    func stay(at p: PTZPosition, from start: Double, for seconds: Double, step: Double = 2) -> [RoomSample] {
        stride(from: start, through: start + seconds, by: step).enumerated().map { i, t in
            RoomSample(t: t, position: PTZPosition(pan: p.pan + (i % 3) * 40, tilt: p.tilt - (i % 2) * 30, zoom: p.zoom + (i % 2) * 50))
        }
    }

    func testFindsStaysLongEnoughAndIgnoresShortOnesAndPans() {
        var samples = stay(at: pulpit, from: 0, for: 60)
        // A pan across the stage: never in one place.
        samples += (0..<10).map { RoomSample(t: 62 + Double($0) * 2, position: PTZPosition(pan: 1000 - ($0 + 1) * 500, tilt: -300, zoom: 9000)) }
        samples += stay(at: piano, from: 82, for: 10) // too short
        samples += stay(at: pulpit, from: 94, for: 30)
        let stays = RoomLearner.stays(samples)
        XCTAssertEqual(stays.count, 2)
        XCTAssertTrue(stays.allSatisfy { RoomLearner.close($0.position, pulpit) })
        XCTAssertEqual(stays[0].seconds, 60, accuracy: 0.1)
    }

    func testAGapInTheReadingsBreaksAStay() {
        let samples = stay(at: pulpit, from: 0, for: 14) + stay(at: pulpit, from: 40, for: 14)
        XCTAssertTrue(RoomLearner.stays(samples).isEmpty)
    }

    func testVisitsToTheSamePlaceAddUpAndSavedShotsAreLeftOut() {
        let samples = stay(at: pulpit, from: 0, for: 60) + stay(at: piano, from: 100, for: 100)
            + stay(at: pulpit, from: 300, for: 80)
        let places = RoomLearner.places(from: RoomLearner.stays(samples))
        XCTAssertEqual(places.count, 2)
        XCTAssertTrue(RoomLearner.close(places[0].position, pulpit)) // 140 s beats the piano's 100 s
        XCTAssertEqual(places[0].visits, 2)
        XCTAssertEqual(places[0].seconds, 140, accuracy: 0.1)
        XCTAssertEqual(places[0].longest.start, 300)

        let without = RoomLearner.places(from: RoomLearner.stays(samples), skipping: [pulpit])
        XCTAssertEqual(without.count, 1)
        XCTAssertTrue(RoomLearner.close(without[0].position, piano))
    }

    func testSlightlyDifferentFramingsOfOneSpotAreOnePlace() {
        // A real church camera, 2026-12-13: four close-ups of the pulpit a degree or two apart.
        let a = PTZPosition(pan: -5349, tilt: -352, zoom: 11273), b = PTZPosition(pan: -5533, tilt: -402, zoom: 10445)
        let c = PTZPosition(pan: -6061, tilt: -431, zoom: 10504)
        // The worship leader, near the pulpit but framed much tighter, stays its own place.
        let leader = PTZPosition(pan: -6016, tilt: -401, zoom: 12389)
        let samples = stay(at: a, from: 0, for: 120) + stay(at: b, from: 200, for: 100)
            + stay(at: c, from: 400, for: 40) + stay(at: leader, from: 500, for: 60)
        let places = RoomLearner.places(from: RoomLearner.stays(samples))
        XCTAssertEqual(places.count, 2)
        XCTAssertEqual(places[0].visits, 3)
        XCTAssertEqual(places[0].longest.start, 0)
        XCTAssertTrue(RoomLearner.close(places[1].position, leader))
    }

    func testKeepsOnlyTheLongestPlaces() {
        var rules = RoomLearner.Rules()
        rules.limit = 3
        let samples = (0..<6).flatMap { i in
            stay(at: PTZPosition(pan: i * 2000, tilt: 0, zoom: 4000), from: Double(i) * 200, for: 30 + Double(i) * 10)
        }
        let places = RoomLearner.places(from: RoomLearner.stays(samples, rules: rules), rules: rules)
        XCTAssertEqual(places.map { $0.position.pan / 100 * 100 }, [10000, 8000, 6000])
    }

    func testPicksThePictureFromTheMiddleOfTheLongestStay() {
        let s = RoomLearner.Stay(start: 100, end: 160, position: pulpit)
        XCTAssertEqual(RoomLearner.pictureTime(for: s, among: [50, 105, 120, 135, 170]), 135)
        XCTAssertNil(RoomLearner.pictureTime(for: s, among: [50, 170]))
    }

    func testRoomLogKeepsReadingsAndPicturesPerCameraAndOffersPlaces() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("room-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = RoomLog(folder: dir)
        var camera = CameraConfig(name: "Camera 3", host: "192.168.1.103")
        for s in stay(at: piano, from: 1000, for: 60) { log.add(s, camera: camera.id) }
        log.addPicture(Data([1, 2, 3]), camera: camera.id, at: 1031)
        XCTAssertEqual(log.samples(camera: camera.id).count, 31)
        XCTAssertEqual(log.counts().pictures, 1)

        let offered = log.proposals(for: camera)
        XCTAssertEqual(offered.count, 1)
        XCTAssertEqual(offered[0].cameraAddress, "192.168.1.103")
        XCTAssertEqual(offered[0].cameraID, camera.id)
        XCTAssertEqual(offered[0].picture, Data([1, 2, 3]))
        XCTAssertNil(offered[0].place)

        camera.shots = [SavedShot(name: "Piano", position: piano)]
        XCTAssertTrue(log.proposals(for: camera).isEmpty, "already a saved shot")

        log.clear()
        XCTAssertEqual(log.counts().readings, 0)
    }

    func testPlacesFileFindsCamerasByAddress() throws {
        let file = PlacesFile(source: "test", places: [
            PlaceProposal(cameraAddress: "192.168.1.103", position: piano, seconds: 90, visits: 2, name: "Piano", place: .instrument),
            PlaceProposal(cameraAddress: "10.0.0.9", position: pulpit, seconds: 60, visits: 1, name: "Pulpit"),
        ])
        let data = try JSONEncoder().encode(file)
        let back = try JSONDecoder().decode(PlacesFile.self, from: data)
        let cam = CameraConfig(name: "Camera 3", host: "192.168.1.103")
        let matched = back.matched(to: [CameraConfig(name: "Camera 1", host: "192.168.1.101"), cam])
        XCTAssertEqual(matched[0].cameraID, cam.id)
        XCTAssertEqual(matched[0].place, .instrument)
        XCTAssertNil(matched[1].cameraID)
    }

    func testImportedPlacesDecodeForgivingly() throws {
        let json = #"{"version":1,"source":"x","places":[{"cameraAddress":"1.2.3.4","position":{"pan":1,"tilt":2,"zoom":3},"place":"hologram"}]}"#
        let file = try JSONDecoder().decode(PlacesFile.self, from: Data(json.utf8))
        XCTAssertEqual(file.places.count, 1)
        XCTAssertEqual(file.places[0].name, "Place")
        XCTAssertEqual(file.places[0].place, .other)
        XCTAssertFalse(file.places[0].named)
    }

    func testTimeDescriptionIsPlain() {
        XCTAssertEqual(PlaceProposal(cameraAddress: "", position: piano, seconds: 30, visits: 1, name: "").timeDescription, "under a minute")
        XCTAssertEqual(PlaceProposal(cameraAddress: "", position: piano, seconds: 610, visits: 3, name: "").timeDescription, "10 minutes, 3 visits")
    }
}

final class ClaudeClientTests: XCTestCase {
    func testRequestCarriesModelKeyCachingAndThePicture() throws {
        let client = ClaudeClient(credential: .apiKey("test-key"))
        let r = try client.makeRequest(system: "Be brief.", parts: [.text("Picture:"), .jpeg(Data([0xFF, 0xD8]))],
                                       schema: RoomNamer.schema, maxTokens: 500)
        XCTAssertEqual(r.url, ClaudeClient.endpoint)
        XCTAssertEqual(r.value(forHTTPHeaderField: "x-api-key"), "test-key")
        XCTAssertNil(r.value(forHTTPHeaderField: "authorization"))
        XCTAssertEqual(r.value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")

        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(r.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "claude-haiku-5-5")
        XCTAssertEqual(body["max_tokens"] as? Int, 500)
        XCTAssertNil(body["temperature"])
        let system = try XCTUnwrap(body["system"] as? [[String: Any]])
        XCTAssertEqual((system[0]["cache_control"] as? [String: String])?["type"], "ephemeral")
        let output = try XCTUnwrap(body["output_config"] as? [String: Any])
        XCTAssertEqual(output["effort"] as? String, "low")
        let format = try XCTUnwrap(output["format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "json_schema")
        let schema = try XCTUnwrap(format["schema"] as? [String: Any])
        XCTAssertEqual(schema["required"] as? [String], ["name", "kind", "seats"])

        let content = try XCTUnwrap((body["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])
        XCTAssertEqual(content.count, 2)
        let source = try XCTUnwrap(content[1]["source"] as? [String: String])
        XCTAssertEqual(source["media_type"], "image/jpeg")
        XCTAssertEqual(source["data"], Data([0xFF, 0xD8]).base64EncodedString())
    }

    func testSignInTokenGoesInTheAuthorizationHeader() throws {
        let r = try ClaudeClient(credential: .bearer("tok")).makeRequest(system: "s", parts: [.text("t")], schema: "{}", maxTokens: 10)
        XCTAssertEqual(r.value(forHTTPHeaderField: "authorization"), "Bearer tok")
        XCTAssertNil(r.value(forHTTPHeaderField: "x-api-key"))
    }

    func testReadsTheAnswerAndWhatItCost() throws {
        let reply = #"""
        {"id":"msg_1","type":"message","role":"assistant","model":"claude-haiku-5-5",
         "content":[{"type":"thinking","thinking":"","signature":"x"},
                    {"type":"text","text":"{\"name\":\"Piano\",\"kind\":\"instrument\",\"seats\":\"none\"}"}],
         "stop_reason":"end_turn",
         "usage":{"input_tokens":400,"output_tokens":60,"cache_read_input_tokens":300,"cache_creation_input_tokens":0}}
        """#
        let (text, usage) = try ClaudeClient.parse(Data(reply.utf8), status: 200)
        let answer = try JSONDecoder().decode(RoomNamer.Answer.self, from: text)
        XCTAssertEqual(answer, RoomNamer.Answer(name: "Piano", kind: "instrument", seats: "none"))
        XCTAssertEqual(usage, ClaudeUsage(input: 400, output: 60, cacheRead: 300, cacheWrite: 0))
        XCTAssertEqual(usage.dollars(), (400 * 0.10 + 60 * 0.50 + 300 * 0.01) / 1_000_000, accuracy: 1e-12)
    }

    func testRefusalsErrorsAndCutOffsAreReported() {
        XCTAssertThrowsError(try ClaudeClient.parse(Data(#"{"stop_reason":"refusal","content":[]}"#.utf8), status: 200)) {
            XCTAssertEqual($0 as? ClaudeError, .refused)
        }
        XCTAssertThrowsError(try ClaudeClient.parse(Data(#"{"stop_reason":"max_tokens","content":[{"type":"text","text":"{"}]}"#.utf8), status: 200)) {
            XCTAssertEqual($0 as? ClaudeError, .cutOff)
        }
        XCTAssertThrowsError(try ClaudeClient.parse(Data(#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8), status: 401)) {
            XCTAssertEqual($0 as? ClaudeError, .http(401, "invalid x-api-key"))
            XCTAssertEqual($0.localizedDescription, "Claude didn't accept the key. Check it in Setup → Room.")
        }
    }

    func testNamingAnswerSetsThePlaceAndFacesMakeItTheCongregation() {
        var p = PlaceProposal(cameraAddress: "", position: PTZPosition(pan: 0, tilt: 0, zoom: 0), seconds: 60, visits: 1, name: "Camera 1 place 1")
        RoomNamer.apply(.init(name: " Piano ", kind: "instrument", seats: "none"), to: &p)
        XCTAssertEqual(p.name, "Piano")
        XCTAssertEqual(p.place, .instrument)
        XCTAssertTrue(p.named)

        RoomNamer.apply(.init(name: "Pulpit", kind: "speaker", seats: "backs"), to: &p)
        XCTAssertEqual(p.place, .speaker, "backs of heads are fine")
        XCTAssertFalse(p.facesShow)

        RoomNamer.apply(.init(name: "Whole stage", kind: "stageWide", seats: "faces"), to: &p)
        XCTAssertEqual(p.place, .congregation, "faces in the seats keep it off air in the invitation")
        XCTAssertTrue(p.facesShow)

        RoomNamer.apply(.init(name: "", kind: "unknown", seats: "none"), to: &p)
        XCTAssertEqual(p.name, "Whole stage")
        XCTAssertEqual(p.place, .other)
    }

    func testSpendingIsCountedByMonthAndCapped() throws {
        var ai = ClaudeConfig()
        let dec = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 13))!
        let jan = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 2))!
        XCTAssertEqual(ClaudeConfig.monthKey(dec), "2026-12")
        ai.add(3, on: dec)
        ai.add(2.5, on: dec)
        XCTAssertEqual(ai.spent(on: dec), 5.5)
        XCTAssertFalse(ai.canSpend(on: dec))
        XCTAssertTrue(ai.canSpend(on: jan))

        let back = try JSONDecoder().decode(ClaudeConfig.self, from: JSONEncoder().encode(ai))
        XCTAssertEqual(back, ai)
        XCTAssertEqual(try JSONDecoder().decode(ClaudeConfig.self, from: Data("{}".utf8)).monthlyCapDollars, 5)
    }

    func testOldSettingsLoadWithNoClaudeSpending() throws {
        let json = #"{"cameras":[],"mode":"worship"}"#
        let s = try JSONDecoder().decode(SpotterSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.ai, ClaudeConfig())
        let round = try JSONDecoder().decode(SpotterSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(round.ai.monthlyCapDollars, 5)
    }

    func testEnvironmentCredentialsAreAFallbackForTestCopies() {
        // Only meaningful when this Mac has no Claude key saved in the keychain.
        guard ClaudeKey.key() == nil else { return }
        XCTAssertEqual(ClaudeKey.credential(environment: ["ANTHROPIC_API_KEY": "k"]), .apiKey("k"))
        XCTAssertEqual(ClaudeKey.credential(environment: ["ANTHROPIC_AUTH_TOKEN": "t"]), .bearer("t"))
        XCTAssertNil(ClaudeKey.credential(environment: [:]))
    }
}
