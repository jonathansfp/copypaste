import AVFoundation
import ScreenCaptureKit

/// Captures what the Mac is playing (a WhatsApp voice message, a video…) through ScreenCaptureKit and
/// hands it over as PCM buffers in `SystemAudioTap.format`. Uses the Screen Recording permission.
final class SystemAudioTap: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!

    private let onBuffer: (AVAudioPCMBuffer) -> Void
    private let queue = DispatchQueue(label: "copypaste.system-audio")
    private var stream: SCStream?
    private var converter: AVAudioConverter?

    init(onBuffer: @escaping (AVAudioPCMBuffer) -> Void) {
        self.onBuffer = onBuffer
    }

    func start() async throws {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw AIError(message: L("para ouvir o som do Mac, permita o CopyPaste em Ajustes do Sistema › Privacidade e Segurança › Gravação de Tela"))
        }
        guard let display = content.displays.first else { throw AIError(message: L("tela não encontrada")) }
        let cfg = SCStreamConfiguration()
        cfg.capturesAudio = true
        cfg.excludesCurrentProcessAudio = true // leaves out the app's own start/stop sounds
        cfg.sampleRate = 48_000
        cfg.channelCount = 2
        // Only the sound matters: the smallest, slowest video possible.
        cfg.width = 2
        cfg.height = 2
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        cfg.showsCursor = false
        let s = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: cfg, delegate: self)
        // A screen output too, otherwise ScreenCaptureKit logs every dropped frame.
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s
    }

    func stop() {
        guard let s = stream else { return }
        stream = nil
        Task { try? await s.stopCapture() }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, let pcm = convert(sampleBuffer) else { return }
        onBuffer(pcm)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Diag.log("ditado: captura do som do Mac parou: \(error)")
    }

    private func convert(_ sb: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let desc = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc),
              let fmt = AVAudioFormat(streamDescription: asbd) else { return nil }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sb))
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames) else { return nil }
        buf.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(frames),
                                                           into: buf.mutableAudioBufferList) == noErr else { return nil }
        if fmt == Self.format { return buf }

        if converter == nil || converter?.inputFormat != fmt {
            converter = AVAudioConverter(from: fmt, to: Self.format)
        }
        guard let converter else { return nil }
        let cap = AVAudioFrameCount(Double(frames) * Self.format.sampleRate / fmt.sampleRate + 32)
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: cap) else { return nil }
        var fed = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buf
        }
        return err == nil && out.frameLength > 0 ? out : nil
    }
}
