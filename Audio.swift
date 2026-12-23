import AVFoundation
import MediaToolbox

// One bounded stereo ring per audible player. Never wait on the render thread.
final class AudioRing {
  let lock = NSLock()
  var samples = [Float](repeating: 0, count: 32768)
  var head = 0, tail = 0
  var sampleRate = 48000.0
  var isFloat = false
  var phase = 0.0
  var gain: Float = 0
  var casting = false
  func set(_ volume: Float, _ active: Bool) {
    lock.lock()
    defer { lock.unlock() }
    if !active || gain == 0 || volume == 0 { tail = head }
    gain = volume
    casting = active
  }
  func process(_ buffers: UnsafeMutablePointer<AudioBufferList>, _ frames: Int) {
    guard lock.try() else {
      for b in UnsafeMutableAudioBufferListPointer(buffers) {
        if let ptr = b.mData { memset(ptr, 0, Int(b.mDataByteSize)) }
      }
      return
    }
    defer { lock.unlock() }
    guard casting, frames > 0 else { return }
    let list = UnsafeMutableAudioBufferListPointer(buffers)
    guard let left = list.first, let l = left.mData?.assumingMemoryBound(to: Float.self) else {
      return
    }
    let right = list.count > 1 ? list[1] : left
    guard let r = right.mData?.assumingMemoryBound(to: Float.self) else { return }
    let stride = Int(left.mNumberChannels)
    let rs = Int(right.mNumberChannels)
    let delta = (list.count == 1 && stride > 1) ? 1 : 0
    if isFloat && gain > 0 && sampleRate > 0 && stride > 0 && rs > 0 {
      while phase < Double(frames) {
        let i = Int(phase)
        samples[(2 * head) & 32767] = l[i * stride] * gain
        samples[(2 * head + 1) & 32767] = r[i * rs + delta] * gain
        head += 1
        phase += sampleRate / 48000
      }
      phase -= Double(frames)
      tail = max(tail, head - 12288)
    }
    for b in list { if let ptr = b.mData { memset(ptr, 0, Int(b.mDataByteSize)) } }
  }
  func mix(_ into: inout [Float]) {
    lock.lock()
    defer { lock.unlock() }
    for i in 0..<min(2048, head - tail) {
      into[i] += samples[(2 * tail) & 32767]
      into[i + 2048] += samples[(2 * tail + 1) & 32767]
      tail += 1
    }
  }
  func makeTap() -> MTAudioProcessingTap? {
    let ref = Unmanaged.passRetained(self)
    var cb = MTAudioProcessingTapCallbacks(
      version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: ref.toOpaque(),
      init: { _, info, storage in storage.pointee = info },
      finalize: { tap in
        Unmanaged<AudioRing>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
      },
      prepare: { tap, _, desc in
        let ring = Unmanaged<AudioRing>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
          .takeUnretainedValue()
        ring.sampleRate = desc.pointee.mSampleRate
        ring.isFloat =
          (desc.pointee.mFormatFlags & kAudioFormatFlagIsFloat) != 0
          && desc.pointee.mBitsPerChannel == 32
      }, unprepare: nil,
      process: { tap, n, _, abl, out, flags in
        guard MTAudioProcessingTapGetSourceAudio(tap, n, abl, flags, nil, out) == 0 else {
          out.pointee = 0
          return
        }
        Unmanaged<AudioRing>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
          .process(abl, out.pointee)
      })
    var tap: MTAudioProcessingTap?
    guard
      MTAudioProcessingTapCreate(
        kCFAllocatorDefault, &cb, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == 0
    else {
      ref.release()
      return nil
    }
    return tap
  }
}
