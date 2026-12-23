import AVFoundation
import QuartzCore
import VideoToolbox

// Owned by the composition queue. VideoToolbox returns compressed access units
// asynchronously. MPEG-TS packaging and audio mixing run on the serial mux queue.
final class Broadcast {
  let height: Int
  let width: Int
  let start = CACurrentMediaTime()
  let mux = DispatchQueue(label: "Mosaic.transport", qos: .userInitiated)
  let transport = Transport()
  let packetsOut: (Data, Double) -> Void
  let error: (String) -> Void
  let audio = AAC()
  var audioFrames = 0
  var inputs = [AudioRing]()
  var pending = [Packet]()
  var first: Int?
  var encoder: VTCompressionSession?
  var keyAt = 0, lastFrame = -1
  var sent = 0
  var failed = false
  // VT can discard pending callbacks on invalidation. This counter is owned
  // by the session, so shutdown never depends on an outstanding signal.
  let frameLock = NSLock()
  var inFlight = 0
  func reserve() -> Bool {
    frameLock.lock()
    defer { frameLock.unlock() }
    if inFlight >= 5 { return false }
    inFlight += 1
    return true
  }
  func completed() {
    frameLock.lock()
    inFlight -= 1
    frameLock.unlock()
  }
  init?(height: Int, send: @escaping (Data, Double) -> Void, fail: @escaping (String) -> Void) {
    self.height = height
    width = height * 16 / 9
    packetsOut = send
    error = fail
    let spec =
      [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
    var session: VTCompressionSession?
    let status = VTCompressionSessionCreate(
      allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264,
      encoderSpecification: spec, imageBufferAttributes: nil, compressedDataAllocator: nil,
      outputCallback: nil, refcon: nil, compressionSessionOut: &session)
    guard status == noErr, let s = session else { return nil }
    encoder = s
    let rate = height == 2160 ? 24_000_000 : (height == 1080 ? 10_000_000 : 5_000_000)
    let opts: [CFString: Any] = [
      kVTCompressionPropertyKey_RealTime: true,
      kVTCompressionPropertyKey_AllowFrameReordering: false,
      kVTCompressionPropertyKey_MaxKeyFrameInterval: 30,
      kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
      kVTCompressionPropertyKey_AverageBitRate: rate,
      kVTCompressionPropertyKey_ExpectedFrameRate: 30,
    ]
    guard VTSessionSetProperties(s, propertyDictionary: opts as CFDictionary) == noErr,
      VTCompressionSessionPrepareToEncodeFrames(s) == noErr
    else { return nil }
  }
  deinit { if let s = encoder { VTCompressionSessionInvalidate(s) } }
  func encode(_ pixel: CVPixelBuffer, at now: Double) {
    let index = max(0, Int(((now - start) * 30).rounded()))
    guard let s = encoder, index > lastFrame, reserve() else { return }
    let force = index >= keyAt
    let props = force ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
    let rc = VTCompressionSessionEncodeFrame(
      s, imageBuffer: pixel, presentationTimeStamp: CMTime(value: Int64(index), timescale: 30),
      duration: CMTime(value: 1, timescale: 30), frameProperties: props, infoFlagsOut: nil
    ) { [weak self] status, _, sample in
      guard let self = self else { return }
      self.completed()
      self.mux.async { [weak self] in
        guard let self = self, !self.failed else { return }
        guard status == noErr else {
          self.abort("Hardware encoder failed (\(status)).")
          return
        }
        guard let sample = sample else { return }
        guard let packet = avcPacket(sample) else {
          self.abort("Invalid video packet.")
          return
        }
        self.accept(packet)
      }
    }
    if rc != noErr {
      completed()
      mux.async { self.abort("Video encoding failed (\(rc)).") }
      return
    }
    lastFrame = index
    if force { keyAt = index + 30 }
  }
  func abort(_ message: String) {
    guard !failed else { return }
    failed = true
    error(message)
  }
  func accept(_ frame: Packet) {
    if first == nil {
      guard frame.key else { return }
      first = frame.time
      audioFrames = frame.time * 48000 / 90000
    }
    if let audio = audio {
      while audioFrames * 90000 / 48000 <= frame.time {
        var mix = [Float](repeating: 0, count: 4096)
        for input in inputs { input.mix(&mix) }
        for i in mix.indices { mix[i] = min(1, max(-1, mix[i])) }
        guard let chunks = audio.encode(mix.withUnsafeBytes { Data($0) }) else {
          abort("AAC encoding failed. Stop and reconnect.")
          return
        }
        for data in chunks {
          pending.append(
            Packet(time: audioFrames * 90000 / 48000, bytes: data, key: false, audio: true))
          audioFrames += 1024
        }
        if chunks.isEmpty { break }
      }
    }
    if let t = first, frame.key, frame.time > t {
      let batch = pending.filter { $0.time < frame.time }.sorted {
        $0.time == $1.time ? (!$0.audio && $1.audio) : $0.time < $1.time
      }
      pending.removeAll { $0.time < frame.time }
      packetsOut(transport.segment(batch, audio: audio != nil), Double(frame.time - t) / 90000)
      sent += 1
      first = frame.time
    }
    if let t = first, frame.time - t > 450000 {
      abort("No keyframe received from encoder.")
      return
    }
    pending.append(frame)
  }
}
