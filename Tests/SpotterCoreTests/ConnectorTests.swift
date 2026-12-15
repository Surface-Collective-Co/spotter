import Foundation
import XCTest
@testable import SpotterCore

final class ConnectorTests: XCTestCase {
    let claude = "https://claude.ai/api/mcp/auth_callback"

    // MARK: Safety rule

    func testRealCamerasOnlyMoveWhenNothingIsLiveAndNobodyIsSteering() {
        let ok = MoveSafety.Facts(cameraName: "Camera 2")
        XCTAssertNil(MoveSafety.refusal(ok))

        var f = ok; f.cameraIsLive = true; f.liveCameras = ["Camera 2"]
        XCTAssertEqual(MoveSafety.refusal(f), "Camera 2 is live on the screen, so Spotter won't let Claude move it.")

        f = ok; f.liveCameras = ["Camera 1"]
        XCTAssertTrue(MoveSafety.refusal(f)!.contains("Camera 1 is live on the screen, so a service may be running"))
        f.liveCameras = ["Camera 1", "Camera 3"]
        XCTAssertTrue(MoveSafety.refusal(f)!.hasPrefix("Camera 1 and Camera 3 are live"))

        f = ok; f.rehearsal = true
        XCTAssertNotNil(MoveSafety.refusal(f))
        f = ok; f.joystickActive = true
        XCTAssertTrue(MoveSafety.refusal(f)!.contains("joystick"))
        f = ok; f.phoneSteering = true
        XCTAssertTrue(MoveSafety.refusal(f)!.contains("phone"))
        f = ok; f.controlProblem = "no answer"
        XCTAssertTrue(MoveSafety.refusal(f)!.contains("no answer"))
    }

    func testThePracticeCameraCanAlwaysMove() {
        let f = MoveSafety.Facts(cameraName: "Practice", isPractice: true, cameraIsLive: true, liveCameras: ["Camera 1"],
                                 rehearsal: true)
        XCTAssertNil(MoveSafety.refusal(f))
    }

    func testAimTurnsFromWhereTheCameraIsAndZoomIsALevel() {
        let p = PTZPosition(pan: 1600, tilt: -160, zoom: 0)
        let t = CameraUnits.aim(from: p, panBy: 5, tiltBy: -2, zoomTo: 50)
        XCTAssertEqual(t.pan, 1600 + 800)
        XCTAssertEqual(t.tilt, -160 - 320)
        XCTAssertEqual(t.zoom, Visca.zoomMax / 2)
        XCTAssertEqual(CameraUnits.aim(from: p, panBy: nil, tiltBy: nil, zoomTo: nil), p)
        XCTAssertEqual(CameraUnits.aim(from: p, panBy: nil, tiltBy: nil, zoomTo: 400).zoom, Visca.zoomMax)
        XCTAssertEqual(CameraUnits.degrees(1600), 10)
        XCTAssertEqual(CameraUnits.zoomPercent(Visca.zoomMax), 100)
    }

    // MARK: Addresses and discovery

    func testAddressesThroughTheRelayAndDirect() {
        let relayed = HTTPRequest(method: "GET", path: "/mcp",
                                  headers: [RelayWire.publicBaseHeader: "https://updates.example.co/s/abc123"])
        let a = ConnectorAddress.of(relayed)!
        XCTAssertEqual(a.mcpURL, "https://updates.example.co/s/abc123/mcp")
        XCTAssertEqual(a.protectedResourceMetadataURL,
                       "https://updates.example.co/.well-known/oauth-protected-resource/s/abc123/mcp")
        XCTAssertEqual(a.protectedResourceMetadata["resource"] as? String, a.mcpURL)
        XCTAssertEqual(a.authorizationServerMetadata["issuer"] as? String, "https://updates.example.co/s/abc123")
        XCTAssertEqual(a.authorizationServerMetadata["code_challenge_methods_supported"] as? [String], ["S256"])

        let direct = ConnectorAddress.of(HTTPRequest(method: "GET", path: "/", headers: ["host": "192.168.1.5:52392"]))!
        XCTAssertEqual(direct.protectedResourceMetadataURL, "http://192.168.1.5:52392/.well-known/oauth-protected-resource/mcp")
        XCTAssertNil(ConnectorAddress.of(HTTPRequest(method: "GET", path: "/", headers: ["host": "evil\"/x"])))
    }

    func testRelayedRequestsCantClaimTheirOwnPublicAddress() {
        let wire = RelayWire(id: "1", method: "POST", path: "/mcp", query: "a=1&b=two%20words",
                             headers: ["Authorization": "Bearer k", RelayWire.publicBaseHeader: "https://evil.example"],
                             body: Data("{}".utf8).base64EncodedString())
        let r = wire.request(publicBase: "https://real.example/s/x")
        XCTAssertEqual(r.headers[RelayWire.publicBaseHeader], "https://real.example/s/x")
        XCTAssertEqual(r.bearerToken, "k")
        XCTAssertEqual(r.query["b"], "two words")
        XCTAssertEqual(r.body, Data("{}".utf8))
        let back = RelayWire.answer(HTTPResponse(status: 401, headers: ["WWW-Authenticate": "Bearer x"], body: Data("hi".utf8)))
        XCTAssertEqual((back["headers"] as? [String: String])?["www-authenticate"], "Bearer x")
        XCTAssertEqual(back["body"] as? String, Data("hi".utf8).base64EncodedString())
    }

    // MARK: Sign-in

    func testOnlyClaudeAndLoopbackMayReceiveSignIns() {
        XCTAssertTrue(ConnectorAuth.allowedRedirect(claude))
        XCTAssertTrue(ConnectorAuth.allowedRedirect("https://claude.com/api/mcp/auth_callback"))
        XCTAssertTrue(ConnectorAuth.allowedRedirect("http://localhost:33418/callback"))
        XCTAssertTrue(ConnectorAuth.allowedRedirect("http://127.0.0.1:9000/cb"))
        XCTAssertFalse(ConnectorAuth.allowedRedirect("https://evil.example/api/mcp/auth_callback"))
        XCTAssertFalse(ConnectorAuth.allowedRedirect("https://claude.ai.evil.example/api/mcp/auth_callback"))
        XCTAssertFalse(ConnectorAuth.allowedRedirect("http://localhost.evil.example/cb"))
        XCTAssertEqual(ConnectorAuth.register(Data(#"{"redirect_uris":["https://evil.example/cb"]}"#.utf8)).status, 400)
        XCTAssertEqual(ConnectorAuth.register(Data(#"{"redirect_uris":["https://claude.ai/api/mcp/auth_callback"]}"#.utf8)).status, 201)
    }

    private func params(challenge: String) -> [String: String] {
        ["response_type": "code", "client_id": "spotter-abc", "redirect_uri": claude, "code_challenge": challenge,
         "code_challenge_method": "S256", "state": "s1"]
    }

    private func codeFrom(_ redirect: String) -> String {
        URLComponents(string: redirect)!.queryItems!.first { $0.name == "code" }!.value!
    }

    private func json(_ r: HTTPResponse) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] ?? [:]
    }

    func testFullSignInWithPKCEThenRefreshAndRemoval() {
        var auth = ConnectorAuth()
        var grants: [ConnectorGrant] = []
        let verifier = String(repeating: "v", count: 50)
        let p = params(challenge: ConnectorAuth.s256(verifier))

        // No code open yet, then a wrong one, then the right one.
        XCTAssertEqual(auth.approve(p, code: "123456", issuer: "https://i", now: 0), .failure(.retry("There's no code waiting. Get a new one from the Spotter Mac or your paired phone.")))
        _ = auth.connectCodes.openCode(now: 0, digits: "123456")
        guard case .failure(.retry) = auth.approve(p, code: "999999", issuer: "https://i", now: 1) else { return XCTFail() }
        guard case .success(let redirect) = auth.approve(p, code: "123 456", issuer: "https://i", now: 2) else { return XCTFail() }
        XCTAssertTrue(redirect.hasPrefix(claude + "?code="))
        XCTAssertTrue(redirect.contains("state=s1"))
        let code = codeFrom(redirect)

        // Wrong verifier fails and uses up the sign-in code.
        var r = auth.token(["grant_type": "authorization_code", "code": code, "code_verifier": "nope", "redirect_uri": claude],
                           grants: &grants, now: 3)
        XCTAssertEqual(r.status, 400)
        XCTAssertTrue(grants.isEmpty)

        _ = auth.connectCodes.openCode(now: 4, digits: "222222")
        guard case .success(let redirect2) = auth.approve(p, code: "222222", issuer: "https://i", now: 5) else { return XCTFail() }
        r = auth.token(["grant_type": "authorization_code", "code": codeFrom(redirect2), "code_verifier": verifier,
                        "redirect_uri": claude, "client_id": "spotter-abc"], grants: &grants, now: 6)
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(grants.count, 1)
        let first = json(r)
        let access = first["access_token"] as! String
        XCTAssertEqual(auth.grant(for: access, grants: grants, now: 7)?.id, grants[0].id)
        XCTAssertNil(auth.grant(for: access, grants: grants, now: 6 + ConnectorAuth.accessLifetime + 1), "access keys expire")

        // The same sign-in code can't be used twice.
        XCTAssertEqual(auth.token(["grant_type": "authorization_code", "code": codeFrom(redirect2), "code_verifier": verifier],
                                  grants: &grants, now: 8).status, 400)

        // Refresh rotates the key; the old one still works once if the new one never arrived.
        let rt1 = first["refresh_token"] as! String
        r = auth.token(["grant_type": "refresh_token", "refresh_token": rt1], grants: &grants, now: 9)
        XCTAssertEqual(r.status, 200)
        let rt2 = json(r)["refresh_token"] as! String
        XCTAssertNotEqual(rt1, rt2)
        r = auth.token(["grant_type": "refresh_token", "refresh_token": rt1], grants: &grants, now: 10)
        XCTAssertEqual(r.status, 200, "old key accepted once")
        let rt3 = json(r)["refresh_token"] as! String
        XCTAssertEqual(auth.token(["grant_type": "refresh_token", "refresh_token": rt1], grants: &grants, now: 11).status, 400)
        XCTAssertEqual(auth.token(["grant_type": "refresh_token", "refresh_token": rt2], grants: &grants, now: 11).status, 400,
                       "the skipped key is dropped")
        r = auth.token(["grant_type": "refresh_token", "refresh_token": rt3], grants: &grants, now: 12)
        XCTAssertEqual(r.status, 200)
        let latestAccess = json(r)["access_token"] as! String

        // Removing the connection on the Mac locks Claude out.
        let id = grants[0].id
        grants.removeAll()
        auth.forget(grant: id)
        XCTAssertNil(auth.grant(for: latestAccess, grants: grants, now: 13))
        XCTAssertEqual(auth.token(["grant_type": "refresh_token", "refresh_token": json(r)["refresh_token"] as! String],
                                  grants: &grants, now: 14).status, 400)
    }

    func testSignInRequestsMustUseS256AndClaudesAddress() {
        var p = params(challenge: ConnectorAuth.s256("x"))
        XCTAssertNil(ConnectorAuth.validate(p))
        p["code_challenge_method"] = "plain"
        XCTAssertNotNil(ConnectorAuth.validate(p))
        p = params(challenge: ConnectorAuth.s256("x")); p["redirect_uri"] = "https://evil.example/cb"
        XCTAssertNotNil(ConnectorAuth.validate(p))
        p = params(challenge: ConnectorAuth.s256("x")); p["response_type"] = "token"
        XCTAssertNotNil(ConnectorAuth.validate(p))
    }

    func testSignInPageEscapesWhatClaudeSent() {
        let html = ConnectorPages.authorize(["state": "\"><script>alert(1)</script>"], message: "<b>")
        XCTAssertFalse(html.contains("<script>alert"))
        XCTAssertTrue(html.contains("&quot;&gt;&lt;script&gt;"))
        XCTAssertFalse(html.contains("<b>\n") || html.contains("\"msg\"><b>"))
    }

    func testFormDecoding() {
        let f = ConnectorAuth.form(Data("grant_type=authorization_code&redirect_uri=https%3A%2F%2Fclaude.ai%2Fx&a=b+c".utf8))
        XCTAssertEqual(f["redirect_uri"], "https://claude.ai/x")
        XCTAssertEqual(f["a"], "b c")
    }

    // MARK: Tools protocol

    private func rpc(_ body: String, call: MCP.Call = { _, _ in .text("ran") }) async -> (Int, [String: Any]) {
        let r = await MCP.handle(Data(body.utf8), call: call)
        return (r.status, (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] ?? [:])
    }

    func testInitializeListAndCall() async {
        var (status, out) = await rpc(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#)
        XCTAssertEqual(status, 200)
        let result = out["result"] as? [String: Any]
        XCTAssertEqual(result?["protocolVersion"] as? String, "2025-06-18")
        XCTAssertNotNil((result?["capabilities"] as? [String: Any])?["tools"])

        (_, out) = await rpc(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)
        XCTAssertEqual((out["result"] as? [String: Any])?["protocolVersion"] as? String, MCP.versions[0])

        (status, _) = await rpc(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        XCTAssertEqual(status, 202)

        (_, out) = await rpc(#"{"jsonrpc":"2.0","id":"a","method":"tools/list"}"#)
        let tools = (out["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        XCTAssertEqual(tools.count, SpotterTools.names.count)
        XCTAssertEqual(out["id"] as? String, "a")
        for t in tools {
            XCTAssertNotNil(t["description"], "\(t["name"]!)")
            XCTAssertEqual((t["inputSchema"] as? [String: Any])?["type"] as? String, "object")
        }

        var called: (String, [String: Any])?
        (_, out) = await rpc(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"aim_camera","arguments":{"camera":"1","pan_by_degrees":5}}}"#) { n, a in
            called = (n, a); return .error("no")
        }
        XCTAssertEqual(called?.0, "aim_camera")
        XCTAssertEqual((called?.1["pan_by_degrees"] as? NSNumber)?.intValue, 5)
        XCTAssertEqual((out["result"] as? [String: Any])?["isError"] as? Bool, true)

        (_, out) = await rpc(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"launch_rockets"}}"#)
        XCTAssertEqual((out["error"] as? [String: Any])?["code"] as? Int, -32602)
        (_, out) = await rpc(#"{"jsonrpc":"2.0","id":4,"method":"nope"}"#)
        XCTAssertEqual((out["error"] as? [String: Any])?["code"] as? Int, -32601)
        (status, _) = await rpc("not json")
        XCTAssertEqual(status, 400)
    }

    func testToolSchemasAreValidJSON() throws {
        let data = try JSONSerialization.data(withJSONObject: SpotterTools.list)
        XCTAssertGreaterThan(data.count, 1000)
        XCTAssertTrue(SpotterTools.names.isSuperset(of: ["get_spotter", "look_through_camera", "aim_camera", "save_shot",
                                                         "save_move", "set_camera_job", "let_spotter_drive"]))
    }

    // MARK: Routes and settings

    func testConnectorRoutes() {
        func route(_ m: String, _ p: String) -> CompanionRoute? { CompanionRouter.route(HTTPRequest(method: m, path: p)) }
        XCTAssertEqual(route("POST", "/mcp"), .mcp)
        XCTAssertEqual(route("GET", "/mcp"), .mcpNotStreaming)
        XCTAssertEqual(route("GET", "/.well-known/oauth-protected-resource/mcp"), .protectedResource)
        XCTAssertEqual(route("GET", "/.well-known/oauth-authorization-server"), .authServer)
        XCTAssertEqual(route("POST", "/oauth/token"), .oauthToken)
        XCTAssertEqual(route("POST", "/api/connect-code"), .connectCode)
        XCTAssertTrue(CompanionRouter.needsKey(.connectCode))
        XCTAssertFalse(CompanionRouter.needsKey(.mcp))
        let form = HTTPRequest(method: "POST", path: "/oauth/token", headers: ["content-type": "application/x-www-form-urlencoded"])
        XCTAssertTrue(CompanionRouter.isJSONPost(form))
        let notForm = HTTPRequest(method: "POST", path: "/api/connect-code", headers: ["content-type": "text/plain"])
        XCTAssertFalse(CompanionRouter.isJSONPost(notForm))
    }

    func testSettingsFromThePhoneOnlyVersionLoadWithAnywhereOff() throws {
        let old = #"{"cameras":[],"companion":{"enabled":true,"port":52392,"devices":[]}}"#
        let s = try JSONDecoder().decode(SpotterSettings.self, from: Data(old.utf8))
        XCTAssertFalse(s.companion.anywhere)
        XCTAssertEqual(s.companion.relayURL, "", "no relay is built in: each church sets its own")
        // A Mac already set up with a relay keeps it.
        let saved = #"{"cameras":[],"companion":{"enabled":true,"anywhere":true,"relayURL":"https://relay.example.org","siteID":"abc"}}"#
        let kept = try JSONDecoder().decode(SpotterSettings.self, from: Data(saved.utf8))
        XCTAssertEqual(kept.companion.relayURL, "https://relay.example.org")
        XCTAssertEqual(kept.companion.siteID, "abc")
        XCTAssertEqual(s.companion.siteID, "")
        XCTAssertTrue(s.companion.claudeGrants.isEmpty)

        var full = SpotterSettings(cameras: [])
        full.companion.anywhere = true
        full.companion.siteID = "abc"
        full.companion.claudeGrants = [ConnectorGrant(refreshHash: "h")]
        let back = try JSONDecoder().decode(SpotterSettings.self, from: JSONEncoder().encode(full))
        XCTAssertTrue(back.companion.anywhere)
        XCTAssertEqual(back.companion.siteID, "abc")
        XCTAssertEqual(back.companion.claudeGrants.first?.refreshHash, "h")
        XCTAssertNotEqual(CompanionConfig.relaySecretAccount(site: "a"), CompanionConfig.relaySecretAccount(site: "b"))
    }
}
