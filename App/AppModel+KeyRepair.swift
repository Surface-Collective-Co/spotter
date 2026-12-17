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
        guard !needsLyricsLook else {
            switcherMessage = AtemError.nothingRemembered.errorDescription
            return
        }
        record("\(switcher.repairedKeyName) key put back to its settings")
        runKeyRepair(thenShow: nil)
    }

    /// An ATEM repair has nothing to go by until someone presses "Remember how lyrics look now".
    var needsLyricsLook: Bool { switcher.make == .atem && switcher.keyRepair.atemLook == nil }

    /// Sends the repair, then fades `key` on if one is given. The recording on the switcher gets a
    /// moment to finish, and camera buttons keep working meanwhile.
    func runKeyRepair(thenShow wanted: Int?) {
        // Lyrics that were already on their way still come on.
        let key = wanted ?? keyComingOn
        cancelKeyRepair()
        let repair = switcher.keyRepair
        let isAtem = switcher.make == .atem
        let fix: [SwitcherAction] = needsLyricsLook ? [] : [.repairKey(repair)]
        // The settings go before the recording too: if lyrics are already up with the wrong blend,
        // that fixes it at once instead of after the recording.
        let recording = isAtem || repair.recordingCommands().isEmpty ? [] : fix + [.repairRecording(repair)]
        let show: [SwitcherAction] = key.map { [.key($0, on: true, frames: switcher.transitionFrames)] } ?? []
        lyricsWatch.noteRepair(now: ProcessInfo.processInfo.systemUptime)
        if rehearsal {
            sendWhenRehearsing(recording + fix + show)
            return
        }
        keyComingOn = key
        keyTask = Task { [weak self] in
            var ok = true
            if !recording.isEmpty {
                ok = await self?.sendWhenFree(recording) ?? false
                if ok { try? await Task.sleep(for: .seconds(KeyRepairConfig.recordingSeconds)) }
            }
            if isAtem, !fix.isEmpty, !show.isEmpty {
                // An ATEM says when a setting didn't stick. The words still go up.
                let fixed = await self?.sendWhenFree(fix) ?? false
                let problem = self?.switcherMessage
                if !Task.isCancelled { ok = await self?.sendWhenFree(show) ?? false }
                if ok, !fixed, !Task.isCancelled { self?.switcherMessage = problem }
            } else if ok, !Task.isCancelled, !(fix + show).isEmpty {
                ok = await self?.sendWhenFree(fix + show) ?? false
            }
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
        let on: Bool?
        if switcher.make == .atem {
            on = atemNow.flatMap { $0.connected ? $0.isKeyOn(repair.key, me: switcher.me) : nil }
        } else {
            on = tallyIsReceiving ? repair.input.flatMap { onAir.tally.programState(input: $0) } : nil
        }
        let cameOn = lyricsWatch.cameOn(on, now: ProcessInfo.processInfo.systemUptime)
        guard cameOn, canRepairByItself else { return }
        record("\(switcher.repairedKeyName) came on at the switcher: key put back to its settings")
        runKeyRepair(thenShow: nil)
    }

    /// Not in rehearsal (nothing is sent), and not while Spotter has promised only to watch.
    var canRepairByItself: Bool {
        switcher.enabled && switcher.keyRepair.enabled && !rehearsal && !isLearningService
            && !switcher.host.isEmpty && keyTask == nil && !needsLyricsLook
    }
}
