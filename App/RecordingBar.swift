import SpotterCore
import SwiftUI

/// Record, Stop and Go live, with how it's going. Only there once a recorder is set up.
struct RecordingBar: View {
    @Environment(AppModel.self) private var model
    @State private var asking: Asking?

    private enum Asking: Identifiable {
        case stop, goLive, endStream
        var id: Self { self }
        var what: (stream: Bool, on: Bool) { self == .stop ? (false, false) : (true, self == .goLive) }
    }

    var body: some View {
        let hasButtons = !model.recorders.isEmpty || model.stream != nil
        if hasButtons || !model.recordingWarnings.isEmpty || model.recordingMessage != nil {
            VStack(alignment: .leading, spacing: 6) {
                if hasButtons { HStack(spacing: 10) {
                    if !model.recorders.isEmpty { recording.disabled(model.recordingBusy) }
                    if let s = model.stream {
                        if !model.recorders.isEmpty { Divider().frame(height: 18) }
                        streaming(s).disabled(model.streamBusy)
                    }
                } }
                ForEach(model.recordingWarnings) { w in
                    HStack(spacing: 8) {
                        Label(w.text, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(w.level == .serious ? Palette.onAir : Palette.accent)
                            .fixedSize(horizontal: false, vertical: true)
                        if w.canDismiss { Button("OK") { model.dismiss(w) }.controlSize(.small) }
                    }
                }
                if let message = model.recordingMessage {
                    Label(message, systemImage: "exclamationmark.circle").foregroundStyle(Palette.onAir)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.callout)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 8))
            .confirmationDialog(question?.text ?? "", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { a in
                Button(model.recordingQuestion(stream: a.what.stream, on: a.what.on)?.ok ?? "OK", role: a == .goLive ? nil : .destructive) {
                    switch a {
                    case .stop: model.stopRecording()
                    case .goLive: model.goLive()
                    case .endStream: model.endStream()
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private var question: (text: String, ok: String)? {
        asking.flatMap { model.recordingQuestion(stream: $0.what.stream, on: $0.what.on) }
    }

    @ViewBuilder
    private var recording: some View {
        if model.canStartRecording {
            Button { model.startRecording() } label: {
                Label(model.isRecording ? "Record the rest" : "Record", systemImage: "record.circle")
            }
            .help("Start every recorder that isn't recording yet")
        }
        if model.isRecording {
            Button { asking = .stop } label: { Label("Stop…", systemImage: "stop.fill") }
                .help("Stop every recorder")
            Label(model.recordingSeconds.map { "Recording \(RecordingWords.clock($0))" } ?? "Recording", systemImage: "circle.fill")
                .foregroundStyle(Palette.onAir).fontWeight(.semibold).monospacedDigit().fixedSize()
        }
        let words = model.recorders.map { "\($0.name): \(model.describe($0.report))" }.joined(separator: "   ")
        Text(words).foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.tail).help(words)
        Spacer(minLength: 0)
    }

    @ViewBuilder
    private func streaming(_ s: StreamReport) -> some View {
        if model.isStreaming {
            Label(s.phase == .live ? model.streamSeconds.map { "LIVE \(RecordingWords.clock($0))" } ?? "LIVE" : "Connecting…", systemImage: "dot.radiowaves.left.and.right")
                .foregroundStyle(s.phase == .live ? Palette.onAir : Palette.accent).fontWeight(.semibold).monospacedDigit().fixedSize()
                .help(model.describe(s))
            Button("End stream…") { asking = .endStream }.fixedSize()
        } else {
            if !s.connected || !s.canStream { Text("Stream: \(model.describe(s))").foregroundStyle(Palette.muted).lineLimit(1) }
            Button("Go live…") { asking = .goLive }.fixedSize()
                .disabled(!s.connected || !s.canStream)
                .help("Start the \(s.device)'s live stream\(s.service.isEmpty ? "" : " to \(s.service)")")
        }
        if model.recorders.isEmpty { Spacer(minLength: 0) }
    }
}
