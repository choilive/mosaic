import AVFoundation
import Foundation

if let a = AAC() {
  var result = Data()
  var raw = [[String]]()
  for j in 0..<100 {
    let samples = (0..<2048).map { Float(sin(Double($0 + j * 2048) * 0.06) * 0.1) }
    let pcm = (samples + samples).withUnsafeBytes { Data($0) }
    let list = a.encode(pcm)!
    raw.append(list.map { $0.base64EncodedString() })
    for packet in list {
      let n = packet.count + 7
      result += Data([
        255, 241, 76, 128 | UInt8(n >> 11), UInt8(truncatingIfNeeded: n >> 3),
        UInt8(truncatingIfNeeded: n << 5) | 31, 252,
      ])
      result += packet
    }
  }
  print("AAC bytes", result.count)
  try! result.write(to: URL(fileURLWithPath: "out.aac"))
  try! JSONSerialization.data(withJSONObject: raw).write(to: URL(fileURLWithPath: "out.json"))
} else {
  print("No AudioToolbox AAC encoder available in runner")
}
let msg = Envelope("x", "y", mediaNS, ["type": "LOAD", "foo": String(repeating: "abc", count: 80)])
let encoded = msg.wire()
let decoded = Envelope(Data(encoded.dropFirst(4)))!
precondition(
  decoded.payload["type"] as? String == "LOAD" && decoded.namespace == mediaNS
    && decoded.source == "x")
var p = Playlist()
for i in 0..<30 { p.append(Data([UInt8(i)]), 1) }
precondition(p.parts.count == 12 && p.text.contains("SEQUENCE:22"))
print("PASS Cast framing + playlist")
let client = CastSession(id: "test", host: "127.0.0.1", port: 8009, notify: { _ in })
client.list = p
func http(_ path: String) -> String {
  String(decoding: client.response("GET /" + path + " HTTP/1.1\r\n\r\n"), as: UTF8.self)
}
precondition(http(client.token + "/live.m3u8").contains("SEQUENCE:22"))
precondition(http(client.token + "/29.ts").contains("200 OK"))
precondition(http("bad/29.ts").contains("404 Not Found"))
precondition(http(client.token + "/1.ts").contains("404 Not Found"))
print("PASS HTTP manifest, segment, token and expired media")

let ring = AudioRing()
ring.set(0.5, true)
ring.isFloat = true
var pcm = [Float](repeating: 0.5, count: 4096)
pcm.withUnsafeMutableBytes { storage in
  var buffers = AudioBufferList(
    mNumberBuffers: 1,
    mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 16384, mData: storage.baseAddress))
  ring.process(&buffers, 2048)
}
var stereo = [Float](repeating: 0, count: 4096)
ring.mix(&stereo)
precondition(stereo.allSatisfy { $0 == 0.25 } && pcm.allSatisfy { $0 == 0 })
print("PASS stereo volume and local silence while casting")

precondition(Engine.streamURL("file:///private/movie.m3u8") == nil)
precondition(Engine.streamURL("javascript:alert(1)") == nil)
precondition(Engine.streamURL("https://user:secret@video.example/list.m3u8") == nil)
let playlistURL = "https://video.example/live.m3u8?signature=a%2Bb&expires=123"
precondition(Engine.streamURL(playlistURL)?.absoluteString == playlistURL)
print("PASS stream URL validation and signed query preservation")
