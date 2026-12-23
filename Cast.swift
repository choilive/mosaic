import Foundation
import Network
import Security

typealias Obj = [String: Any]
func number(_ n: Int) -> Data {
  var v = n
  var out = Data()
  repeat {
    let b = UInt8(v & 127)
    v >>= 7
    out.append(v == 0 ? b : b | 128)
  } while v > 0
  return out
}
struct Envelope {
  let source: String, destination: String, namespace: String
  let payload: Obj
  func wire() -> Data {
    var body = Data([8, 0])
    for (tag, val) in [(18, source), (26, destination), (34, namespace)] {
      let data = Data(val.utf8)
      body.append(UInt8(tag))
      body += number(data.count)
      body += data
    }
    let json = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
    body += Data([40, 0, 50])
    body += number(json.count)
    body += json
    var size = UInt32(body.count).bigEndian
    return withUnsafeBytes(of: &size) { Data($0) } + body
  }
  init(_ src: String, _ dst: String, _ ns: String, _ msg: Obj) {
    source = src
    destination = dst
    namespace = ns
    payload = msg
  }
  init?(_ raw: Data) {
    let b = [UInt8](raw)
    var i = 0
    var fields = [Int: Data]()
    func read() -> Int? {
      var n = 0
      for shift in stride(from: 0, through: 28, by: 7) {
        guard i < b.count else { return nil }
        let x = b[i]
        i += 1
        n |= Int(x & 127) << shift
        if x < 128 { return n }
      }
      return nil
    }
    while i < b.count {
      guard let tag = read(), let n = read() else { return nil }
      if tag & 7 == 0 { continue }
      guard tag & 7 == 2, n <= b.count - i else { return nil }
      fields[tag >> 3] = Data(b[i..<i + n])
      i += n
    }
    func str(_ key: Int) -> String { String(decoding: fields[key] ?? Data(), as: UTF8.self) }
    guard let json = fields[6], let msg = try? JSONSerialization.jsonObject(with: json) as? Obj
    else { return nil }
    self.init(str(2), str(3), str(4), msg)
  }
}
let receiverNS = "urn:x-cast:com.google.cast.receiver"
let mediaNS = "urn:x-cast:com.google.cast.media"
let heartbeatNS = "urn:x-cast:com.google.cast.tp.heartbeat"
let connectionNS = "urn:x-cast:com.google.cast.tp.connection"
let defaultApp = "CC1AD845"
struct Segment { let n: Int, duration: Double, bytes: Data }
struct Playlist {
  var parts = [Segment]()
  var index = 0
  mutating func append(_ data: Data, _ seconds: Double) {
    parts.append(Segment(n: index, duration: seconds, bytes: data))
    index += 1
    if parts.count > 12 { parts.removeFirst() }
  }
  var text: String {
    let items = parts.suffix(8)
    let target = max(2, Int(ceil(items.map { $0.duration }.max() ?? 1)))
    return
      ([
        "#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-INDEPENDENT-SEGMENTS",
        "#EXT-X-TARGETDURATION:\(target)", "#EXT-X-MEDIA-SEQUENCE:\(items.first?.n ?? 0)",
      ]
      + items.map {
        "#EXTINF:" + String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), $0.duration)
          + ",\n\($0.n).ts"
      }).joined(separator: "\n") + "\n"
  }
}
final class CastSession {
  let id: String
  let notify: (Obj) -> Void
  let token = UUID().uuidString, sender = "sender-" + UUID().uuidString
  let connection: NWConnection
  var server: NWListener?, timer: Timer?, power: NSObjectProtocol?
  var list = Playlist(), target = "", session = "", url = "", remote = ""
  var nextID = 1, launchID = 0, loadID = 0, seconds = 0, stale = 0
  var closed = false, playing = false, loaded = false
  init(id: String, host: String, port: UInt16, notify: @escaping (Obj) -> Void) {
    self.id = id
    self.notify = notify
    let tls = NWProtocolTLS.Options()
    // Cast receivers use device-specific self-signed certificates on the local link.
    sec_protocol_options_set_verify_block(
      tls.securityProtocolOptions, { _, _, complete in complete(true) }, .main)
    let params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    connection = NWConnection(
      host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: params)
  }
  func event(_ kind: String, _ message: String) {
    notify(["id": id, "kind": kind, "message": message])
  }
  func fail(_ message: String) {
    guard !closed else { return }
    event("error", message)
    stop()
  }
  func start() {
    power = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiated, .idleSystemSleepDisabled], reason: "Streaming Mosaic to TV")
    connection.stateUpdateHandler = { [weak self] state in
      guard let s = self, !s.closed else { return }
      switch state {
      case .ready:
        s.openServer()
        s.readHeader()
        s.send(connectionNS, ["type": "CONNECT", "origin": Obj()])
        s.launchID = s.request(receiverNS, ["type": "LAUNCH", "appId": defaultApp])
      case .failed(let e): s.fail("Cast connection failed: " + e.localizedDescription)
      default: break
      }
    }
    connection.start(queue: .main)
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      guard let s = self else { return }
      s.seconds += 1
      s.stale += 1
      if !s.playing && s.seconds > 38 {
        s.fail(
          "TV did not start playback. Check Local Network access, firewall and TV format support.")
        return
      }
      if s.stale > 22 {
        s.fail("Lost contact with the TV.")
        return
      }
      if s.seconds % 5 == 0 {
        s.send(heartbeatNS, ["type": "PING"])
        if s.loaded {
          _ = s.request(mediaNS, ["type": "GET_STATUS"], s.target)
        } else if s.launchID > 0 {
          _ = s.request(receiverNS, ["type": "GET_STATUS"])
        }
      }
    }
  }
  func stop() {
    guard !closed else { return }
    closed = true
    if !session.isEmpty && loaded {
      _ = request(receiverNS, ["type": "STOP", "sessionId": session])
    }
    let c = connection
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { c.cancel() }
    timer?.invalidate()
    server?.cancel()
    list = Playlist()
    if let p = power {
      ProcessInfo.processInfo.endActivity(p)
      power = nil
    }
  }
  func send(_ ns: String, _ msg: Obj, _ dst: String = "receiver-0") {
    connection.send(
      content: Envelope(sender, dst, ns, msg).wire(), completion: .contentProcessed { _ in })
  }
  func request(_ ns: String, _ msg: Obj, _ dst: String = "receiver-0") -> Int {
    let n = nextID
    nextID += 1
    var body = msg
    body["requestId"] = n
    send(ns, body, dst)
    return n
  }
  func readHeader() {
    connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] d, _, _, _ in
      guard let s = self, !s.closed else { return }
      guard let d = d, d.count == 4 else {
        s.fail("TV disconnected.")
        return
      }
      let n = d.reduce(0) { $0 * 256 + Int($1) }
      guard n > 0, n < 1_048_576 else {
        s.fail("Invalid Cast response.")
        return
      }
      s.connection.receive(minimumIncompleteLength: n, maximumLength: n) {
        [weak self] data, _, _, _ in
        guard let s = self, !s.closed else { return }
        guard let data = data, data.count == n else {
          s.fail("Incomplete Cast response.")
          return
        }
        if let m = Envelope(data) {
          s.stale = 0
          s.handle(m)
        }
        if !s.closed { s.readHeader() }
      }
    }
  }
  func handle(_ m: Envelope) {
    let p = m.payload
    let type = p["type"] as? String ?? ""
    if type == "PING" {
      send(heartbeatNS, ["type": "PONG"], m.source)
      return
    }
    if ["LAUNCH_ERROR", "LOAD_FAILED", "LOAD_CANCELLED", "INVALID_PLAYER_STATE"].contains(type)
      || (type == "INVALID_REQUEST" && (p["requestId"] as? Int) == loadID)
    {
      fail("TV rejected playback. Try 720p or another receiver.")
      return
    }
    if type == "CLOSE" && (m.source == target || m.source == "receiver-0") {
      fail("Cast session closed.")
      return
    }
    if type == "RECEIVER_STATUS", let status = p["status"] as? Obj {
      let apps = status["applications"] as? [Obj] ?? []
      if let app = apps.first(where: { $0["appId"] as? String == defaultApp }),
        let dst = app["transportId"] as? String
      {
        if target.isEmpty {
          target = dst
          session = app["sessionId"] as? String ?? ""
          send(connectionNS, ["type": "CONNECT", "origin": Obj()], dst)
          event("status", "TV connected. Preparing the live stream…")
          tryLoad()
        } else if dst != target {
          session = ""
          fail("The TV switched sessions.")
        }
      } else if !target.isEmpty {
        session = ""
        fail("The TV switched apps.")
      }
    }
    if type == "MEDIA_STATUS", loaded, let status = (p["status"] as? [Obj])?.first {
      let state = status["playerState"] as? String
      if let media = status["media"] as? Obj, let src = media["contentId"] as? String, src != url {
        if playing {
          session = ""
          fail("The TV switched media.")
        }
        return
      }
      if state == "PLAYING" && !playing {
        playing = true
        event("playing", "Casting Mosaic to TV")
      }
      if state == "IDLE" && (playing || status["idleReason"] as? String == "ERROR") {
        fail("TV playback ended. Try a lower resolution.")
      }
    }
  }
  func append(_ data: Data, _ seconds: Double) {
    guard !closed, seconds > 0, seconds < 15, data.count % 188 == 0, data.first == 71 else {
      return
    }
    list.append(data, seconds)
    tryLoad()
  }
  func tryLoad() {
    guard !closed, !loaded, !url.isEmpty, !target.isEmpty, list.parts.count >= 5 else { return }
    loaded = true
    let info: Obj = [
      "contentId": url, "contentType": "application/x-mpegURL", "streamType": "LIVE",
      "hlsSegmentFormat": "ts", "hlsVideoSegmentFormat": "mpeg2_ts",
      "metadata": ["metadataType": 0, "title": "Mosaic"],
    ]
    loadID = request(
      mediaNS, ["type": "LOAD", "media": info, "autoplay": true, "sessionId": session], target)
    event("status", "Waiting for the TV to play the stream…")
  }
  func openServer() {
    guard case .hostPort(.ipv4(let ip), _)? = connection.currentPath?.localEndpoint,
      case .hostPort(.ipv4(let peer), _)? = connection.currentPath?.remoteEndpoint
    else {
      fail("Use an IPv4 local network for Cast.")
      return
    }
    remote = peer.rawValue.map(String.init).joined(separator: ".")
    let addr = ip.rawValue.map(String.init).joined(separator: ".")
    do {
      let params = NWParameters.tcp
      params.requiredLocalEndpoint = .hostPort(host: .ipv4(ip), port: .any)
      let l = try NWListener(using: params)
      server = l
      l.stateUpdateHandler = { [weak self] state in
        guard let s = self, !s.closed else { return }
        if case .ready = state, let port = s.server?.port {
          s.url = "http://\(addr):\(port.rawValue)/\(s.token)/live.m3u8"
          s.tryLoad()
        }
        if case .failed = state { s.fail("Cannot serve video on this network.") }
      }
      l.newConnectionHandler = { [weak self] c in
        guard let s = self, !s.closed, case .hostPort(.ipv4(let peer), _) = c.endpoint,
          peer.rawValue.map(String.init).joined(separator: ".") == s.remote
        else {
          c.cancel()
          return
        }
        c.start(queue: .main)
        s.receive(c, Data())
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak c] in c?.cancel() }
      }
      l.start(queue: .main)
    } catch { fail(error.localizedDescription) }
  }
  func receive(_ c: NWConnection, _ buffer: Data) {
    c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] d, _, done, _ in
      guard let s = self, !s.closed, let d = d, !d.isEmpty else {
        c.cancel()
        return
      }
      let b = buffer + d
      guard b.count < 32768 else {
        c.cancel()
        return
      }
      let header = String(decoding: b, as: UTF8.self)
      if !header.contains("\r\n\r\n") {
        if done { c.cancel() } else { s.receive(c, b) }
        return
      }
      c.send(content: s.response(header), completion: .contentProcessed { _ in c.cancel() })
    }
  }
  func response(_ header: String) -> Data {
    let words = header.prefix(while: { $0 != "\r" && $0 != "\n" }).split(separator: " ")
    var result = "404 Not Found"
    var type = "text/plain"
    var data = Data()
    if words.count >= 2, ["GET", "HEAD", "OPTIONS"].contains(words[0]) {
      let path = String(words[1].prefix(while: { $0 != "?" }))
      if path == "/\(token)/live.m3u8" {
        data = Data(list.text.utf8)
        type = "application/vnd.apple.mpegurl"
        result = "200 OK"
      } else if let item = list.parts.first(where: { path == "/\(token)/\($0.n).ts" }) {
        data = item.bytes
        type = "video/mp2t"
        result = "200 OK"
      }
      if words.first == "OPTIONS" {
        data = Data()
        result = "204 No Content"
      }
    }
    let h =
      "HTTP/1.1 \(result)\r\nContent-Type: \(type)\r\nContent-Length: \(data.count)\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: Range, Content-Type, Origin, Accept\r\nAccess-Control-Allow-Methods: GET, HEAD, OPTIONS\r\nAccess-Control-Allow-Private-Network: true\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
    return Data(h.utf8) + (words.first == "HEAD" ? Data() : data)
  }
}
