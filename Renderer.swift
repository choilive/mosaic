import AVFoundation
import CoreImage
import Metal
import QuartzCore

final class FrameSource {
  let token: Int
  let output: AVPlayerItemVideoOutput
  var last: CVPixelBuffer?
  init(_ token: Int) {
    self.token = token
    output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
      kCVPixelBufferMetalCompatibilityKey as String: true,
      kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
    ])
    output.suppressesPlayerRendering = true
  }
  func read(_ now: Double) -> Bool {
    let time = output.itemTime(forHostTime: now)
    guard time.isNumeric, output.hasNewPixelBuffer(forItemTime: time),
      let p = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil)
    else { return false }
    last = p
    return true
  }
}
struct Layout {
  var width = 1280, height = 720
  var columns = 4, rows = 2
  var fill = false
  var cells = [Int]()
}
final class Renderer {
  let layer = AVSampleBufferDisplayLayer()
  let queue = DispatchQueue(label: "Mosaic.metal", qos: .userInteractive)
  let context: CIContext
  let color = CGColorSpace(name: CGColorSpace.sRGB)!
  var timer: DispatchSourceTimer?
  var sources = [Int: FrameSource]()
  var layout = Layout()
  var pool: CVPixelBufferPool?
  var format: CMVideoFormatDescription?
  var size = CGSize.zero
  var dirty = true
  var broadcast: Broadcast?
  var sessionID = ""
  var displayed = 0
  var dropped = 0
  var lastProgress = 0.0
  var report: ((Int, Int) -> Void)?
  let display: AVSampleBufferVideoRenderer
  init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
    guard let device = device else { return nil }
    context = CIContext(
      mtlDevice: device, options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
    layer.videoGravity = .resize
    display = layer.sampleBufferRenderer
    let t = DispatchSource.makeTimerSource(queue: queue)
    timer = t
    t.schedule(deadline: .now(), repeating: .nanoseconds(33_333_333), leeway: .milliseconds(1))
    t.setEventHandler { [weak self] in autoreleasepool { self?.draw() } }
    t.resume()
  }
  deinit { timer?.cancel() }
  func configure(_ layout: Layout, _ sources: [Int: FrameSource]) {
    queue.async {
      self.layout = layout
      self.sources = sources
      self.dirty = true
    }
  }
  func surface(_ w: Int, _ h: Int) -> CVPixelBuffer? {
    if size.width != CGFloat(w) || size.height != CGFloat(h) || pool == nil {
      let options: [CFString: Any] = [
        kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
        kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
        kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:],
      ]
      pool = nil
      format = nil
      guard CVPixelBufferPoolCreate(nil, nil, options as CFDictionary, &pool) == 0 else {
        return nil
      }
      size = CGSize(width: w, height: h)
    }
    guard let pool = pool else { return nil }
    var p: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
      nil, pool, [kCVPixelBufferPoolAllocationThresholdKey: 8] as CFDictionary, &p)
    return p
  }
  func draw() {
    guard !sources.isEmpty || dirty || broadcast != nil else { return }
    let now = CACurrentMediaTime()
    for src in sources.values { if src.read(now) { dirty = true } }
    guard dirty || broadcast != nil else { return }
    let w = broadcast?.width ?? layout.width
    let h = broadcast?.height ?? layout.height
    guard let buffer = surface(w, h) else {
      dropped += 1
      return
    }
    let bounds = CGRect(x: 0, y: 0, width: w, height: h)
    var wall = CIImage(color: .black).cropped(to: bounds)
    let columns = layout.columns
    let rows = layout.rows
    for (i, token) in layout.cells.enumerated() {
      guard let src = sources[token], let frame = src.last else { continue }
      let image = CIImage(cvPixelBuffer: frame)
      let x = i % columns
      let y = i / columns
      let rect = CGRect(
        x: x * w / columns, y: h - (y + 1) * h / rows,
        width: (x + 1) * w / columns - x * w / columns, height: (y + 1) * h / rows - y * h / rows)
      let sx = rect.width / image.extent.width
      let sy = rect.height / image.extent.height
      let factor = layout.fill ? max(sx, sy) : min(sx, sy)
      let transform = CGAffineTransform(
        a: factor, b: 0, c: 0, d: factor, tx: rect.midX - image.extent.midX * factor,
        ty: rect.midY - image.extent.midY * factor)
      let visible = image.transformed(by: transform).cropped(to: rect)
      wall = visible.composited(over: wall)
    }
    context.render(wall, to: buffer, bounds: bounds, colorSpace: color)
    if display.status == .failed || display.requiresFlushToResumeDecoding { display.flush() }
    if display.isReadyForMoreMediaData {
      if format == nil {
        CMVideoFormatDescriptionCreateForImageBuffer(
          allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
      }
      var timing = CMSampleTimingInfo(
        duration: CMTime(value: 1, timescale: 30),
        presentationTimeStamp: CMTime(seconds: now, preferredTimescale: 90000),
        decodeTimeStamp: .invalid)
      var sample: CMSampleBuffer?
      if let format = format,
        CMSampleBufferCreateReadyWithImageBuffer(
          allocator: nil, imageBuffer: buffer, formatDescription: format, sampleTiming: &timing,
          sampleBufferOut: &sample) == 0, let sample = sample
      {
        if let array = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
          let d = unsafeBitCast(CFArrayGetValueAtIndex(array, 0), to: CFMutableDictionary.self)
          CFDictionarySetValue(
            d, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
            Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        display.enqueue(sample)
        displayed += 1
        dirty = false
      }
    } else {
      dropped += 1
    }
    broadcast?.encode(buffer, at: now)
    if now - lastProgress >= 1 {
      report?(displayed, dropped)
      lastProgress = now
    }
  }
}
