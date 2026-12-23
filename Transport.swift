import AVFoundation
import Foundation
import VideoToolbox

// 90 kHz clock, progressive AVC without B-frames and optional 48 kHz AAC-LC.
struct Packet {
  let time: Int
  let bytes: Data
  let key: Bool
  let audio: Bool
}
private func byte(_ x: Int) -> UInt8 { UInt8(truncatingIfNeeded: x) }
private func table(_ fields: [UInt8]) -> Data {
  var crc = UInt32.max
  for b in fields {
    crc ^= UInt32(b) << 24
    for _ in 0..<8 { crc = (crc << 1) ^ ((crc >> 31) == 1 ? 0x04c1_1db7 : 0) }
  }
  var d = Data([0] + fields)
  withUnsafeBytes(of: crc.bigEndian) { d.append(contentsOf: $0) }
  return d
}
final class Transport {
  private var counter = [Int: UInt8]()
  private var result = Data()
  private func write(_ pid: Int, _ payload: Data, _ clock: Int? = nil, _ key: Bool = false) {
    var at = 0
    var seq = counter[pid] ?? 0
    let count = payload.count
    let total = (count + (clock == nil ? 0 : 8) + 183) / 184
    let offset = result.count
    result.append(Data(repeating: 255, count: total * 188))
    result.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
      payload.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
        var pos = offset
        while at < count {
          let p = dst.baseAddress!.advanced(by: pos).assumingMemoryBound(to: UInt8.self)
          let pcr = at == 0 && clock != nil
          let n = min(count - at, pcr ? 176 : 184)
          let extra = 184 - n
          p[0] = 71
          p[1] = (at == 0 ? 64 : 0) | byte(pid >> 8)
          p[2] = byte(pid)
          p[3] = (extra > 0 ? 48 : 16) | seq
          seq = (seq + 1) & 15
          if extra > 0 { p[4] = byte(extra - 1) }
          if extra > 1 { p[5] = pcr ? (key ? 80 : 16) : 0 }
          if pcr, let t = clock {
            p[6] = byte(t >> 25)
            p[7] = byte(t >> 17)
            p[8] = byte(t >> 9)
            p[9] = byte(t >> 1)
            p[10] = byte(t << 7) | 126
            p[11] = 0
          }
          memcpy(p.advanced(by: 188 - n), src.baseAddress!.advanced(by: at), n)
          at += n
          pos += 188
        }
      }
    }
    counter[pid] = seq
  }
  func segment(_ packets: [Packet], audio: Bool) -> Data {
    result = Data()
    result.reserveCapacity(packets.reduce(4096) { $0 + $1.bytes.count + 376 } * 11 / 10)
    write(0, table([0, 176, 13, 0, 1, 193, 0, 0, 0, 1, 240, 0]))
    var pmt: [UInt8] = [
      2, 176, audio ? 23 : 18, 0, 1, 193, 0, 0, 225, 0, 240, 0, 27, 225, 0, 240, 0,
    ]
    if audio { pmt += [15, 225, 1, 240, 0] }
    write(4096, table(pmt))
    for packet in packets {
      let t = packet.time + 90000
      let n = packet.bytes.count + 7
      let len = packet.audio ? n + 8 : 0
      var pes = Data([0, 0, 1, packet.audio ? 192 : 224, byte(len >> 8), byte(len), 132, 128, 5])
      pes.append(contentsOf: [
        33 | (byte(t >> 29) & 14), byte(t >> 22), byte(t >> 14) | 1, byte(t >> 7), byte(t << 1) | 1,
      ])
      if packet.audio {
        pes.append(contentsOf: [
          255, 241, 76, 128 | byte(n >> 11), byte(n >> 3), byte(n << 5) | 31, 252,
        ])
      } else {
        pes.append(contentsOf: [0, 0, 0, 1, 9, 240])
      }
      pes += packet.bytes
      write(packet.audio ? 257 : 256, pes, packet.audio ? nil : t - 9000, packet.key)
    }
    return result
  }
}
func avcPacket(_ sample: CMSampleBuffer) -> Packet? {
  guard let format = sample.formatDescription, let block = sample.dataBuffer else { return nil }
  let flags =
    CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String: Any]]
  let key = flags?.first?[kCMSampleAttachmentKey_NotSync as String] as? Bool != true
  var bytes = Data()
  var length: Int32 = 4
  var count = 0
  let prefix: [UInt8] = [0, 0, 0, 1]
  if key {
    guard
      CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
        format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
        parameterSetCountOut: &count, nalUnitHeaderLengthOut: &length) == 0
    else { return nil }
    for i in 0..<count {
      var ptr: UnsafePointer<UInt8>?
      var size = 0
      guard
        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
          format, parameterSetIndex: i, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size,
          parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == 0, let ptr = ptr
      else { return nil }
      bytes.append(contentsOf: prefix)
      bytes.append(ptr, count: size)
    }
  }
  let size = CMBlockBufferGetDataLength(block)
  guard length == 4, size >= 4 else { return nil }
  let start = bytes.count
  bytes.count += size
  let valid = bytes.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) -> Bool in
    guard
      CMBlockBufferCopyDataBytes(
        block, atOffset: 0, dataLength: size, destination: p.baseAddress!.advanced(by: start)) == 0
    else { return false }
    var off = start
    while off + 4 <= p.count {
      let n = Int(UInt32(bigEndian: p.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
      if n == 0 || off + n + 4 > p.count { return false }
      p[off] = 0
      p[off + 1] = 0
      p[off + 2] = 0
      p[off + 3] = 1
      off += n + 4
    }
    return off == p.count
  }
  guard valid else { return nil }
  return Packet(
    time: Int(sample.presentationTimeStamp.convertScale(90000, method: .default).value),
    bytes: bytes, key: key, audio: false)
}
