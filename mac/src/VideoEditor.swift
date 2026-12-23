import AppKit
import AVFoundation
import CoreImage
import UniformTypeIdentifiers

// Chỉnh sửa video đơn giản như chỉnh ảnh: thanh timeline, blur, ghi chú,
// màu, Highlight, mũi tên, khung, bút, bước 1-2-3. Mỗi ghi chú áp dụng
// toàn video hoặc từ giây hiện tại tới hết, xuất MP4 đã che.
final class VideoOverlayView: NSView {
    var annotations: [Annotation] = []
    var tool: ToolKind = .blur
    var color: NSColor = .systemRed
    var lineWidth: CGFloat = 4
    var fontSize: CGFloat = 28
    var blurLevel: CGFloat = 16
    var videoSize: CGSize = .zero
    var currentTime: Double = 0
    var duration: Double = 0
    var wholeVideo = true
    var zoomInSeconds: Double = 1
    var zoomHoldSeconds: Double = 2
    var zoomOutSeconds: Double = 1
    var zoomLevel: Double = 2
    var frameImage: NSImage?
    var onChange: (() -> Void)?
    var onTextClick: ((CGPoint) -> Void)?

    private var drawing: Annotation?
    private var dragStart: CGPoint?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    var videoRect: CGRect {
        guard videoSize.width > 0, videoSize.height > 0 else { return bounds }
        let scale = min(bounds.width / videoSize.width, bounds.height / videoSize.height)
        let w = videoSize.width * scale, h = videoSize.height * scale
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }
    var viewScale: CGFloat { videoSize.width > 0 ? videoRect.width / videoSize.width : 1 }
    func toVideo(_ p: CGPoint) -> CGPoint {
        let r = videoRect, s = viewScale
        return CGPoint(x: (p.x - r.origin.x) / s, y: (p.y - r.origin.y) / s)
    }

    private func stamp(_ a: inout Annotation) {
        if a.tool == .zoom {
            a.zoomInSeconds = zoomInSeconds
            a.zoomHoldSeconds = zoomHoldSeconds
            a.zoomOutSeconds = zoomOutSeconds
            a.zoomLevel = zoomLevel
            a.startTime = currentTime
            a.endTime = min(duration, currentTime + zoomInSeconds + zoomHoldSeconds + zoomOutSeconds)
        } else if wholeVideo {
            a.startTime = 0
            a.endTime = duration
        } else {
            a.startTime = currentTime
            a.endTime = duration
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = videoRect
        NSGraphicsContext.saveGraphicsState()
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.translateBy(x: r.origin.x, y: r.origin.y)
        ctx.scaleBy(x: viewScale, y: viewScale)
        // Dùng lại bộ vẽ của trình chỉnh ảnh (blur lấy khung hình hiện tại)
        let dummy = EditorCanvas(image: frameImage ?? NSImage(size: videoSize), imageSize: videoSize)
        dummy.frame = NSRect(origin: .zero, size: r.size)
        for a in annotations where a.enabled && (a.tool == .zoom || (currentTime >= a.startTime && currentTime <= a.endTime)) {
            dummy.drawAnnotation(a, editor: true)
        }
        if let d = drawing { dummy.drawAnnotation(d, editor: true) }
        Watermark.draw(imageSize: videoSize)
        NSGraphicsContext.restoreGraphicsState()
    }

    override func scrollWheel(with event: NSEvent) {
        let up = event.scrollingDeltaY > 0
        switch tool {
        case .text, .step:
            fontSize = min(96, max(12, fontSize + (up ? 2 : -2)))
        case .blur:
            blurLevel = min(48, max(4, blurLevel + (up ? 2 : -2)))
        default:
            lineWidth = min(24, max(1, lineWidth + (up ? 1 : -1)))
        }
        needsDisplay = true
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let ip = toVideo(convert(event.locationInWindow, from: nil))
        if tool == .step {
            var a = Annotation(tool: .step)
            a.points = [ip]
            a.color = color
            a.fontSize = fontSize
            a.text = String(annotations.filter { $0.tool == .step }.count + 1)
            stamp(&a)
            annotations.append(a)
            needsDisplay = true
            onChange?()
            return
        }
        if tool == .text {
            onTextClick?(ip)
            return
        }
        dragStart = ip
        var a = Annotation(tool: tool)
        a.color = color
        a.width = lineWidth
        a.fontSize = fontSize
        a.blurLevel = blurLevel
        a.points = [ip]
        a.rect = CGRect(origin: ip, size: .zero)
        stamp(&a)
        drawing = a
    }
    override func mouseDragged(with event: NSEvent) {
        guard var a = drawing, let start = dragStart else { return }
        let ip = toVideo(convert(event.locationInWindow, from: nil))
        switch a.tool {
        case .pen, .highlight: a.points.append(ip)
        case .arrow: a.points = [start, ip]
        case .rect, .blur, .zoom, .attention:
            a.rect = CGRect(x: min(start.x, ip.x), y: min(start.y, ip.y),
                            width: abs(ip.x - start.x), height: abs(ip.y - start.y))
        case .text, .step, .zoom, .attention: break
        }
        drawing = a
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard let a = drawing else { return }
        drawing = nil
        dragStart = nil
        let ok: Bool
        switch a.tool {
        case .pen, .highlight: ok = a.points.count > 1
        case .arrow: ok = a.points.count >= 2 && hypot(a.points[1].x - a.points[0].x, a.points[1].y - a.points[0].y) > 4
        case .rect, .blur, .attention: ok = a.rect.width > 4 && a.rect.height > 4
        case .zoom: ok = a.rect.width > 20 && a.rect.height > 20
        case .text, .step: ok = false
        }
        if ok {
            annotations.append(a)
            onChange?()
        }
        needsDisplay = true
    }
}

// Zoom vùng chọn: phóng mượt vào vùng, giữ, rồi thu về.
enum VideoZoom {
    static func progress(_ a: Annotation, at t: Double) -> CGFloat {
        let local = t - a.startTime
        if local <= 0 { return 0 }
        if local < a.zoomInSeconds {
            return smooth(CGFloat(local / max(a.zoomInSeconds, 0.01)))
        }
        let holdEnd = a.zoomInSeconds + a.zoomHoldSeconds
        if local < holdEnd { return 1 }
        let outLocal = local - holdEnd
        if outLocal < a.zoomOutSeconds {
            return 1 - smooth(CGFloat(outLocal / max(a.zoomOutSeconds, 0.01)))
        }
        return 0
    }
    private static func smooth(_ x: CGFloat) -> CGFloat {
        let c = min(max(x, 0), 1)
        return c * c * (3 - 2 * c)
    }
    /// Vùng cắt tại thời điểm t, giữ đúng tỉ lệ khung video để không méo hình.
    static func cropRect(_ a: Annotation, videoSize: CGSize, at t: Double) -> CGRect {
        let p = progress(a, at: t)
        if p <= 0 { return CGRect(origin: .zero, size: videoSize) }
        let aspect = videoSize.width / max(videoSize.height, 1)
        var target = a.rect
        if a.zoomLevel > 1.01 {
            let w = videoSize.width / CGFloat(a.zoomLevel)
            let h = w / aspect
            target = CGRect(x: a.rect.midX - w / 2, y: a.rect.midY - h / 2, width: w, height: h)
        }
        if target.width / max(target.height, 1) < aspect {
            let w = target.height * aspect
            target.origin.x -= (w - target.width) / 2
            target.size.width = w
        } else {
            let h = target.width / aspect
            target.origin.y -= (h - target.height) / 2
            target.size.height = h
        }
        target.size.width = min(target.width, videoSize.width)
        target.size.height = min(target.height, videoSize.height)
        target.origin.x = min(max(target.origin.x, 0), videoSize.width - target.width)
        target.origin.y = min(max(target.origin.y, 0), videoSize.height - target.height)
        let full = CGRect(origin: .zero, size: videoSize)
        return CGRect(x: full.minX + (target.minX - full.minX) * p,
                      y: full.minY + (target.minY - full.minY) * p,
                      width: full.width + (target.width - full.width) * p,
                      height: full.height + (target.height - full.height) * p)
    }
    static func active(_ annotations: [Annotation], at t: Double) -> Annotation? {
        annotations.first { $0.tool == .zoom && $0.enabled && progress($0, at: t) > 0 }
    }
}

// Bộ ghép khung hình khi xuất: vẽ ghi chú/blur/dấu chìm lên từng khung.
final class AnnotationCompositor: NSObject, AVVideoCompositing {
    static var annotations: [Annotation] = []
    static var videoSize: CGSize = .zero
    static var trackID: CMPersistentTrackID = 0
    private let ciContext = CIContext()

    var requiredPixelBufferAttributesForRenderContext: [String: Any] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }
    var sourcePixelBufferAttributes: [String: Any]? {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }
    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}
    func cancelAllPendingVideoCompositionRequests() {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let source = request.sourceFrame(byTrackID: Self.trackID),
              let dest = request.renderContext.newPixelBuffer() else {
            request.finishCancelledRequest()
            return
        }
        let t = CMTimeGetSeconds(request.compositionTime)
        let size = Self.videoSize
        let ci = CIImage(cvPixelBuffer: source)
        guard let frameCG = ciContext.createCGImage(ci, from: ci.extent) else {
            request.finish(withComposedVideoFrame: source)
            return
        }
        var frameImage = NSImage(cgImage: frameCG, size: size)
        var active = Self.annotations.filter {
            $0.enabled && $0.tool != .zoom && t >= $0.startTime && t <= $0.endTime
        }
        if let zoom = VideoZoom.active(Self.annotations, at: t) {
            let crop = VideoZoom.cropRect(zoom, videoSize: size, at: t)
            if crop.width > 4, crop.height > 4,
               let cropped = frameCG.cropping(to: crop) {
                frameImage = NSImage(cgImage: cropped, size: size)
                let kx = size.width / crop.width, ky = size.height / crop.height
                active = active.map { a in
                    var b = a
                    b.points = a.points.map {
                        CGPoint(x: ($0.x - crop.minX) * kx, y: ($0.y - crop.minY) * ky)
                    }
                    b.rect = CGRect(x: (a.rect.minX - crop.minX) * kx,
                                    y: (a.rect.minY - crop.minY) * ky,
                                    width: a.rect.width * kx, height: a.rect.height * ky)
                    b.width = a.width * kx
                    b.fontSize = a.fontSize * kx
                    b.blurLevel = a.blurLevel * kx
                    return b
                }
            }
        }
        let canvas = EditorCanvas(image: frameImage, imageSize: size)
        canvas.annotations = active
        let composed = canvas.renderFlattened(includeWatermark: true)
        guard let composedCG = composed.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            request.finish(withComposedVideoFrame: source)
            return
        }
        CVPixelBufferLockBaseAddress(dest, [])
        if let base = CVPixelBufferGetBaseAddress(dest) {
            let bpr = CVPixelBufferGetBytesPerRow(dest)
            let w = CVPixelBufferGetWidth(dest), h = CVPixelBufferGetHeight(dest)
            if let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8,
                                   bytesPerRow: bpr, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                       | CGBitmapInfo.byteOrder32Little.rawValue) {
                ctx.translateBy(x: 0, y: CGFloat(h))
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(composedCG, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        CVPixelBufferUnlockBaseAddress(dest, [])
        request.finish(withComposedVideoFrame: dest)
    }
}

// Lớp phủ trên timeline: khối Zoom kéo được để chỉnh bắt đầu/kết thúc.
final class TimelineOverlayView: NSView {
    var annotations: [Annotation] = []
    var duration: Double = 0
    var onChange: (() -> Void)?
    private var dragIndex: Int?
    private var dragMode: Int = 0 // 0 di chuyển, 1 mép trái, 2 mép phải
    private var dragStartX: CGFloat = 0
    private var origStart: Double = 0
    private var origEnd: Double = 0

    override var isFlipped: Bool { true }

    private func x(for t: Double) -> CGFloat {
        duration > 0 ? CGFloat(t / duration) * bounds.width : 0
    }
    private func time(forX x: CGFloat) -> Double {
        bounds.width > 0 ? Double(x / bounds.width) * duration : 0
    }
    private func rowY(_ tool: ToolKind) -> CGFloat { tool == .zoom ? 1 : (tool == .blur ? 16 : 31) }
    override func draw(_ dirtyRect: NSRect) {
        for a in annotations where (a.tool == .zoom || a.tool == .blur || a.tool == .attention) && a.enabled {
            let end = min(a.endTime, duration)
            let r = NSRect(x: x(for: a.startTime), y: rowY(a.tool),
                           width: max(10, x(for: end) - x(for: a.startTime)),
                           height: 13)
            (a.tool == .zoom ? NSColor.systemTeal
                : (a.tool == .blur ? NSColor.systemOrange : NSColor.systemRed))
                .withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: 9),
                .foregroundColor: NSColor.white
            ]
            ((a.tool == .zoom ? "Zoom" : (a.tool == .blur ? "Blur" : "Chú ý")) as NSString)
                .draw(at: CGPoint(x: r.minX + 4, y: r.minY + 1), withAttributes: attrs)
        }
    }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        for (i, a) in annotations.enumerated() where (a.tool == .zoom || a.tool == .blur || a.tool == .attention) && a.enabled {
            let x1 = x(for: a.startTime), x2 = x(for: min(a.endTime, duration))
            if p.y >= rowY(a.tool) && p.y <= rowY(a.tool) + 13 && p.x >= x1 - 4 && p.x <= x2 + 4 {
                dragIndex = i
                dragMode = abs(p.x - x1) < 7 ? 1 : (abs(p.x - x2) < 7 ? 2 : 0)
                dragStartX = p.x
                origStart = a.startTime
                origEnd = min(a.endTime, duration)
                return
            }
        }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let i = dragIndex, annotations.indices.contains(i) else { return }
        let p = convert(event.locationInWindow, from: nil)
        let dt = time(forX: p.x - dragStartX)
        var a = annotations[i]
        let minLen = a.tool == .zoom ? a.zoomInSeconds + a.zoomOutSeconds + 0.1 : 0.2
        switch dragMode {
        case 1:
            a.startTime = min(max(0, origStart + dt), origEnd - minLen)
            a.endTime = origEnd
        case 2:
            a.startTime = origStart
            a.endTime = max(min(duration, origEnd + dt), origStart + minLen)
        default:
            let len = origEnd - origStart
            a.startTime = min(max(0, origStart + dt), max(0, duration - len))
            a.endTime = a.startTime + len
        }
        if a.tool == .zoom {
            a.zoomHoldSeconds = max(0, a.endTime - a.startTime - a.zoomInSeconds - a.zoomOutSeconds)
        }
        annotations[i] = a
        needsDisplay = true
        onChange?()
    }
    override func mouseUp(with event: NSEvent) { dragIndex = nil }
}

final class VideoEditorController: NSWindowController, NSWindowDelegate {
    var onClose: ((VideoEditorController) -> Void)?
    private let url: URL
    private let asset: AVURLAsset
    private let player: AVPlayer
    private var playerLayer: AVPlayerLayer!
    private var container: NSView!
    private var overlay: VideoOverlayView!
    private var playButton: NSButton!
    private var timeline: NSSlider!
    private var timelineOverlay: TimelineOverlayView!
    private var timeLabel: NSTextField!
    private var statusLabel: NSTextField!
    private var listStack: NSStackView!
    private var wholeToggle: NSButton!
    private var wmToggle: NSButton!
    private var duration: Double = 0
    private var videoSize: CGSize = .zero
    private var timeObserver: Any?
    private var scrubbing = false
    private var exportedURL: URL?
    private var generator: AVAssetImageGenerator!

    init(url: URL) {
        self.url = url
        asset = AVURLAsset(url: url)
        player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 800),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable],
                           backing: .buffered, defer: false)
        win.title = "VDH Snap — Chỉnh sửa video"
        win.minSize = NSSize(width: 900, height: 600)
        super.init(window: win)
        win.delegate = self
        if let track = asset.tracks(withMediaType: .video).first {
            let s = track.naturalSize.applying(track.preferredTransform)
            videoSize = CGSize(width: abs(s.width), height: abs(s.height))
        }
        duration = CMTimeGetSeconds(asset.duration)
        if !duration.isFinite { duration = 0 }
        generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)
        buildUI()
        overlay.videoSize = videoSize
        overlay.duration = duration
        timeline.maxValue = max(duration, 0.1)
        updateTimeUI(0)
        extractFrame(at: 0)
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] time in
            guard let self = self else { return }
            let t = CMTimeGetSeconds(time)
            self.overlay.currentTime = t
            self.overlay.needsDisplay = true
            self.applyZoomTransform(at: t)
            if !self.scrubbing { self.timeline.doubleValue = t }
            self.updateTimeUI(t)
            if self.player.rate > 0 && Int(t * 10) % 5 == 0 { self.extractFrame(at: t) }
        }
        win.center()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func windowWillClose(_ notification: Notification) {
        player.pause()
        if let obs = timeObserver { player.removeTimeObserver(obs) }
        onClose?(self)
    }

    private func label(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = NSFont.systemFont(ofSize: 12)
        return l
    }
    private func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        return b
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let W: CGFloat = 1180, H: CGFloat = 800, topH: CGFloat = 100, sideW: CGFloat = 252, timeH: CGFloat = 103

        let top = NSView(frame: NSRect(x: 0, y: H - topH, width: W, height: topH))
        top.autoresizingMask = [.width, .minYMargin]
        content.addSubview(top)

        let tools = NSSegmentedControl(labels: ["Bút", "Mũi tên", "Khung", "Highlight", "Blur", "Chữ", "Bước 1-2-3", "Zoom vùng", "Khung chú ý"],
                                       trackingMode: .selectOne, target: self, action: #selector(toolChanged(_:)))
        tools.selectedSegment = 4
        tools.frame = NSRect(x: 12, y: 58, width: 725, height: 28)
        top.addSubview(tools)
        let colorWell = NSColorWell(frame: NSRect(x: 567, y: 58, width: 44, height: 28))
        colorWell.color = .systemRed
        colorWell.target = self
        colorWell.action = #selector(colorChanged(_:))
        top.addSubview(colorWell)
        let undoBtn = button("Hoàn tác", #selector(undoClicked))
        undoBtn.frame = NSRect(x: 793, y: 58, width: 80, height: 28)
        top.addSubview(undoBtn)
        wholeToggle = NSButton(checkboxWithTitle: "Áp dụng toàn video (bỏ tích = từ giây hiện tại)",
                               target: self, action: #selector(wholeChanged(_:)))
        wholeToggle.state = .on
        wholeToggle.frame = NSRect(x: 879, y: 60, width: 290, height: 24)
        top.addSubview(wholeToggle)

        var x: CGFloat = 12
        for (title, minV, maxV, val, sel) in [
            ("Độ dày", 1.0, 16.0, 4.0, #selector(widthChanged(_:))),
            ("Cỡ chữ", 12.0, 72.0, 28.0, #selector(fontChanged(_:))),
            ("Mức blur", 4.0, 40.0, 16.0, #selector(blurChanged(_:)))
        ] as [(String, Double, Double, Double, Selector)] {
            let l = label(title)
            l.frame = NSRect(x: x, y: 18, width: 52, height: 20)
            top.addSubview(l)
            let s = NSSlider(value: val, minValue: minV, maxValue: maxV, target: self, action: sel)
            s.isContinuous = true
            s.frame = NSRect(x: x + 54, y: 16, width: 96, height: 24)
            top.addSubview(s)
            x += 162
        }
        wmToggle = NSButton(checkboxWithTitle: "Dấu chìm VDH Snap khi xuất",
                            target: self, action: #selector(wmChanged(_:)))
        wmToggle.state = Settings.watermarkEnabled ? .on : .off
        wmToggle.frame = NSRect(x: x + 8, y: 18, width: 240, height: 22)
        top.addSubview(wmToggle)
        statusLabel = label("Kéo thanh timeline, vẽ blur/ghi chú như chỉnh ảnh. Video quay từ app có thể đã có dấu chìm.")
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.frame = NSRect(x: 12, y: 40, width: 1000, height: 16)
        top.addSubview(statusLabel)

        container = NSView(frame: NSRect(x: 0, y: timeH, width: W - sideW, height: H - topH - timeH))
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        content.addSubview(container)
        playerLayer = AVPlayerLayer(player: player)
        playerLayer.videoGravity = .resizeAspect
        container.layer?.addSublayer(playerLayer)
        overlay = VideoOverlayView(frame: container.bounds)
        overlay.wantsLayer = true
        overlay.autoresizingMask = [.width, .height]
        overlay.tool = .blur
        overlay.onChange = { [weak self] in self?.rebuildList() }
        overlay.onTextClick = { [weak self] p in self?.promptText(at: p) }
        container.addSubview(overlay)
        layoutVideo()
        NotificationCenter.default.addObserver(self, selector: #selector(windowResized),
                                               name: NSWindow.didResizeNotification, object: window)

        // Thanh timeline
        let timeBar = NSView(frame: NSRect(x: 0, y: 0, width: W - sideW, height: timeH))
        timeBar.autoresizingMask = [.width, .maxYMargin]
        content.addSubview(timeBar)
        playButton = button("▶ Phát", #selector(playClicked))
        playButton.frame = NSRect(x: 12, y: 14, width: 90, height: 30)
        timeBar.addSubview(playButton)
        timeline = NSSlider(value: 0, minValue: 0, maxValue: 1, target: self, action: #selector(timelineChanged(_:)))
        timeline.isContinuous = true
        timeline.frame = NSRect(x: 112, y: 16, width: W - sideW - 240, height: 26)
        timeline.autoresizingMask = [.width]
        timeBar.addSubview(timeline)
        timeLabel = label("00:00 / 00:00")
        timeLabel.frame = NSRect(x: W - sideW - 118, y: 18, width: 110, height: 22)
        timeLabel.autoresizingMask = [.minXMargin]
        timeBar.addSubview(timeLabel)
        timelineOverlay = TimelineOverlayView(frame: NSRect(x: 112, y: 46, width: W - sideW - 240, height: 45))
        timelineOverlay.autoresizingMask = [.width]
        timelineOverlay.duration = duration
        timelineOverlay.onChange = { [weak self] in
            guard let self = self else { return }
            self.overlay.annotations = self.timelineOverlay.annotations
            self.overlay.needsDisplay = true
            self.applyZoomTransform(at: self.overlay.currentTime)
            self.rebuildList()
        }
        timeBar.addSubview(timelineOverlay)

        // Panel phải: danh sách ghi chú + xuất
        let side = NSView(frame: NSRect(x: W - sideW, y: 0, width: sideW, height: H - topH))
        side.autoresizingMask = [.height, .minXMargin]
        content.addSubview(side)
        let listTitle = label("Ghi chú / vùng che trên video")
        listTitle.font = NSFont.boldSystemFont(ofSize: 12)
        listTitle.frame = NSRect(x: 12, y: H - topH - 30, width: sideW - 24, height: 20)
        listTitle.autoresizingMask = [.minYMargin]
        side.addSubview(listTitle)
        let scroll = NSScrollView(frame: NSRect(x: 8, y: 268, width: sideW - 16, height: H - topH - 306))
        scroll.autoresizingMask = [.height, .minYMargin]
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        listStack = NSStackView()
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 4
        listStack.translatesAutoresizingMaskIntoConstraints = false
        let doc = NSView()
        doc.addSubview(listStack)
        NSLayoutConstraint.activate([
            listStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 6),
            listStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -6),
            listStack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 6),
            listStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -6),
            doc.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -18)
        ])
        scroll.documentView = doc
        side.addSubview(scroll)

        let zoomTitle = label("Zoom vùng: kéo chọn vùng trên video")
        zoomTitle.font = NSFont.boldSystemFont(ofSize: 12)
        zoomTitle.frame = NSRect(x: 12, y: 240, width: sideW - 24, height: 18)
        side.addSubview(zoomTitle)
        var zy: CGFloat = 216
        for (title, minV, maxV, val, sel) in [
            ("Mức phóng", 1.0, 4.0, 2.0, #selector(zoomLevelChanged(_:))),
            ("Phóng vào", 0.3, 2.0, 1.0, #selector(zoomInChanged(_:))),
            ("Giữ", 0.0, 5.0, 2.0, #selector(zoomHoldChanged(_:))),
            ("Thu về", 0.3, 2.0, 1.0, #selector(zoomOutChanged(_:)))
        ] as [(String, Double, Double, Double, Selector)] {
            let l = label(title)
            l.frame = NSRect(x: 12, y: zy, width: 64, height: 18)
            side.addSubview(l)
            let sl = NSSlider(value: val, minValue: minV, maxValue: maxV, target: self, action: sel)
            sl.isContinuous = true
            sl.frame = NSRect(x: 80, y: zy - 2, width: sideW - 92, height: 22)
            side.addSubview(sl)
            zy -= 24
        }

        let exportBtn = button("Xuất MP4 đã che…", #selector(exportClicked))
        exportBtn.frame = NSRect(x: 12, y: 100, width: sideW - 24, height: 36)
        side.addSubview(exportBtn)
        let copyBtn = button("COPY FILE MP4", #selector(copyClicked))
        copyBtn.frame = NSRect(x: 12, y: 56, width: sideW - 24, height: 36)
        side.addSubview(copyBtn)
        let note = label("Bỏ tích từng ghi chú để tắt tạm. Xuất xong bấm COPY FILE MP4 để gửi.")
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byWordWrapping
        note.maximumNumberOfLines = 3
        note.frame = NSRect(x: 12, y: 6, width: sideW - 24, height: 44)
        side.addSubview(note)
        rebuildList()
    }

    @objc private func windowResized() { layoutVideo() }
    private func layoutVideo() {
        guard container != nil, overlay != nil else { return }
        overlay.frame = container.bounds
        playerLayer.frame = overlay.videoRect
    }

    private func applyZoomTransform(at t: Double) {
        guard container != nil, overlay != nil, playerLayer != nil else { return }
        let identity = CATransform3DIdentity
        guard let zoom = VideoZoom.active(overlay.annotations, at: t) else {
            playerLayer.transform = identity
            overlay.layer?.transform = identity
            return
        }
        let crop = VideoZoom.cropRect(zoom, videoSize: videoSize, at: t)
        guard crop.width > 4 else { return }
        let vr = overlay.videoRect
        let k = vr.width / (crop.width * overlay.viewScale)
        let cropCenter = CGPoint(x: vr.minX + crop.midX * overlay.viewScale,
                                 y: vr.minY + crop.midY * overlay.viewScale)
        let center = CGPoint(x: container.bounds.midX, y: container.bounds.midY)
        func transform(position: CGPoint) -> CATransform3D {
            let tx = center.x - position.x - k * (cropCenter.x - position.x)
            let ty = center.y - position.y - k * (cropCenter.y - position.y)
            return CATransform3DConcat(CATransform3DMakeScale(k, k, 1),
                                       CATransform3DMakeTranslation(tx, ty, 0))
        }
        playerLayer.transform = transform(position: playerLayer.position)
        if let layer = overlay.layer {
            layer.transform = transform(position: layer.position)
        }
    }

    private func updateTimeUI(_ t: Double) {
        func fmt(_ s: Double) -> String {
            String(format: "%02d:%02d", Int(s) / 60, Int(s) % 60)
        }
        timeLabel?.stringValue = "\(fmt(t)) / \(fmt(duration))"
    }

    private func extractFrame(at t: Double) {
        let time = CMTime(seconds: t, preferredTimescale: 600)
        generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { [weak self] _, cg, _, _, _ in
            guard let self = self, let cg = cg else { return }
            DispatchQueue.main.async {
                self.overlay.frameImage = NSImage(cgImage: cg, size: self.videoSize)
                self.overlay.needsDisplay = true
            }
        }
    }

    @objc private func playClicked() {
        if player.rate > 0 {
            player.pause()
            playButton.title = "▶ Phát"
            extractFrame(at: CMTimeGetSeconds(player.currentTime()))
        } else {
            if CMTimeGetSeconds(player.currentTime()) >= duration - 0.1 {
                player.seek(to: .zero)
            }
            player.play()
            playButton.title = "⏸ Dừng"
        }
    }
    @objc private func timelineChanged(_ sender: NSSlider) {
        scrubbing = true
        let t = sender.doubleValue
        overlay.currentTime = t
        overlay.needsDisplay = true
        applyZoomTransform(at: t)
        updateTimeUI(t)
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600),
                    toleranceBefore: CMTime(seconds: 0.1, preferredTimescale: 600),
                    toleranceAfter: CMTime(seconds: 0.1, preferredTimescale: 600)) { [weak self] _ in
            self?.scrubbing = false
            self?.extractFrame(at: t)
        }
    }
    @objc private func toolChanged(_ sender: NSSegmentedControl) {
        overlay.tool = ToolKind(rawValue: sender.selectedSegment) ?? .blur
    }
    @objc private func colorChanged(_ sender: NSColorWell) { overlay.color = sender.color }
    @objc private func widthChanged(_ sender: NSSlider) { overlay.lineWidth = CGFloat(sender.doubleValue) }
    @objc private func fontChanged(_ sender: NSSlider) { overlay.fontSize = CGFloat(sender.doubleValue) }
    @objc private func blurChanged(_ sender: NSSlider) { overlay.blurLevel = CGFloat(sender.doubleValue) }
    @objc private func wholeChanged(_ sender: NSButton) { overlay.wholeVideo = sender.state == .on }
    @objc private func zoomLevelChanged(_ sender: NSSlider) { overlay.zoomLevel = sender.doubleValue }
    @objc private func zoomInChanged(_ sender: NSSlider) { overlay.zoomInSeconds = sender.doubleValue }
    @objc private func zoomHoldChanged(_ sender: NSSlider) { overlay.zoomHoldSeconds = sender.doubleValue }
    @objc private func zoomOutChanged(_ sender: NSSlider) { overlay.zoomOutSeconds = sender.doubleValue }
    @objc private func wmChanged(_ sender: NSButton) {
        Settings.watermarkEnabled = sender.state == .on
        overlay.needsDisplay = true
    }
    @objc private func undoClicked() {
        if !overlay.annotations.isEmpty {
            overlay.annotations.removeLast()
            overlay.needsDisplay = true
            rebuildList()
        }
    }

    private func promptText(at p: CGPoint) {
        let alert = NSAlert()
        alert.messageText = "Nhập ghi chú"
        alert.addButton(withTitle: "Thêm")
        alert.addButton(withTitle: "Hủy")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "Nội dung ghi chú"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn {
            let t = field.stringValue.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty {
                var a = Annotation(tool: .text)
                a.points = [p]
                a.text = t
                a.color = overlay.color
                a.fontSize = overlay.fontSize
                if overlay.wholeVideo {
                    a.startTime = 0; a.endTime = duration
                } else {
                    a.startTime = overlay.currentTime; a.endTime = duration
                }
                overlay.annotations.append(a)
                overlay.needsDisplay = true
                rebuildList()
            }
        }
    }

    private func toolName(_ a: Annotation) -> String {
        switch a.tool {
        case .pen: return "Bút"
        case .arrow: return "Mũi tên"
        case .rect: return "Khung"
        case .highlight: return "Highlight"
        case .blur: return "Blur che"
        case .text: return "Chữ: \(a.text)"
        case .step: return "Bước \(a.text)"
        case .zoom: return "Zoom vùng"
        case .attention: return "Khung chú ý"
        }
    }

    private func rebuildList() {
        if timelineOverlay != nil {
            timelineOverlay.annotations = overlay.annotations
            timelineOverlay.duration = duration
            timelineOverlay.needsDisplay = true
        }
        guard listStack != nil else { return }
        for v in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        if overlay.annotations.isEmpty {
            let l = label("Chưa có ghi chú. Chọn Blur rồi kéo khung trên video.")
            l.textColor = .secondaryLabelColor
            listStack.addArrangedSubview(l)
            return
        }
        for (i, a) in overlay.annotations.enumerated() {
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 4
            let title = String(format: "%@ (%.0f–%.0fs)", toolName(a), a.startTime, min(a.endTime, duration))
            let cb = NSButton(checkboxWithTitle: String(title.prefix(30)), target: self,
                              action: #selector(listToggle(_:)))
            cb.state = a.enabled ? .on : .off
            cb.tag = i
            cb.toolTip = title
            let del = NSButton(title: "✕", target: self, action: #selector(listDelete(_:)))
            del.bezelStyle = .rounded
            del.tag = i
            row.addArrangedSubview(cb)
            row.addArrangedSubview(del)
            listStack.addArrangedSubview(row)
        }
    }
    @objc private func listToggle(_ sender: NSButton) {
        guard overlay.annotations.indices.contains(sender.tag) else { return }
        overlay.annotations[sender.tag].enabled = sender.state == .on
        overlay.needsDisplay = true
    }
    @objc private func listDelete(_ sender: NSButton) {
        guard overlay.annotations.indices.contains(sender.tag) else { return }
        overlay.annotations.remove(at: sender.tag)
        overlay.needsDisplay = true
        rebuildList()
    }

    @objc private func exportClicked() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = "VDH-Snap-video-da-che-\(EditorWindowController.timestamp()).mp4"
        if panel.runModal() == .OK, let out = panel.url {
            exportVideo(to: out)
        }
    }

    private func exportVideo(to out: URL) {
        guard let track = asset.tracks(withMediaType: .video).first else {
            statusLabel.stringValue = "Video không có track hình."
            return
        }
        player.pause()
        playButton.title = "▶ Phát"
        statusLabel.stringValue = "Đang xuất MP4 đã che…"
        AnnotationCompositor.annotations = overlay.annotations
        AnnotationCompositor.videoSize = videoSize
        AnnotationCompositor.trackID = track.trackID
        let composition = AVMutableVideoComposition()
        composition.renderSize = videoSize
        composition.frameDuration = CMTime(value: 1, timescale: 30)
        composition.customVideoCompositorClass = AnnotationCompositor.self
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: asset.duration)
        instruction.layerInstructions = [AVMutableVideoCompositionLayerInstruction(assetTrack: track)]
        composition.instructions = [instruction]
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            statusLabel.stringValue = "Không tạo được phiên xuất video."
            return
        }
        try? FileManager.default.removeItem(at: out)
        session.videoComposition = composition
        session.outputURL = out
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        session.exportAsynchronously { [weak self] in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if session.status == .completed {
                    self.exportedURL = out
                    self.statusLabel.stringValue = "Đã xuất MP4 đã che: \(out.lastPathComponent). Bấm COPY FILE MP4 để gửi."
                } else {
                    self.statusLabel.stringValue = "Xuất lỗi: \(session.error?.localizedDescription ?? "không rõ")"
                }
            }
        }
    }

    @objc private func copyClicked() {
        if let out = exportedURL {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([out as NSURL])
            statusLabel.stringValue = "Đã copy file MP4 đã che. Dán (⌘V) để gửi."
            return
        }
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("VDH-Snap-video-da-che-\(EditorWindowController.timestamp()).mp4")
        statusLabel.stringValue = "Chưa xuất, đang xuất MP4 đã che để copy…"
        exportVideo(to: out)
    }
}
