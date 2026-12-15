import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Decodes H.264/H.265 access units into BGRA pixel buffers with the Mac's hardware decoder.
public final class VideoDecoder: @unchecked Sendable {
    public let codec: VideoCodec
    private var vps: [UInt8]?, sps: [UInt8]?, pps: [UInt8]?
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private var sawKeyframe = false
    public var onFrame: ((CVPixelBuffer, Double) -> Void)?
    public private(set) var framesDecoded = 0
    public private(set) var lastError: OSStatus = noErr

    public init(codec: VideoCodec, parameterSets: [[UInt8]] = []) {
        self.codec = codec
        for p in parameterSets { noteParameterSet(p) }
    }

    deinit {
        if let session { VTDecompressionSessionInvalidate(session) }
    }

    /// Decodes one access unit. `seconds` is its presentation time.
    public func decode(_ au: AccessUnit, seconds: Double) {
        var picture: [[UInt8]] = []
        var keyframe = false
        for n in au.nalus {
            if noteParameterSet(n) { continue }
            if NALU.isKeyframe(n, codec: codec) { keyframe = true }
            if isVideoData(n) { picture.append(n) }
        }
        guard !picture.isEmpty else { return }
        if keyframe { sawKeyframe = true }
        guard sawKeyframe else { return }  // wait for a clean starting picture
        guard let session = readySession() else { return }

        var avcc = Data()
        for n in picture {
            var len = UInt32(n.count).bigEndian
            withUnsafeBytes(of: &len) { avcc.append(contentsOf: $0) }
            avcc.append(contentsOf: n)
        }
        guard let sample = makeSample(avcc, seconds: seconds) else { return }
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            [weak self] status, _, image, pts, _ in
            guard let self, status == noErr, let image else {
                if let self, status != noErr { self.lastError = status }
                return
            }
            self.framesDecoded += 1
            self.onFrame?(image, pts.isValid ? pts.seconds : seconds)
        }
        if status != noErr {
            lastError = status
            if status == kVTInvalidSessionErr { resetSession() }
        }
    }

    private func isVideoData(_ n: [UInt8]) -> Bool {
        switch codec {
        case .h264: return (1...5).contains(NALU.h264Type(n))
        case .h265: return NALU.h265Type(n) <= 31
        }
    }

    /// Remembers SPS/PPS(/VPS). Returns true when `n` was a parameter set.
    @discardableResult
    private func noteParameterSet(_ n: [UInt8]) -> Bool {
        switch codec {
        case .h264:
            switch NALU.h264Type(n) {
            case 7: if sps != n { sps = n; resetFormat() }; return true
            case 8: if pps != n { pps = n; resetFormat() }; return true
            default: return false
            }
        case .h265:
            switch NALU.h265Type(n) {
            case 32: if vps != n { vps = n; resetFormat() }; return true
            case 33: if sps != n { sps = n; resetFormat() }; return true
            case 34: if pps != n { pps = n; resetFormat() }; return true
            default: return false
            }
        }
    }

    private func resetFormat() {
        format = nil
        resetSession()
    }

    private func resetSession() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
    }

    private func readySession() -> VTDecompressionSession? {
        if let session { return session }
        if format == nil { format = makeFormat() }
        guard let format else { return nil }
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var s: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                                  imageBufferAttributes: attrs as CFDictionary, outputCallback: nil,
                                                  decompressionSessionOut: &s)
        if status != noErr { lastError = status; return nil }
        session = s
        return s
    }

    private func makeFormat() -> CMVideoFormatDescription? {
        var sets: [[UInt8]]
        switch codec {
        case .h264:
            guard let sps, let pps else { return nil }
            sets = [sps, pps]
        case .h265:
            guard let vps, let sps, let pps else { return nil }
            sets = [vps, sps, pps]
        }
        var desc: CMVideoFormatDescription?
        let datas = sets.map { Data($0) }
        let status: OSStatus = datas[0].withUnsafeBytes { b0 in
            datas[1].withUnsafeBytes { b1 in
                let p0 = b0.bindMemory(to: UInt8.self).baseAddress!, p1 = b1.bindMemory(to: UInt8.self).baseAddress!
                if datas.count == 2 {
                    let ptrs = [p0, p1], sizes = [datas[0].count, datas[1].count]
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: nil, parameterSetCount: 2, parameterSetPointers: ptrs, parameterSetSizes: sizes,
                        nalUnitHeaderLength: 4, formatDescriptionOut: &desc)
                }
                return datas[2].withUnsafeBytes { b2 in
                    let p2 = b2.bindMemory(to: UInt8.self).baseAddress!
                    let ptrs = [p0, p1, p2], sizes = datas.map(\.count)
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: nil, parameterSetCount: 3, parameterSetPointers: ptrs, parameterSetSizes: sizes,
                        nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &desc)
                }
            }
        }
        if status != noErr { lastError = status; return nil }
        return desc
    }

    private func makeSample(_ data: Data, seconds: Double) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        let length = data.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: length, flags: 0,
                                                 blockBufferOut: &block) == noErr, let block else { return nil }
        let copied = data.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: length) }
        guard copied == noErr else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(seconds: seconds, preferredTimescale: 90000),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        var size = length
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
                                        sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
                                        sampleSizeArray: &size, sampleBufferOut: &sample) == noErr else { return nil }
        return sample
    }
}
