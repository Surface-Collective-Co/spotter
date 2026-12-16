import Foundation
import SpotterCore

/// Keeping the lyrics key right. Volunteers change it by accident on the switcher's panel (the
/// usual one: its blend, so lyrics glow through the picture), and few know how to put it back.
extension AppModel {
    /// What the repair button says, or nil when repairs aren't turned on.
    var fixLyricsTitle: String? {
        switcher.enabled && switcher.keyRepair.enabled ? "Fix \(switcher.repairedKeyName)" : nil
    }

    /// Puts the lyrics key right now, without turning it on or off.
    func fixLyrics() {
        guard switcher.keyRepair.enabled else { return }
        record("\(switcher.repairedKeyName) key put back to its settings")
        runKeyRepair(thenShow: nil)
    }

    /// Sends the repair, then fades `key` on if one is given. The recording on the switcher gets a
    /// moment to finish, and camera buttons keep working meanwhile.
    func runKeyRepair(thenShow wanted: Int?) {
        // Lyrics that were already on their way still come on.
        let key = wanted ?? keyComingOn
        cancelKeyRepair()
        let repair = switcher.keyRepair
        let me = switcher.me
        let settings = repair.settingCommands(me: me)
        // The settings go before the recording too: if lyrics are already up with the wrong blend,
        // that fixes it at once instead of after the recording.
        let recording = repair.recordingCommands().isEmpty ? [] : settings + repair.recordingCommands()
        var rest = settings
        if let key { rest.append(RossTalk.keyAutoOn(me: me, key: key)) }
        lyricsWatch.noteRepair(now: ProcessInfo.processInfo.systemUptime)
        if rehearsal {
            sendWhenRehearsing(recording + rest)
            return
        }
        keyComingOn = key
        keyTask = Task { [weak self] in
            var ok = true
            if !recording.isEmpty {
                ok = await self?.sendWhenFree(recording) ?? false
                if ok { try? await Task.sleep(for: .seconds(KeyRepairConfig.recordingSeconds)) }
            }
            if ok, !Task.isCancelled, !rest.isEmpty { ok = await self?.sendWhenFree(rest) ?? false }
            guard let self, !Task.isCancelled else { return }
            if ok, let key { self.markKey(key, on: true) }
            self.lyricsWatch.noteRepair(now: ProcessInfo.processInfo.systemUptime)
            self.keyComingOn = nil
            self.keyTask = nil
        }
    }

    /// Stops a repair that's still going, so lyrics someone just took off don't come back on.
    func cancelKeyRepair() {
        keyTask?.cancel()
        keyTask = nil
        keyComingOn = nil
    }

    /// Someone turned lyrics on at the switcher's panel: put the key right straight away.
    func watchForLyrics() {
        let repair = switcher.keyRepair
        let on = tallyIsReceiving ? repair.input.flatMap { onAir.tally.programState(input: $0) } : nil
        let cameOn = lyricsWatch.cameOn(on, now: ProcessInfo.processInfo.systemUptime)
        guard cameOn, canRepairByItself else { return }
        record("\(switcher.repairedKeyName) came on at the switcher: key put back to its settings")
        runKeyRepair(thenShow: nil)
    }

    /// Not in rehearsal (nothing is sent), and not while Spotter has promised only to watch.
    var canRepairByItself: Bool {
        switcher.enabled && switcher.keyRepair.enabled && !rehearsal && !isLearningService
            && !switcher.host.isEmpty && keyTask == nil
    }
}
