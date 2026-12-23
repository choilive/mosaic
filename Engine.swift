import AVFoundation
import AppKit

final class Clip {
  let source: FrameSource
  let player: AVPlayer
  let item: AVPlayerItem
  let audio = AudioRing()
  var volume: Float = 0
  var running = false
  var ended: NSObjectProtocol?
  var status: NSKeyValueObservation?
  var hasTap = false
  var retired = false
  var seeking = false
  var seekVersion = 0
  var deadline = Date().addingTimeInterval(30)
  init(token: Int, url: URL, notify: @escaping (Obj) -> Void) {
    source = FrameSource(token)
    let asset = AVURLAsset(url: url)
    item = AVPlayerItem(asset: asset)
    item.add(source.output)
    player = AVPlayer(playerItem: item)
    player.volume = 0
    player.actionAtItemEnd = .pause
    player.automaticallyWaitsToMinimizeStalling = false
    ended = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
    ) { [weak self] _ in
      guard let self = self, !self.retired, !self.seeking else { return }
      notify(["kind": "ended", "token": token])
    }
    status = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
      if item.status == .failed {
        DispatchQueue.main.async { [weak self] in
          if self?.retired == false { notify(["kind": "failed", "token": token]) }
        }
      }
    }
    Task { @MainActor [weak self] in
      guard let videos = try? await asset.loadTracks(withMediaType: .video), !videos.isEmpty else {
        if self?.retired == false { notify(["kind": "failed", "token": token]) }
        return
      }
      guard let tracks = try? await asset.loadTracks(withMediaType: .audio),
        let track = tracks.first, let self = self, !self.retired
      else { return }
      self.audioTrack = track
      self.updateSound()
    }
  }
  var audioTrack: AVAssetTrack?
  var sendSound = false
  func updateSound() {
    audio.set(running ? volume : 0, sendSound)
    if sendSound && volume > 0 && !hasTap, let track = audioTrack, let tap = audio.makeTap() {
      let param = AVMutableAudioMixInputParameters(track: track)
      param.audioTapProcessor = tap
      let mix = AVMutableAudioMix()
      mix.inputParameters = [param]
      item.audioMix = mix
      hasTap = true
    } else if !sendSound && hasTap {
      item.audioMix = nil
      hasTap = false
    }
    player.volume = sendSound && hasTap && volume > 0 ? 1 : volume
  }
  func apply(play: Bool, gain: Float, cast: Bool) {
    let changed = running != play
    running = play
    volume = gain
    sendSound = cast
    updateSound()
    if changed { if play { player.play() } else { player.pause() } }
  }
  func seek(_ seconds: Double) {
    seekVersion += 1
    let version = seekVersion
    seeking = true
    let tolerance = CMTime(seconds: 0.08, preferredTimescale: 600)
    player.seek(
      to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: tolerance,
      toleranceAfter: tolerance
    ) { [weak self] _ in
      DispatchQueue.main.async { [weak self] in
        guard let self = self, self.seekVersion == version, !self.retired else { return }
        self.seeking = false
        if self.running { self.player.play() }
      }
    }
  }
  func retire() {
    retired = true
    status = nil
    if let ended = ended { NotificationCenter.default.removeObserver(ended) }
    audio.set(0, false)
    player.pause()
    player.replaceCurrentItem(with: nil)
  }
}
final class Engine {
  let renderer: Renderer
  let notify: (Obj) -> Void
  var clips = [Int: Clip]()
  var files = [Int: URL]()
  var layout = Layout()
  var timer: Timer?
  var generation = 0
  var castingAudio = false
  var streamID: String?
  weak var host: NSView?
  init(_ renderer: Renderer, _ host: NSView, _ notify: @escaping (Obj) -> Void) {
    self.renderer = renderer
    self.host = host
    self.notify = notify
    timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
      self?.progress()
    }
  }
  func progress() {
    var items = [[Double]]()
    for (token, clip) in clips {
      if clip.item.status == .unknown && clip.deadline < Date() {
        clip.deadline = .distantFuture
        notify(["kind": "failed", "token": token])
        continue
      }
      let pos = clip.player.currentTime().seconds
      let duration = clip.item.duration.seconds
      if !clip.seeking && pos.isFinite && duration.isFinite {
        items.append([Double(token), max(0, pos), duration])
      }
    }
    if !items.isEmpty { notify(["kind": "progress", "items": items]) }
  }
  func reset() {
    for clip in clips.values { clip.retire() }
    clips.removeAll()
    renderer.configure(layout, [:])
  }
  func open(_ folder: URL) {
    generation += 1
    let gen = generation
    let notify = self.notify
    DispatchQueue.global(qos: .userInitiated).async {
      let keys: Set<URLResourceKey> = [
        .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey,
      ]
      guard
        let walk = FileManager.default.enumerator(
          at: folder, includingPropertiesForKeys: Array(keys),
          options: [.skipsHiddenFiles, .skipsPackageDescendants])
      else {
        DispatchQueue.main.async {
          notify(["kind": "notice", "message": "Cannot read that folder."])
        }
        return
      }
      let types: Set<String> = [
        "mov", "mp4", "m4v", "3gp", "webm", "mkv", "ogv", "avi", "mpeg", "mpg", "mts", "ts",
      ]
      var urls = [Int: URL]()
      var items = [Obj]()
      for case let url as URL in walk {
        guard types.contains(url.pathExtension.lowercased()),
          let data = try? url.resourceValues(forKeys: keys), data.isRegularFile == true,
          data.isSymbolicLink != true
        else { continue }
        let id = items.count
        urls[id] = url
        items.append([
          "name": url.lastPathComponent, "id": id,
          "webkitRelativePath": String(url.path.dropFirst(folder.path.count)),
          "lastModified": (data.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000,
          "size": data.fileSize ?? 0, "type": "video/local",
        ])
      }
      let catalog = urls
      let rows = items
      DispatchQueue.main.async {
        guard self.generation == gen else { return }
        if rows.isEmpty {
          notify(["kind": "notice", "message": "No video files found."])
          return
        }
        self.files = catalog
        notify(["kind": "folder", "files": rows])
      }
    }
  }
  func handle(_ action: String, _ b: Obj) {
    let token = b["token"] as? Int ?? -1
    switch action {
    case "mount":
      guard let id = b["file"] as? Int, let url = files[id], token > 0 else { return }
      clips[token] = Clip(token: token, url: url, notify: notify)
    case "release": clips.removeValue(forKey: token)?.retire()
    case "seek":
      if let seconds = b["seconds"] as? Double, seconds.isFinite {
        clips[token]?.seek(max(0, seconds))
      }
    case "state":
      for state in b["tiles"] as? [Obj] ?? [] {
        guard let token = state["token"] as? Int, let c = clips[token] else { continue }
        c.apply(
          play: state["play"] as? Bool ?? false,
          gain: (state["gain"] as? NSNumber)?.floatValue ?? 0, cast: castingAudio)
      }
      syncInputs()
    case "layout":
      guard let host = host, let width = b["w"] as? Double, let height = b["h"] as? Double,
        width > 0, height > 0
      else { return }
      let x = b["x"] as? Double ?? 0
      let y = b["y"] as? Double ?? 0
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      renderer.layer.frame = CGRect(
        x: x, y: host.bounds.height - y - height, width: width, height: height)
      CATransaction.commit()
      let scale = min(host.window?.backingScaleFactor ?? 1, 2560 / width, 1600 / height)
      layout.width = max(2, Int(width * scale) / 2 * 2)
      layout.height = max(2, Int(height * scale) / 2 * 2)
      layout.columns = max(1, b["cols"] as? Int ?? 1)
      layout.rows = max(1, b["rows"] as? Int ?? 1)
      layout.fill = b["fill"] as? Bool ?? false
      layout.cells = b["tokens"] as? [Int] ?? []
      renderer.configure(layout, clips.mapValues { $0.source })
    default: break
    }
  }
  func syncInputs() {
    guard castingAudio else { return }
    let rings = clips.values.filter { $0.volume > 0 && $0.running }.map { $0.audio }
    renderer.queue.async { [weak renderer] in
      if let b = renderer?.broadcast { b.mux.async { b.inputs = rings } }
    }
  }
  func stop() {
    streamID = nil
    castingAudio = false
    for c in clips.values {
      c.sendSound = false
      c.updateSound()
    }
    renderer.queue.async { [renderer] in
      renderer.broadcast = nil
      renderer.dirty = true
    }
  }
  func connect(
    _ id: String, _ height: Int, send: @escaping (Data, Double) -> Void,
    fail: @escaping (String) -> Void
  ) {
    streamID = id
    renderer.queue.async { [weak self] in
      guard let self = self else { return }
      guard let b = Broadcast(height: height, send: send, fail: fail) else {
        fail("Hardware H.264 encoder unavailable. Try a lower resolution.")
        return
      }
      self.renderer.broadcast = b
      DispatchQueue.main.async {
        guard self.streamID == id else { return }
        self.castingAudio = b.audio != nil
        if !self.castingAudio { self.notify(["kind": "localAudio", "id": id]) }
        for c in self.clips.values {
          c.sendSound = self.castingAudio
          c.updateSound()
        }
        self.syncInputs()
      }
    }
  }
}
