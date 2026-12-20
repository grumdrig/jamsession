import AVFoundation

func check(_ status: OSStatus, _ what: String) throws {
    if status != noErr { throw JamError("\(what): OSStatus \(status)") }
}

/// Lossless copies of recorded tracks, made with macOS's own FLAC encoder.
public enum FLAC {
    static let chunk: AVAudioFrameCount = 1 << 18

    /// Encodes `source` (e.g. a WAV) as FLAC at `destination`, keeping its bit depth.
    /// `progress` gets the number of frames in each chunk as it's encoded.
    public static func encode(_ source: URL, to destination: URL,
                              progress: (AVAudioFrameCount) -> Void = { _ in }) throws {
        let input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        let src = input.fileFormat.settings
        let bits = src[AVLinearPCMBitDepthKey] as? Int ?? 16
        let tmp = destination.deletingLastPathComponent()
            .appending(path: ".\(destination.lastPathComponent).partial")
        try? FileManager.default.removeItem(at: tmp)
        // The source bit depth goes in the format flags. (Written with ExtAudioFile:
        // AVAudioFile drops these flags, and the encoder then writes 24-bit.)
        let flags: AudioFormatFlags = switch bits {
            case ...16: kAppleLosslessFormatFlag_16BitSourceData
            case 17...20: kAppleLosslessFormatFlag_20BitSourceData
            case 21...24: kAppleLosslessFormatFlag_24BitSourceData
            default: kAppleLosslessFormatFlag_32BitSourceData
        }
        var asbd = AudioStreamBasicDescription(
            mSampleRate: input.fileFormat.sampleRate, mFormatID: kAudioFormatFLAC, mFormatFlags: flags,
            mBytesPerPacket: 0, mFramesPerPacket: 0, mBytesPerFrame: 0,
            mChannelsPerFrame: input.fileFormat.channelCount, mBitsPerChannel: 0, mReserved: 0)
        var output: ExtAudioFileRef?
        try check(ExtAudioFileCreateWithURL(tmp as CFURL, kAudioFileFLACType, &asbd, nil,
                                            AudioFileFlags.eraseFile.rawValue, &output), "create \(tmp.path)")
        defer { if let o = output { ExtAudioFileDispose(o) } }   // on errors
        let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: chunk)!
        try check(ExtAudioFileSetProperty(output!, kExtAudioFileProperty_ClientDataFormat,
                                          UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
                                          input.processingFormat.streamDescription), "client format")
        while input.framePosition < input.length {
            try Task.checkCancellation()   // an import cancelled
            try input.read(into: buffer, frameCount: chunk)
            try check(ExtAudioFileWrite(output!, buffer.frameLength, buffer.audioBufferList), "write")
            progress(buffer.frameLength)
        }
        let o = output!
        output = nil
        try check(ExtAudioFileDispose(o), "close")
        _ = try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tmp, to: destination)
    }

    /// Whether two audio files hold exactly the same samples.
    /// `progress` gets the number of frames in each chunk as it's compared.
    public static func samplesEqual(_ a: URL, _ b: URL,
                                    progress: (AVAudioFrameCount) -> Void = { _ in }) throws -> Bool {
        let fa = try AVAudioFile(forReading: a, commonFormat: .pcmFormatFloat32, interleaved: false)
        let fb = try AVAudioFile(forReading: b, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard fa.length == fb.length, fa.processingFormat.channelCount == fb.processingFormat.channelCount
        else { return false }
        let ba = AVAudioPCMBuffer(pcmFormat: fa.processingFormat, frameCapacity: chunk)!
        let bb = AVAudioPCMBuffer(pcmFormat: fb.processingFormat, frameCapacity: chunk)!
        while fa.framePosition < fa.length {
            try Task.checkCancellation()
            try fa.read(into: ba, frameCount: chunk)
            try fb.read(into: bb, frameCount: chunk)
            guard ba.frameLength == bb.frameLength else { return false }
            for c in 0..<Int(ba.format.channelCount) {
                if memcmp(ba.floatChannelData![c], bb.floatChannelData![c],
                          Int(ba.frameLength) * MemoryLayout<Float>.size) != 0 { return false }
            }
            progress(ba.frameLength)
        }
        return true
    }
}
