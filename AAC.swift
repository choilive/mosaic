import AVFoundation

final class AAC {
  let input: AVAudioFormat
  let output: AVAudioFormat
  let encoder: AVAudioConverter
  init?() {
    guard let pcm = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2),
      let compressed = AVAudioFormat(settings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
        AVEncoderBitRateKey: 160000,
      ]),
      let conv = AVAudioConverter(from: pcm, to: compressed)
    else { return nil }
    input = pcm
    output = compressed
    encoder = conv
    encoder.bitRate = 160000
  }
  func encode(_ data: Data) -> [Data]? {
    guard data.count == 16384, let pcm = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 2048),
      let channels = pcm.floatChannelData
    else { return nil }
    pcm.frameLength = 2048
    data.withUnsafeBytes { rb in
      for i in 0..<2 { memcpy(channels[i], rb.baseAddress!.advanced(by: i * 8192), 8192) }
    }
    let dest = AVAudioCompressedBuffer(
      format: output, packetCapacity: 8,
      maximumPacketSize: max(4096, encoder.maximumOutputPacketSize))
    var supplied = false
    var err: NSError?
    let status = encoder.convert(to: dest, error: &err) { _, state in
      if supplied {
        state.pointee = .noDataNow
        return nil
      }
      supplied = true
      state.pointee = .haveData
      return pcm
    }
    if status == .error { return nil }
    var packets = [Data]()
    if let entries = dest.packetDescriptions {
      for i in 0..<Int(dest.packetCount) {
        let entry = entries[i]
        packets.append(
          Data(
            bytes: dest.data.advanced(by: Int(entry.mStartOffset)), count: Int(entry.mDataByteSize))
        )
      }
    }
    return packets
  }
}
