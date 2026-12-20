import Foundation
import XCTest
@testable import SpotterCore

final class ServiceToolsTests: XCTestCase {
    func testSkippingDoesNotReplaceTheLastRunCue() {
        var progress = CueProgress()
        let cues = ["Welcome", "Song", "Prayer"].map { ServiceCue(title: $0) }
        progress.advance(cues[0].id)
        progress.advance(cues[1].id, skip: true)
        XCTAssertEqual(progress.lastRun, cues[0].id)
        XCTAssertEqual(progress.skipped, [cues[1].id])
        XCTAssertEqual(progress.next(in: cues), cues[2])
        progress.reset()
        XCTAssertNil(progress.lastRun)
        XCTAssertTrue(progress.skipped.isEmpty)
        XCTAssertEqual(progress.next(in: cues), cues[0])
    }

    func testSlideDecodeAndSequentialCueOverride() throws {
        let payload = Data(#"{"presentation":{"presentation_id":{"name":"Sunday Sermon"},"index":4}}"#.utf8)
        let slide = try XCTUnwrap(CueSources.decodeSlide(payload))
        XCTAssertNil(try CueSources.decodeSlide(Data(#"{"presentation":null}"#.utf8)))
        let current = try XCTUnwrap(CueSources.decodeSlide(Data(
            #"{"presentation_index":{"index":2,"presentation_id":{"uuid":"942C3FC3-C4B2-44F7-A55D-4CC913BB8A5D","name":"Worship Set","index":0}}}"#.utf8)))
        XCTAssertEqual(current.presentation, "Worship Set")
        XCTAssertEqual(current.index, 2)
        var sermon = ServiceCue(title: "Message", mode: .preaching)
        sermon.presentation = "sunday sermon"
        sermon.slide = 4
        let welcome = ServiceCue(title: "Welcome", mode: .announcements)
        var cues = CueProgress()
        XCTAssertEqual(cues.next(in: [welcome, sermon]), welcome)
        cues.advance(welcome.id)
        XCTAssertEqual(cues.next(in: [welcome, sermon]), sermon)
        XCTAssertTrue(cues.matches(sermon, presentation: slide.presentation, slide: slide.index))
        XCTAssertFalse(cues.matches(sermon, presentation: slide.presentation, slide: 3))
        cues.reset()
        XCTAssertEqual(cues.next(in: [welcome, sermon]), welcome)
    }

    func testProPresenterLearnsThePresentationIdentityAndIgnoresDuplicateNames() throws {
        let id = try XCTUnwrap(UUID(uuidString: "942C3FC3-C4B2-44F7-A55D-4CC913BB8A5D"))
        let payload = Data(#"{"presentation":{"presentation_id":{"name":"Welcome","uuid":"942C3FC3-C4B2-44F7-A55D-4CC913BB8A5D"},"index":0}}"#.utf8)
        let active = try XCTUnwrap(CueSources.decodeSlide(payload))
        XCTAssertEqual(active.presentationID, id)
        var cue = ServiceCue(title: "Welcome camera")
        cue.link(active)
        let roundTripped = try JSONDecoder().decode(ServiceCue.self, from: JSONEncoder().encode(cue))
        let progress = CueProgress()
        XCTAssertTrue(progress.matches(roundTripped, active: ActiveSlide(presentation: "Welcome (edited)", index: 0, presentationID: id)))
        XCTAssertFalse(progress.matches(roundTripped, active: ActiveSlide(presentation: "Welcome", index: 0, presentationID: UUID())))
    }

    func testProPresenterOnlyFiresOnChangesAfterTheConnectionBaseline() {
        let id = UUID()
        let first = ActiveSlide(presentation: "Song", index: 0, presentationID: id)
        let second = ActiveSlide(presentation: "Song", index: 1, presentationID: id)
        let other = ActiveSlide(presentation: "Song", index: 1, presentationID: UUID())
        var changes = ProPresenterSlideChanges()
        XCTAssertFalse(changes.observe(first).slide)
        XCTAssertFalse(changes.observe(first).slide)
        let samePresentation = changes.observe(second)
        XCTAssertTrue(samePresentation.slide)
        XCTAssertFalse(samePresentation.presentation)
        XCTAssertTrue(changes.observe(other).presentation)
        changes.reset()
        XCTAssertFalse(changes.observe(second).slide)
        XCTAssertFalse(changes.observe(nil).slide)
        XCTAssertTrue(changes.observe(first).slide)
    }

    func testProPresenterReadsTheCurrentSlideWithoutAStoredResponse() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProPresenterFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let slide = try await CueSources.activeSlide(address: "localhost", session: session)
        XCTAssertEqual(slide?.presentation, "Song")
        XCTAssertEqual(slide?.index, 2)
        XCTAssertThrowsError(try CueSources.proPresenterURL(address: "http://user:pass@localhost:1025"))
        XCTAssertThrowsError(try CueSources.proPresenterURL(address: "localhost:0"))
    }

    func testImportUsesReadOnlyPagingAndPreservesPlanOrder() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PlanningFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let cues = try await CueSources.planningItems(serviceType: "12", plan: "34", applicationID: "fixture",
                                                      secret: "test", session: session)
        XCTAssertEqual(cues.map(\.title), ["Song", "Welcome"])
        XCTAssertEqual(cues.map(\.mode), [.worship, nil])
        XCTAssertEqual(cues.first?.planningItemID, "12/34/2")
    }

    func testRecoveryHoldStopsFollowingUntilReleased() {
        var track = Track(id: 1, box: CGRect(x: 0.7, y: 0.1, width: 0.2, height: 0.5),
                          velocity: .zero, firstSeen: 0, lastSeen: 0, hits: 3)
        var inputs = OperatorBrain.Inputs(now: 0, dt: 0.07, job: .follow(.medium), onAir: true,
                                          tracks: [track], fieldOfView: 1)
        var brain = OperatorBrain()
        // Someone new is followed once they've stood there a moment.
        for k in 0...30 {
            inputs.now = Double(k) * 0.1
            track.lastSeen = inputs.now
            inputs.tracks = [track]
            _ = brain.step(inputs)
        }
        inputs.safetyHold = true
        XCTAssertEqual(brain.step(inputs).0, .stop)
        XCTAssertEqual(brain.step(inputs).0, .none)
        inputs.safetyHold = false
        XCTAssertEqual(brain.step(inputs).1.targetID, 1)
    }

    func testAppearanceRefusesTiesAndRequiresRepeatedReacquisition() {
        let signature = AppearanceSignature(bins: [1, 0])
        var memory = AppearanceMemory()
        memory.observe(signature, at: 0)
        XCTAssertNil(memory.bestMatch(in: [(2, signature), (3, signature)], at: 1))
        XCTAssertNil(memory.confirmMatch(in: [(2, signature)], at: 2))
        XCTAssertNil(memory.confirmMatch(in: [(2, signature)], at: 2.1))
        XCTAssertEqual(memory.confirmMatch(in: [(2, signature)], at: 2.2), 2)
    }

    func testTallyCheckRequiresANewReport() {
        let board = TallyBoard()
        let preview = TallyEntry(address: 1, program: false, preview: true, label: "Stage")
        board.apply(preview)
        let now = ProcessInfo.processInfo.systemUptime
        XCTAssertFalse(board.hasReportedPreview(input: 1, since: now))
        board.apply(preview)
        XCTAssertTrue(board.hasReportedPreview(input: 1, since: now))
    }
}

private typealias ActiveSlide = CueSources.ActiveSlide

private final class ProPresenterFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.absoluteString == "http://localhost:1025/v1/presentation/slide_index",
              request.httpMethod == "GET", request.cachePolicy == .reloadIgnoringLocalCacheData else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let payload = #"{"presentation":{"presentation_id":{"name":"Song"},"index":2}}"#
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class PlanningFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, request.httpMethod == "GET",
              url.host == "api.planningcenteronline.com",
              url.path == "/services/v2/service_types/12/plans/34/items",
              request.value(forHTTPHeaderField: "Authorization") == "Basic Zml4dHVyZTp0ZXN0" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let second = url.query?.contains("offset=100") ?? false
        let payload = second
            ? #"{"data":[{"id":"2","attributes":{"sequence":2,"item_type":"song","title":"Song"}}],"links":{"next":null}}"#
            : #"{"data":[{"id":"1","attributes":{"sequence":3,"item_type":"item","title":"Welcome"}},{"id":"3","attributes":{"sequence":1,"item_type":"header","title":"Start"}}],"links":{"next":"next-page"}}"#
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
