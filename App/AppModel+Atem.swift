import Foundation
import SpotterCore

/// What the screens show about a connected ATEM.
struct AtemStatus: Equatable {
    var connected = false
    var model = ""
    var problem: String?
    /// The keys it has, numbered the way buttons are.
    var keys: [Int] = []
    var mixEffects = 1
    var outputs = 0
    var choices: [Choice] = []

    struct Choice: Equatable, Identifiable {
        var source: String, name: String
        var id: String { source }
    }
}

extension AppModel {
    var atemNow: AtemLive.Snapshot? { (link as? AtemClient)?.live.now }

    /// What's wrong with the switcher, if anything: the last thing that failed, or the connection.
    var switcherTrouble: String? { switcherMessage ?? atem?.problem }

    /// Runs with every refresh: copies what the ATEM reports to where the screens look.
    func updateAtem() {
        guard let now = atemNow else {
            if atem != nil { atem = nil }
            if lyricsWarning != nil { lyricsWarning = nil }
            lyricsWrongSince = nil
            return
        }
        let me = switcher.me
        let status = AtemStatus(connected: now.connected, model: now.state.model, problem: now.problem,
                                keys: now.state.keys(me: me), mixEffects: max(1, now.state.mixEffectCount), outputs: now.state.outputs,
                                choices: now.state.buttonChoices.map { .init(source: $0.source, name: $0.name) })
        if status != atem { atem = status }
        if now.connected { setActiveKeys(Set(status.keys.filter { now.isKeyOn($0, me: me) })) }
        watchLyricsLook(now)
    }

    /// Lyrics that are up and no longer look the way they should: say so, and let a person decide
    /// (they may be changing it on purpose). Lyrics coming on are put right by `watchForLyrics`.
    private func watchLyricsLook(_ now: AtemLive.Snapshot) {
        let repair = switcher.keyRepair
        let wrong = now.connected && repair.enabled && keyTask == nil && !now.isFading(repair.key)
            && now.isKeyOn(repair.key, me: switcher.me)
            && repair.atemLook.map { !now.state.has($0, key: repair.key, me: switcher.me) } == true
        guard wrong else {
            lyricsWrongSince = nil
            if lyricsWarning != nil { lyricsWarning = nil }
            return
        }
        let uptime = ProcessInfo.processInfo.systemUptime
        let since = lyricsWrongSince ?? uptime
        lyricsWrongSince = since
        // A repair on its way gets a moment first.
        if lyricsWarning == nil, uptime - since >= 1.5 {
            lyricsWarning = "\(switcher.repairedKeyName) settings were changed on the switcher. If they look wrong, press Fix \(switcher.repairedKeyName)."
            record("\(switcher.repairedKeyName) settings were changed on the switcher")
        }
    }

    /// How a key is set up on the ATEM right now, to remember as the way it should look.
    func lyricsLookNow(key: Int) -> AtemKeyLook? {
        guard let now = atemNow, now.connected else { return nil }
        return now.state.look(key, me: switcher.me)
    }

    /// A remembered look in a few words, with the source's own name.
    func describe(_ look: AtemKeyLook) -> String {
        look.summary { id in self.atemNow?.state.sources[id]?.name }
    }

    /// What an ATEM button shows, in words.
    func sourceName(_ source: String) -> String {
        atem?.choices.first { $0.source == source.uppercased() }.map { "\($0.name) (\($0.source))" } ?? source
    }
}
