import AppKit
import Network
import WebKit

final class Application: NSObject, NSWindowDelegate, NSApplicationDelegate, WKUIDelegate,
  WKNavigationDelegate, WKScriptMessageHandler, NetServiceBrowserDelegate, NetServiceDelegate
{
  var window: NSWindow!
  var web: WKWebView!
  var browser: NetServiceBrowser?
  var services = [String: NetService]()
  var devices = [String: (String, UInt16, String)]()
  var cast: CastSession?
  var engine: Engine!
  func applicationDidFinishLaunching(_ notification: Notification) {
    let menu = NSMenu()
    let main = NSMenuItem()
    menu.addItem(main)
    let sub = NSMenu()
    main.submenu = sub
    sub.addItem(
      withTitle: "About Mosaic", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
      keyEquivalent: "")
    sub.addItem(.separator())
    sub.addItem(
      withTitle: "Hide Mosaic", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    sub.addItem(
      withTitle: "Quit Mosaic", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    let edit = NSMenuItem()
    menu.addItem(edit)
    let em = NSMenu(title: "Edit")
    edit.submenu = em
    for (name, selector, key) in [
      ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"),
      ("Select All", "selectAll:", "a"),
    ] {
      em.addItem(withTitle: name, action: NSSelectorFromString(selector), keyEquivalent: key)
    }
    let win = NSMenuItem()
    menu.addItem(win)
    let wm = NSMenu(title: "Window")
    win.submenu = wm
    wm.addItem(
      withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    wm.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    NSApp.mainMenu = menu
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.mediaTypesRequiringUserActionForPlayback = []
    config.preferences.isElementFullscreenEnabled = true
    config.userContentController.add(self, name: "mosaic")
    web = WKWebView(frame: .zero, configuration: config)
    web.uiDelegate = self
    web.navigationDelegate = self
    let size = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1360, height: 850)
    window = NSWindow(
      contentRect: NSRect(
        x: 0, y: 0, width: min(1420, size.width * 0.92), height: min(910, size.height * 0.9)),
      styleMask: [.titled, .resizable, .closable, .miniaturizable], backing: .buffered, defer: false
    )
    window.title = "Mosaic"
    window.minSize = NSSize(width: 720, height: 490)
    window.appearance = NSAppearance(named: .darkAqua)
    window.delegate = self
    let host = NSView(frame: window.contentView!.bounds)
    host.wantsLayer = true
    host.layer?.backgroundColor = NSColor.black.cgColor
    window.contentView = host
    guard let renderer = Renderer() else {
      let alert = NSAlert()
      alert.messageText = "Mosaic needs a Metal device."
      alert.runModal()
      NSApp.terminate(nil)
      return
    }
    host.layer?.addSublayer(renderer.layer)
    web.setValue(false, forKey: "drawsBackground")
    web.underPageBackgroundColor = .clear
    web.frame = host.bounds
    web.autoresizingMask = [.width, .height]
    host.addSubview(web)
    engine = Engine(renderer, host) { [weak self] message in self?.event(message) }
    window.makeFirstResponder(web)
    window.isReleasedWhenClosed = false
    window.center()
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    let url = Bundle.main.url(forResource: "Wall", withExtension: "html")!
    // Supply a stable app origin for embedded players without serving local files.
    guard let html = try? String(contentsOf: url, encoding: .utf8) else { return }
    web.loadHTMLString(html, baseURL: URL(string: "https://local.mosaic.videowall/"))

  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  func applicationWillTerminate(_ n: Notification) {
    cast?.stop()
    browser?.stop()
    engine.reset()
  }
  func webView(
    _ view: WKWebView, decidePolicyFor action: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    guard let target = action.targetFrame, let url = action.request.url else {
      decisionHandler(.cancel)
      return
    }
    let local =
      url.absoluteString == "about:blank" || url.absoluteString == "https://local.mosaic.videowall/"
    let player =
      !target.isMainFrame && url.scheme == "https"
      && ["player.twitch.tv", "player.kick.com", "www.youtube.com"].contains(url.host ?? "")
    decisionHandler(local || player ? .allow : .cancel)
  }
  func windowDidEnterFullScreen(_ notification: Notification) {
    event(["kind": "full", "active": true])
  }
  func windowDidExitFullScreen(_ notification: Notification) {
    event(["kind": "full", "active": false])
  }
  func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
    cast?.stop()
    cast = nil
    engine.stop()
    engine.reset()
    if let url = Bundle.main.url(forResource: "Wall", withExtension: "html"),
      let html = try? String(contentsOf: url, encoding: .utf8)
    {
      view.loadHTMLString(html, baseURL: URL(string: "https://local.mosaic.videowall/"))
    }
  }

  func event(_ message: Obj) {
    guard let json = try? JSONSerialization.data(withJSONObject: message) else { return }
    web.evaluateJavaScript("nativeEvent(" + String(decoding: json, as: UTF8.self) + ")")
  }
  func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
    guard message.frameInfo.isMainFrame, let body = message.body as? Obj,
      let action = body["action"] as? String
    else { return }
    let id = body["id"] as? String ?? ""
    switch action {
    case "folder":
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.allowsMultipleSelection = false
      panel.prompt = "Open folder"
      panel.beginSheetModal(for: window) { [weak self] result in
        if result == .OK, let url = panel.url { self?.engine.open(url) }
      }
    case "full":
      if window.styleMask.contains(.fullScreen) != (body["full"] as? Bool ?? false) {
        window.toggleFullScreen(nil)
      }
    case "discover":
      browser?.stop()
      services.removeAll()
      devices.removeAll()
      let b = NetServiceBrowser()
      browser = b
      b.delegate = self
      publish()
      b.searchForServices(ofType: "_googlecast._tcp.", inDomain: "local.")
    case "endDiscovery":
      browser?.stop()
      browser = nil
    case "connect":
      guard let key = body["device"] as? String, let device = devices[key] else {
        event([
          "kind": "error", "id": id, "message": "Device unavailable. Reopen Cast to scan again.",
        ])
        return
      }
      cast?.stop()
      engine.stop()
      let height = body["height"] as? Int ?? 1080
      guard [720, 1080, 2160].contains(height) else { return }
      let client = CastSession(id: id, host: device.0, port: device.1) { [weak self] msg in
        guard let self = self, self.cast?.id == id else { return }
        if msg["kind"] as? String == "error" {
          self.engine.stop()
          self.cast = nil
        }
        self.event(msg)
      }
      cast = client
      client.start()
      engine.connect(
        id, height,
        send: { [weak client] data, seconds in
          DispatchQueue.main.async { client?.append(data, seconds) }
        }, fail: { [weak client] message in DispatchQueue.main.async { client?.fail(message) } })
    case "stop":
      cast?.stop()
      cast = nil
      engine.stop()
    default: engine.handle(action, body)
    }
  }
  func publish() {
    let items = devices.map { ["id": $0.key, "name": $0.value.2] }.sorted {
      ($0["name"] ?? "") < ($1["name"] ?? "")
    }
    event(["kind": "devices", "items": items])
  }
  func netServiceBrowser(_ b: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
    guard browser === b else { return }
    services[service.name] = service
    service.delegate = self
    service.resolve(withTimeout: 6)
  }
  func netServiceBrowser(_ b: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
    guard browser === b else { return }
    services[service.name] = nil
    devices[service.name] = nil
    publish()
  }
  func netServiceBrowser(_ b: NetServiceBrowser, didNotSearch info: [String: NSNumber]) {
    event([
      "kind": "discoveryError",
      "message":
        "Discovery unavailable. Allow Local Network access in System Settings → Privacy & Security.",
    ])
  }
  func netServiceDidResolveAddress(_ service: NetService) {
    guard services[service.name] === service, service.port > 0, service.port <= 65535 else {
      return
    }
    for addr in service.addresses ?? [] {
      guard addr.count >= MemoryLayout<sockaddr_in>.size else { continue }
      let a = addr.withUnsafeBytes { $0.loadUnaligned(as: sockaddr_in.self) }
      guard a.sin_family == AF_INET else { continue }
      var ip = a.sin_addr
      let bytes = withUnsafeBytes(of: &ip) { Array($0) }
      guard
        bytes[0] == 10 || (bytes[0] == 192 && bytes[1] == 168)
          || (bytes[0] == 172 && (16...31).contains(bytes[1]))
          || (bytes[0] == 169 && bytes[1] == 254)
      else { continue }
      let host = bytes.map(String.init).joined(separator: ".")
      let props = NetService.dictionary(fromTXTRecord: service.txtRecordData() ?? Data())
      let name = props["fn"].flatMap { String(data: $0, encoding: .utf8) } ?? service.name
      devices[service.name] = (host, UInt16(service.port), name + " · " + host)
      publish()
      return
    }
  }
}

let app = NSApplication.shared
let delegate = Application()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
