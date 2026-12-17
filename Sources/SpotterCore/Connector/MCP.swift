import Foundation

/// What a tool hands back to Claude.
public struct ToolResult {
    public var content: [[String: Any]]
    public var isError: Bool

    public static func text(_ s: String) -> ToolResult { ToolResult(content: [["type": "text", "text": s]], isError: false) }
    public static func error(_ s: String) -> ToolResult { ToolResult(content: [["type": "text", "text": s]], isError: true) }
    public static func json(_ obj: Any) -> ToolResult {
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return .text(String(decoding: data, as: UTF8.self))
    }
    public static func image(_ jpeg: Data, caption: String) -> ToolResult {
        ToolResult(content: [["type": "image", "data": jpeg.base64EncodedString(), "mimeType": "image/jpeg"],
                             ["type": "text", "text": caption]], isError: false)
    }

    var json: [String: Any] { ["content": content, "isError": isError] }
}

/// A Model Context Protocol server over plain HTTP: each POST carries one JSON-RPC message
/// (or a batch) and gets a plain JSON answer. No streams, no sessions.
public enum MCP {
    public static let versions = ["2025-11-25", "2025-06-18", "2025-03-26"]
    public static let serverInfo: [String: Any] = ["name": "spotter", "title": "Spotter", "version": "1"]
    public static let instructions = """
    Spotter runs the PTZ cameras and video switcher at church. These tools can set up and change \
    everything in Spotter (cameras, saved shots and moves, what each camera does and how it frames \
    people in each part of the service, its color, brightness, focus and saved looks, the stage area, the switcher, the cue list and the other \
    settings) and run a service (service moment, rehearsal, switcher, cues, recording, who to follow). Every \
    change is saved on the Spotter Mac straight away. Start with get_spotter; its \
    not_through_claude list says what can only be done on the Mac and why. Before saving a shot, \
    look_through_camera and aim_camera until the picture is right. Real cameras only move when no \
    camera is live on the screen; if Spotter refuses, pass its reason on.
    """

    public typealias Call = (_ name: String, _ arguments: [String: Any]) async -> ToolResult

    public static func handle(_ body: Data, call: Call) async -> HTTPResponse {
        guard let parsed = try? JSONSerialization.jsonObject(with: body) else {
            return .json(400, rpcError(nil, -32700, "Parse error"))
        }
        if let batch = parsed as? [[String: Any]] {
            var answers: [[String: Any]] = []
            for m in batch { if let a = await answer(m, call: call) { answers.append(a) } }
            return answers.isEmpty ? HTTPResponse(status: 202) : .json(200, answers)
        }
        guard let message = parsed as? [String: Any] else { return .json(400, rpcError(nil, -32600, "Invalid Request")) }
        guard let a = await answer(message, call: call) else { return HTTPResponse(status: 202) }
        return .json(200, a)
    }

    /// nil for notifications and responses (nothing to answer).
    static func answer(_ m: [String: Any], call: Call) async -> [String: Any]? {
        guard let method = m["method"] as? String else { return nil }
        let id = m["id"]
        guard id != nil, !(id is NSNull) else { return nil }
        let params = m["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? versions[0]
            return result(id, ["protocolVersion": versions.contains(asked) ? asked : versions[0],
                               "capabilities": ["tools": ["listChanged": false]],
                               "serverInfo": serverInfo, "instructions": instructions])
        case "ping":
            return result(id, [:])
        case "tools/list":
            return result(id, ["tools": SpotterTools.list])
        case "tools/call":
            guard let name = params["name"] as? String, SpotterTools.names.contains(name) else {
                return rpcError(id, -32602, "Unknown tool")
            }
            let r = await call(name, params["arguments"] as? [String: Any] ?? [:])
            return result(id, r.json)
        case "resources/list": return result(id, ["resources": []])
        case "prompts/list": return result(id, ["prompts": []])
        default:
            return rpcError(id, -32601, "Method not found")
        }
    }

    static func result(_ id: Any?, _ r: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id ?? NSNull(), "result": r] }
    static func rpcError(_ id: Any?, _ code: Int, _ message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]]
    }
}

/// The tools Claude sees.
public enum SpotterTools {
    static func obj(_ props: [String: Any], required: [String] = []) -> [String: Any] {
        ["type": "object", "properties": props, "required": required, "additionalProperties": false]
    }
    static let camera: [String: Any] = ["type": "string", "description": "Camera name (e.g. \"Camera 1\") or number (1, 2, 3)."]
    static func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
    static func num(_ d: String) -> [String: Any] { ["type": "number", "description": d] }

    public static let list: [[String: Any]] = core + picture + operating + setup + learning

    static let core: [[String: Any]] = [
        ["name": "get_spotter",
         "title": "See Spotter's setup",
         "description": "Everything set up in Spotter: the cameras (live or not, paused or not, where each points, every setting), their saved shots and moves, what each camera does and how it frames people in each part of the service, the switcher and its buttons, the cue list, the other settings, the current service moment, and whether Claude may move cameras right now.",
         "inputSchema": obj([:]),
         "annotations": ["readOnlyHint": true]],
        ["name": "look_through_camera",
         "title": "Look through a camera",
         "description": "A current picture from one camera, with where it's pointing and the people it sees (numbered, for follow_person). Use it before and after aiming.",
         "inputSchema": obj(["camera": camera], required: ["camera"]),
         "annotations": ["readOnlyHint": true]],
        ["name": "aim_camera",
         "title": "Aim a camera",
         "description": "Turn a camera and/or set its zoom, then wait until it gets there. Turns are relative to where it points now (positive pan = right, positive tilt = up). Zoom is a level from 0 (widest) to 100 (tightest). Spotter stops driving this camera while Claude aims it (see let_spotter_drive). Refused while any camera is live on the screen.",
         "inputSchema": obj(["camera": camera,
                             "pan_by_degrees": num("Degrees to turn left (negative) or right (positive)."),
                             "tilt_by_degrees": num("Degrees to tilt down (negative) or up (positive)."),
                             "zoom_percent": num("Zoom level 0-100.")], required: ["camera"]),
         "annotations": ["destructiveHint": false, "idempotentHint": false]],
        ["name": "go_to_shot",
         "title": "Send a camera to a saved shot",
         "description": "Moves a camera to one of its saved shots. Refused while any camera is live on the screen.",
         "inputSchema": obj(["camera": camera, "shot": str("Saved shot name.")], required: ["camera", "shot"])],
        ["name": "save_shot",
         "title": "Save a shot",
         "description": "Saves where the camera points now as a named shot. If the camera already has a shot with that name, it's updated to the current view. Say what it shows with place: shots of the congregation are kept off the screen during the invitation.",
         "inputSchema": obj(["camera": camera, "name": str("Shot name, e.g. \"Pulpit\" or \"Band wide\"."),
                             "place": ["type": "string", "enum": PlaceKind.allCases.map(\.rawValue),
                                       "description": "What the shot shows (optional)."]],
                            required: ["camera", "name"])],
        ["name": "rename_shot",
         "title": "Rename a shot or say what it shows",
         "description": "Renames a saved shot and/or changes what it shows (place). Shots of the congregation are kept off the screen during the invitation.",
         "inputSchema": obj(["camera": camera, "shot": str("Current name."), "new_name": str("New name (optional)."),
                             "place": ["type": "string", "enum": PlaceKind.allCases.map(\.rawValue) + ["none"],
                                       "description": "What the shot shows (optional)."]], required: ["camera", "shot"])],
        ["name": "delete_shot",
         "title": "Delete a shot",
         "description": "Deletes a saved shot from a camera.",
         "inputSchema": obj(["camera": camera, "shot": str("Saved shot name.")], required: ["camera", "shot"]),
         "annotations": ["destructiveHint": true]],
        ["name": "save_move",
         "title": "Save a move",
         "description": "Creates or updates a slow camera move from one framing to another over a set time (for example a push-in from the wide shot to the pulpit). Start and end are saved shot names, or \"current\" for where the camera points now. If the camera already has a move with this name, it's updated; leave out anything you don't want to change.",
         "inputSchema": obj(["camera": camera, "name": str("Move name, e.g. \"Push in on pulpit\"."),
                             "start_shot": str("Saved shot to start from, or \"current\"."),
                             "end_shot": str("Saved shot to end on, or \"current\"."),
                             "seconds": num("How long the move takes, 1-120. Spotter keeps it within what the camera can do."),
                             "ending": ["type": "string", "enum": ["hold", "back_and_forth", "start_over"],
                                        "description": "After the move: hold at the end, go back and forth, or start over (start over only goes back while off air)."]],
                         required: ["camera", "name"])],
        ["name": "delete_move",
         "title": "Delete a move",
         "description": "Deletes a saved move from a camera.",
         "inputSchema": obj(["camera": camera, "move": str("Move name.")], required: ["camera", "move"]),
         "annotations": ["destructiveHint": true]],
        ["name": "try_move",
         "title": "Try a move",
         "description": "Plays a saved move on the camera now, to see it. Refused while any camera is live on the screen.",
         "inputSchema": obj(["camera": camera, "move": str("Move name.")], required: ["camera", "move"])],
        ["name": "set_camera_job",
         "title": "Set what a camera does in a part of the service",
         "description": "Sets a camera's job for one service moment (worship, preaching, invitation, announcements or prayer). Jobs: follow (follow a person at a size), hold_shot (go to a saved shot and stay), rotate (move slowly between saved shots, only while off air), play_move (play a saved move, when it goes live or right away), stay_still. For follow, headroom and placement set how the person is framed in that moment (they can be sent without job to change only the framing). Changing the current moment's job takes effect now, so it's refused if the camera may not move.",
         "inputSchema": obj(["camera": camera,
                             "mode": ["type": "string", "enum": ["worship", "preaching", "invitation", "announcements", "prayer"]],
                             "job": ["type": "string", "enum": ["follow", "hold_shot", "rotate", "play_move", "stay_still"]],
                             "size": ["type": "string", "enum": ["headshot", "close", "medium", "cowboy", "full", "wide"],
                                      "description": "For follow: headshot (head and shoulders), close (chest up), medium (waist up), cowboy (mid-thigh up), full (head to toe), wide (whole person with room around them)."],
                             "shot": str("For hold_shot: the saved shot."),
                             "shots": ["type": "array", "items": ["type": "string"], "description": "For rotate: saved shots in order."],
                             "seconds": num("For rotate: seconds on each shot (5-120)."),
                             "move": str("For play_move: the saved move."),
                             "start": ["type": "string", "enum": ["when_live", "right_away"], "description": "For play_move."],
                             "headroom": ["type": "string", "enum": ["less", "normal", "more"], "description": "For follow: room above the head."],
                             "placement": ["type": "string", "enum": ["automatic", "centre", "left_third", "right_third"],
                                           "description": "For follow: where the person sits across the picture. automatic centres them and leaves room on the side they face or walk toward."]],
                         required: ["camera", "mode"])],
        ["name": "let_spotter_drive",
         "title": "Hand a camera back to Spotter",
         "description": "Lets Spotter drive the camera again (it does its job for the current service moment). Refused while any camera is live on the screen.",
         "inputSchema": obj(["camera": camera], required: ["camera"])],
        ["name": "stop_camera",
         "title": "Stop a camera",
         "description": "Stops the camera where it is and pauses Spotter on it. Always allowed.",
         "inputSchema": obj(["camera": camera], required: ["camera"])],
    ]

    public static let names: Set<String> = Set(list.compactMap { $0["name"] as? String })
}
