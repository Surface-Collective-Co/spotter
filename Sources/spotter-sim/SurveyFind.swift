import Foundation
import SpotterCore

/// `spotter-sim survey-find`: what the room survey's "find things" step sees in one picture, to
/// compare models and check where Claude points.
func runSurveyFind() async {
    guard CommandLine.arguments.count > 2, let picture = try? Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])) else {
        print("usage: spotter-sim survey-find PICTURE.jpg [--model claude-haiku-5-5] [--effort low]"); exit(2)
    }
    guard let credential = ClaudeKey.credential() else { print("no Claude key or sign-in"); exit(1) }
    var client = ClaudeClient(credential: credential, model: option("--model") ?? ClaudeClient.haiku, timeout: 120)
    client.effort = option("--effort") ?? "low"
    let started = Date()
    do {
        let (found, usage) = try await SurveyClaude.find(picture, client: client)
        print(String(format: "%@ (%@): %d things in %.1f s, $%.4f", client.model, client.effort, found.things.count,
                     Date().timeIntervalSince(started), usage.dollars(.of(client.model))))
        for t in found.things {
            print(String(format: "  %-24@ %-12@ x %.2f y %.2f  w %.2f h %.2f  seats %@", t.name as NSString, t.kind as NSString,
                         t.x, t.y, t.width, t.height, t.seats as NSString))
        }
    } catch {
        print("\(client.model): \(error.localizedDescription)"); exit(1)
    }
}
