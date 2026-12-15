import Foundation

/// The page a person sees when they connect Claude to Spotter.
public enum ConnectorPages {
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    /// The sign-in request's fields carried through the form.
    public static let carried = ["response_type", "client_id", "redirect_uri", "code_challenge", "code_challenge_method",
                                 "state", "scope", "resource"]

    public static func authorize(_ params: [String: String], message: String?) -> String {
        let hidden = carried.compactMap { k in
            params[k].map { "<input type=\"hidden\" name=\"\(k)\" value=\"\(escape($0))\">" }
        }.joined(separator: "\n")
        let note = message.map { "<p class=\"msg\">\(escape($0))</p>" } ?? ""
        return page(title: "Connect Claude to Spotter", body: """
        <h1>Connect Claude to Spotter</h1>
        <p>Claude will be able to see the cameras, save shots and moves, and set what each camera does. \
        It can only move cameras when none is live on the screen.</p>
        <p>Type the connect code from Spotter. Get one on your paired phone (<b>Connect Claude</b> at the bottom) \
        or on the Spotter Mac (<b>Setup → Phone → Get a connect code</b>).</p>
        <form method="post" action="authorize">
        \(hidden)
        <input name="connect_code" class="code" inputmode="numeric" autocomplete="one-time-code" maxlength="7" placeholder="000000" autofocus>
        <button type="submit">Connect</button>
        </form>
        \(note)
        """)
    }

    public static func problem(_ message: String) -> String {
        page(title: "Spotter", body: "<h1>Can't connect</h1><p class=\"msg\">\(escape(message))</p>")
    }

    static func page(title: String, body: String) -> String {
        """
        <!DOCTYPE html><html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1"><title>\(escape(title))</title>
        <style>
        body { margin:0; padding:24px; background:#0e1013; color:#eef0f3; font:17px/1.4 -apple-system,system-ui,sans-serif; }
        main { max-width:440px; margin:6vh auto 0; } h1 { font-size:24px; margin:0 0 10px; } p { color:#b4bac3; }
        input { font:inherit; width:100%; box-sizing:border-box; color:#eef0f3; background:#0b0d10; border:1px solid #2a2f37;
                border-radius:11px; padding:13px; margin:8px 0 12px; }
        .code { font-size:28px; letter-spacing:8px; text-align:center; }
        button { font:inherit; font-weight:700; width:100%; padding:13px; border-radius:11px; border:0; background:#f2b84b; color:#1a1405; }
        .msg { color:#ffb4b6; }
        </style></head><body><main>
        \(body)
        </main></body></html>
        """
    }
}
