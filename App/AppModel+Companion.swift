import CoreVideo
import Foundation
import SpotterCore

/// A camera frame handed to a background task to turn into a JPEG.
private struct FrameBox: @unchecked Sendable { let frame: CVPixelBuffer? }

extension AppModel {
    /// Answers one phone companion request.
    func handleCompanion(_ request: HTTPRequest) async -> HTTPResponse {
        guard let route = CompanionRouter.route(request) else { return .notFound }
        guard CompanionRouter.isJSONPost(request) else { return .error(415, "send JSON") }
        let device = settings.companion.device(forKey: request.bearerToken)
        if CompanionRouter.needsKey(route), device == nil {
            return .error(401, "This phone isn't paired with Spotter.")
        }
        switch route {
        case .page:
            return .html(PhonePage.html)
        case .manifest:
            return HTTPResponse(status: 200, headers: ["Content-Type": "application/manifest+json"],
                                body: Data(PhonePage.manifest.utf8))
        case .icon:
            return HTTPResponse(status: 200, headers: ["Content-Type": "image/svg+xml", "Cache-Control": "max-age=86400"],
                                body: Data(PhonePage.icon.utf8))
        case .pair:
            let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
            switch redeemPairing(code: body["code"] as? String ?? "", name: body["name"] as? String ?? "") {
            case .paired(let device, let key):
                return .json(200, ["ok": true, "key": key, "name": device.name])
            case .wrongCode:
                return .error(403, "That code isn't right. Check the code on the Mac.")
            case .noCodeOpen:
                return .error(403, "No pairing code is open. On the Mac, press “Pair a phone” in Setup → Phone.")
            case .tooManyTries:
                return .error(429, "Too many wrong codes. Press “Pair a phone” on the Mac again for a new code.")
            }
        case .state:
            return .encoded(200, companionState(deviceName: device?.name ?? ""))
        case .frame(let id):
            let box = FrameBox(frame: snapshots[id]?.frame)
            let pictures = framePictures
            let data = await Task.detached(priority: .utility) { pictures.jpeg(for: id, frame: box.frame) }.value
            guard let data else { return .error(404, "no picture yet") }
            return HTTPResponse(status: 200, headers: ["Content-Type": "image/jpeg", "Cache-Control": "no-store"], body: data)
        case .action:
            guard let action = CompanionAction.decode(request.body) else { return .error(400, "Spotter didn't understand that.") }
            return perform(action)
        case .connectCode:
            guard let url = claudeConnectorURL else {
                return .error(409, "Turn on “Use from anywhere” on the Spotter Mac first (Setup → Phone).")
            }
            openConnectCode()
            return .json(200, ["ok": true, "code": connectCode?.digits ?? "", "connector": url])
        case .mcp, .mcpNotStreaming, .protectedResource, .authServer, .oauthRegister, .oauthAuthorize, .oauthToken:
            return await handleConnector(route, request)
        }
    }

    /// Claude's side: sign-in and the tools.
    private func handleConnector(_ route: CompanionRoute, _ request: HTTPRequest) async -> HTTPResponse {
        guard let address = ConnectorAddress.of(request) else { return .error(400, "missing host") }
        let now = ProcessInfo.processInfo.systemUptime
        switch route {
        case .protectedResource:
            return .json(200, address.protectedResourceMetadata)
        case .authServer:
            return .json(200, address.authorizationServerMetadata)
        case .oauthRegister:
            return ConnectorAuth.register(request.body)
        case .oauthAuthorize:
            let form = request.method == "POST" ? ConnectorAuth.form(request.body) : [:]
            var params = request.query
            for k in ConnectorPages.carried { if let v = form[k] { params[k] = v } }
            if case .badRequest(let m)? = ConnectorAuth.validate(params) {
                return HTTPResponse(status: 400, headers: ["Content-Type": "text/html; charset=utf-8"],
                                    body: Data(ConnectorPages.problem(m).utf8))
            }
            guard request.method == "POST" else { return .html(ConnectorPages.authorize(params, message: nil)) }
            let result = connectorAuth.approve(params, code: form["connect_code"] ?? "", issuer: address.base, now: now)
            noteConnectCodeUsed()
            switch result {
            case .success(let redirect):
                return HTTPResponse(status: 302, headers: ["Location": redirect, "Cache-Control": "no-store"])
            case .failure(.retry(let m)), .failure(.badRequest(let m)):
                return .html(ConnectorPages.authorize(params, message: m))
            }
        case .oauthToken:
            var grants = settings.companion.claudeGrants
            let response = connectorAuth.token(ConnectorAuth.form(request.body), grants: &grants, now: now)
            if grants != settings.companion.claudeGrants { saveClaudeGrants(grants) }
            return response
        case .mcpNotStreaming:
            return HTTPResponse(status: 405, headers: ["Allow": "POST"])
        case .mcp:
            guard connectorAuth.grant(for: request.bearerToken, grants: settings.companion.claudeGrants, now: now) != nil else {
                var r = HTTPResponse.json(401, ["error": "invalid_token", "error_description": "Sign in to Spotter."])
                r.headers["WWW-Authenticate"] = "Bearer resource_metadata=\"\(address.protectedResourceMetadataURL)\", scope=\"spotter\""
                return r
            }
            return await MCP.handle(request.body) { name, args in await self.runTool(name, args) }
        default:
            return .notFound
        }
    }

    func companionState(deviceName: String) -> CompanionState {
        let modes = ServiceMode.serviceModes.map { CompanionState.Mode(id: $0.rawValue, title: $0.title) }
        let sources = switcherButtons.map {
            CompanionState.Source(name: $0.name, source: $0.source, program: isOnProgram($0.source), preview: isOnPreview($0.source))
        }
        var keys: [CompanionState.Key] = []
        if let k = switcher.lowerThirdKey { keys.append(.init(name: "Lower third", number: k, on: activeKeys.contains(k))) }
        for k in switcher.extraKeys where !keys.contains(where: { $0.number == k.keyNumber }) {
            keys.append(.init(name: k.name, number: k.keyNumber, on: activeKeys.contains(k.keyNumber)))
        }
        let cameras = settings.cameras.map { c -> CompanionState.Camera in
            let snap = snapshots[c.id]
            let job = job(mode: mode, camera: c)
            let follows: Bool
            if case .follow = job { follows = true } else { follows = false }
            let tone: String
            switch snap?.status.tone {
            case .working: tone = "working"
            case .waiting: tone = "waiting"
            case .problem: tone = "problem"
            default: tone = "idle"
            }
            return CompanionState.Camera(
                id: c.id.uuidString, name: c.name, onAir: snap?.onAir ?? false, paused: snap?.paused ?? false,
                hasVideo: snap?.frame != nil, status: snap?.controlProblem.map { "Camera control: \($0)" } ?? snap?.status.text ?? "Starting",
                tone: snap?.controlProblem != nil ? "problem" : tone, job: job.kind.title, follows: follows,
                practice: c.kind == .practice, turns: c.turns,
                shots: c.usableShots.map { .init(id: $0.id.uuidString, name: $0.name) },
                moves: c.usableMoves.map { .init(id: $0.id.uuidString, name: $0.name, active: playingMoves[c.id] == $0.id) })
        }
        return CompanionState(deviceName: deviceName, mode: mode.rawValue, modes: modes, rehearsal: rehearsal,
                              switcherOn: switcher.enabled, tallyReceiving: tallyIsReceiving,
                              smoothTakes: switcher.smoothTakes, switcherMessage: switcherTrouble, sources: sources,
                              keys: keys, cameras: cameras, claudeConnector: claudeConnectorURL)
            .withLearn(.init(on: isLearningService, status: learnLine, headline: latestLearn?.outcome?.report.headline,
                             coaching: latestLearn?.outcome?.report.coaching))
            .withFixLyrics(fixLyricsTitle, warning: lyricsWarning)
            .withRecording(companionRecording)
            .withDirector(directorLine)
    }

    private func perform(_ action: CompanionAction) -> HTTPResponse {
        let ok = HTTPResponse.json(200, ["ok": true])
        func cam(_ id: UUID) -> CameraConfig? { camera(id) }
        switch action {
        case .setMode(let m):
            setMode(m)
        case .learn(let on):
            setLearnMode(on)
        case .take(let source, let confirmed):
            guard switcherButtons.contains(where: { $0.source == source }) else {
                return .error(400, "That source isn't set up in Spotter.")
            }
            if !confirmed, !rehearsal, let warning = takeWarning(for: source) {
                return .json(409, ["ok": false, "needsConfirm": true, "error": warning])
            }
            take(source)
        case .record(let on, let confirmed), .stream(let on, let confirmed):
            var forStream = false
            if case .stream = action { forStream = true }
            guard forStream ? stream != nil : !recorders.isEmpty else { return .error(400, "That isn't set up in Spotter (Setup → Recording).") }
            if !confirmed, let ask = recordingQuestion(stream: forStream, on: on) {
                return .json(409, ["ok": false, "needsConfirm": true, "error": ask.text, "okLabel": ask.ok])
            }
            guard !(forStream ? streamBusy : recordingBusy) else { return .error(503, Self.stillBusy) }
            switch (forStream, on) {
            case (true, true): goLive()
            case (true, false): endStream()
            case (false, true): startRecording()
            case (false, false): stopRecording()
            }
        case .cut: cutToNext()
        case .auto: transitionNext()
        case .fadeToBlack:
            fadeToBlack()
        case .toggleKey(let n): toggleKey(n)
        case .fixLyrics:
            guard fixLyricsTitle != nil else { return .error(400, "Lyrics repair isn't turned on in Spotter.") }
            fixLyrics()
        case .pause(let id):
            guard cam(id) != nil else { return .error(404, "That camera is gone.") }
            setPaused(id, true)
        case .letSpotterDrive(let id):
            guard cam(id) != nil else { return .error(404, "That camera is gone.") }
            setPaused(id, false)
        case .followSomeoneElse(let id):
            guard cam(id) != nil else { return .error(404, "That camera is gone.") }
            follow(id, trackID: nil)
        case .goToShot(let id, let shotID):
            guard let shot = cam(id)?.usableShots.first(where: { $0.id == shotID }) else { return .error(404, "That shot is gone.") }
            goToShot(id, shot: shot)
        case .playMove(let id, let moveID):
            guard let move = cam(id)?.usableMoves.first(where: { $0.id == moveID }) else { return .error(404, "That move is gone.") }
            playMove(id, move: move)
        case .stop(let id):
            guard cam(id) != nil else { return .error(404, "That camera is gone.") }
            nudgeWatch.steer(id, pan: 0, tilt: 0, zoom: 0, now: ProcessInfo.processInfo.systemUptime)
            stopCamera(id)
            nudge(id, pan: 0, tilt: 0, zoom: 0)
        case .nudge(let id, let pan, let tilt, let zoom):
            guard let c = cam(id) else { return .error(404, "That camera is gone.") }
            if rehearsal && c.kind != .practice { return .error(409, "Rehearsal is on, so real cameras won't move.") }
            nudgeWatch.steer(id, pan: pan, tilt: tilt, zoom: zoom, now: ProcessInfo.processInfo.systemUptime)
            nudge(id, pan: pan, tilt: tilt, zoom: zoom)
        }
        return ok
    }
}
