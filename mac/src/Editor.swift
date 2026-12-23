import AppKit
import UniformTypeIdentifiers

enum ToolKind: Int {
    case pen = 0, arrow, rect, highlight, blur, text, step, zoom, attention
}

struct Annotation {
    var tool: ToolKind
    var points: [CGPoint] = []
    var rect: CGRect = .zero
    var color: NSColor = .systemRed
    var width: CGFloat = 4
    var text: String = ""
    var fontSize: CGFloat = 28
    var blurLevel: CGFloat = 16
    var enabled: Bool = true // riêng blur: true = đang che, false = mở mắt xem lại
    var label: String = ""   // nhãn OCR nếu là vùng tự mờ
    var startTime: Double = 0  // video: giây bắt đầu áp dụng
    var endTime: Double = .greatestFiniteMagnitude // video: giây kết thúc
    var zoomInSeconds: Double = 1   // video zoom: thời gian phóng vào
    var zoomHoldSeconds: Double = 2 // video zoom: giữ nguyên
    var zoomOutSeconds: Double = 1  // video zoom: thu về
    var zoomLevel: Double = 2       // video zoom: mức phóng tối đa (x)
    var ocrText: String = ""
}

final class EditorCanvas: NSView {
    var baseImage: NSImage
    var imageSize: CGSize
    var annotations: [Annotation] = []
    var tool: ToolKind = .arrow
    var color: NSColor = .systemRed
    var lineWidth: CGFloat = 4
    var fontSize: CGFloat = 28
    var blurLevel: CGFloat = 16
    var loupeEnabled = true
    var loupeZoom: CGFloat = 3
    var onChange: (() -> Void)?
    var onTextClick: ((CGPoint) -> Void)?
    var onCopy: (() -> Void)?
    var onUndo: (() -> Void)?

    private var drawing: Annotation?
    private var dragStart: CGPoint?
    private var mouseView: CGPoint?
    private var flattenedCache: NSImage?
    private var sizeBadgeUntil: Date?

    init(image: NSImage, imageSize: CGSize) {
        self.baseImage = image
        self.imageSize = imageSize
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    var imageRect: CGRect {
        let margin: CGFloat = 12
        let avail = bounds.insetBy(dx: margin, dy: margin)
        guard imageSize.width > 0, imageSize.height > 0, avail.width > 0, avail.height > 0 else { return avail }
        let scale = min(avail.width / imageSize.width, avail.height / imageSize.height)
        let w = imageSize.width * scale, h = imageSize.height * scale
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }
    var viewScale: CGFloat { imageSize.width > 0 ? imageRect.width / imageSize.width : 1 }

    func toImage(_ p: CGPoint) -> CGPoint {
        let r = imageRect, s = viewScale
        return CGPoint(x: (p.x - r.origin.x) / s, y: (p.y - r.origin.y) / s)
    }
    func toView(_ p: CGPoint) -> CGPoint {
        let r = imageRect, s = viewScale
        return CGPoint(x: r.origin.x + p.x * s, y: r.origin.y + p.y * s)
    }
    func refresh() {
        flattenedCache = nil
        needsDisplay = true
    }

    // MARK: Vẽ
    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.16, alpha: 1).setFill()
        bounds.fill()
        let r = imageRect
        baseImage.draw(in: r)
        NSGraphicsContext.saveGraphicsState()
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.translateBy(x: r.origin.x, y: r.origin.y)
        ctx.scaleBy(x: viewScale, y: viewScale)
        for a in annotations { drawAnnotation(a, editor: true) }
        if let d = drawing { drawAnnotation(d, editor: true) }
        Watermark.draw(imageSize: imageSize)
        NSGraphicsContext.restoreGraphicsState()
        // Icon mắt cho từng ô blur
        for a in annotations where a.tool == .blur {
            drawEyeBadge(for: a)
        }
        if loupeEnabled, let m = mouseView, r.contains(m) {
            drawLoupe(at: m)
        }
        if let until = sizeBadgeUntil, until > Date(), let m = mouseView {
            let label: String
            switch tool {
            case .text, .step: label = "Cỡ chữ \(Int(fontSize))"
            case .blur: label = "Blur \(Int(blurLevel))"
            default: label = "Độ dày \(Int(lineWidth))"
            }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: 13),
                .foregroundColor: NSColor.white,
                .backgroundColor: NSColor.black.withAlphaComponent(0.75)
            ]
            (label as NSString).draw(at: CGPoint(x: m.x + 16, y: m.y + 16), withAttributes: attrs)
            let d = max(4, lineWidth * viewScale)
            NSColor.systemBlue.setStroke()
            let circle = NSBezierPath(ovalIn: CGRect(x: m.x - d / 2, y: m.y - d / 2, width: d, height: d))
            circle.lineWidth = 1.5
            circle.stroke()
        }
    }

    private func eyeBadgeRect(for a: Annotation) -> CGRect {
        let vr = CGRect(origin: toView(a.rect.origin),
                        size: CGSize(width: a.rect.width * viewScale, height: a.rect.height * viewScale))
        let d: CGFloat = 24
        return CGRect(x: vr.maxX - d / 2, y: vr.minY - d / 2, width: d, height: d)
    }

    private func drawEyeBadge(for a: Annotation) {
        let b = eyeBadgeRect(for: a)
        NSColor.white.withAlphaComponent(0.95).setFill()
        NSBezierPath(ovalIn: b).fill()
        NSColor.darkGray.setStroke()
        let border = NSBezierPath(ovalIn: b)
        border.lineWidth = 1
        border.stroke()
        // Mắt: hình bầu dục + chấm
        let eye = b.insetBy(dx: 4, dy: 7)
        NSColor.black.setStroke()
        let ep = NSBezierPath(ovalIn: eye)
        ep.lineWidth = 1.4
        ep.stroke()
        NSColor.black.setFill()
        NSBezierPath(ovalIn: CGRect(x: b.midX - 2.5, y: b.midY - 2.5, width: 5, height: 5)).fill()
        if !a.enabled {
            NSColor.systemRed.setStroke()
            let slash = NSBezierPath()
            slash.move(to: CGPoint(x: b.minX + 4, y: b.maxY - 4))
            slash.line(to: CGPoint(x: b.maxX - 4, y: b.minY + 4))
            slash.lineWidth = 2
            slash.stroke()
        }
    }

    private func drawLoupe(at m: CGPoint) {
        if flattenedCache == nil { flattenedCache = renderFlattened(includeWatermark: false) }
        guard let flat = flattenedCache else { return }
        let radius: CGFloat = 75
        let circle = CGRect(x: m.x - radius, y: m.y - radius, width: radius * 2, height: radius * 2)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(ovalIn: circle).addClip()
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.translateBy(x: m.x, y: m.y)
        ctx.scaleBy(x: loupeZoom, y: loupeZoom)
        ctx.translateBy(x: -m.x, y: -m.y)
        flat.draw(in: imageRect)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.setStroke()
        let ring = NSBezierPath(ovalIn: circle)
        ring.lineWidth = 2
        ring.stroke()
        NSColor.black.withAlphaComponent(0.5).setStroke()
        let ring2 = NSBezierPath(ovalIn: circle.insetBy(dx: -1.5, dy: -1.5))
        ring2.lineWidth = 1
        ring2.stroke()
    }

    func drawAnnotation(_ a: Annotation, editor: Bool) {
        switch a.tool {
        case .pen, .highlight:
            guard a.points.count > 1 else { return }
            let path = NSBezierPath()
            path.move(to: a.points[0])
            for p in a.points.dropFirst() { path.line(to: p) }
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            if a.tool == .highlight {
                path.lineWidth = a.width * 4
                a.color.withAlphaComponent(0.35).setStroke()
            } else {
                path.lineWidth = a.width
                a.color.setStroke()
            }
            path.stroke()
        case .arrow:
            guard a.points.count >= 2 else { return }
            let from = a.points[0], to = a.points[a.points.count - 1]
            let path = NSBezierPath()
            path.move(to: from)
            path.line(to: to)
            let angle = atan2(to.y - from.y, to.x - from.x)
            let head = max(14, a.width * 4)
            for da in [CGFloat.pi * 0.82, -CGFloat.pi * 0.82] {
                path.move(to: to)
                path.line(to: CGPoint(x: to.x + head * cos(angle + da),
                                      y: to.y + head * sin(angle + da)))
            }
            path.lineWidth = a.width
            path.lineCapStyle = .round
            a.color.setStroke()
            path.stroke()
        case .rect:
            let path = NSBezierPath(rect: a.rect)
            path.lineWidth = a.width
            a.color.setStroke()
            path.stroke()
        case .blur:
            if a.enabled {
                if let px = pixelated(rect: a.rect, level: a.blurLevel) {
                    NSGraphicsContext.current?.imageInterpolation = .none
                    px.draw(in: a.rect)
                    NSGraphicsContext.current?.imageInterpolation = .high
                } else {
                    NSColor.gray.setFill()
                    a.rect.fill()
                }
            }
            if editor && (!a.label.isEmpty || !a.enabled) {
                NSColor.systemRed.setStroke()
                let path = NSBezierPath(rect: a.rect)
                path.lineWidth = max(1.5, 2 / max(viewScale, 0.01))
                path.setLineDash([6 / max(viewScale, 0.01), 4 / max(viewScale, 0.01)], count: 2, phase: 0)
                path.stroke()
                if !a.label.isEmpty {
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: NSFont.systemFont(ofSize: max(11, 12 / max(viewScale, 0.01)), weight: .semibold),
                        .foregroundColor: NSColor.white,
                        .backgroundColor: NSColor.systemRed.withAlphaComponent(0.85)
                    ]
                    (a.label as NSString).draw(at: CGPoint(x: a.rect.minX, y: a.rect.minY - max(14, 15 / max(viewScale, 0.01))),
                                               withAttributes: attrs)
                }
            }
        case .attention:
            let radius = min(22, min(a.rect.width, a.rect.height) / 4)
            let path = NSBezierPath(roundedRect: a.rect, xRadius: radius, yRadius: radius)
            a.color.withAlphaComponent(0.35).setStroke()
            path.lineWidth = a.width * 3.2
            path.stroke()
            a.color.setStroke()
            path.lineWidth = a.width * 1.8
            path.stroke()
        case .zoom:
            if editor {
                NSColor.systemTeal.setStroke()
                let path = NSBezierPath(rect: a.rect)
                path.lineWidth = max(2, 2 / max(viewScale, 0.01))
                path.setLineDash([8, 6], count: 2, phase: 0)
                path.stroke()
            }
        case .step:
            guard let p = a.points.first else { return }
            let r = max(14, a.fontSize * 0.72)
            let circle = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
            a.color.setFill()
            NSBezierPath(ovalIn: circle).fill()
            NSColor.white.setStroke()
            let ring = NSBezierPath(ovalIn: circle)
            ring.lineWidth = max(2, r * 0.12)
            ring.stroke()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: r * 1.05, weight: .bold),
                .foregroundColor: NSColor.white
            ]
            let ts = (a.text as NSString).size(withAttributes: attrs)
            (a.text as NSString).draw(at: CGPoint(x: p.x - ts.width / 2, y: p.y - ts.height / 2),
                                      withAttributes: attrs)
        case .text:
            guard let p = a.points.first, !a.text.isEmpty else { return }
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.white.withAlphaComponent(0.85)
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.shadowBlurRadius = 2
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: a.fontSize, weight: .bold),
                .foregroundColor: a.color,
                .shadow: shadow
            ]
            (a.text as NSString).draw(at: p, withAttributes: attrs)
        }
    }

    private func pixelated(rect: CGRect, level: CGFloat) -> NSImage? {
        guard let cg = baseImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let clip = rect.intersection(CGRect(origin: .zero, size: imageSize)).integral
        guard clip.width >= 2, clip.height >= 2, let crop = cg.cropping(to: clip) else { return nil }
        let block = max(4, level)
        let smallW = max(1, Int(clip.width / block)), smallH = max(1, Int(clip.height / block))
        let small = NSImage(size: CGSize(width: smallW, height: smallH))
        small.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .medium
        NSImage(cgImage: crop, size: clip.size).draw(in: CGRect(x: 0, y: 0, width: smallW, height: smallH))
        small.unlockFocus()
        return small
    }

    func renderFlattened(includeWatermark: Bool) -> NSImage {
        let out = NSImage(size: imageSize)
        out.lockFocusFlipped(true)
        baseImage.draw(in: CGRect(origin: .zero, size: imageSize))
        for a in annotations { drawAnnotation(a, editor: false) }
        if includeWatermark { Watermark.draw(imageSize: imageSize) }
        out.unlockFocus()
        return out
    }

    // MARK: Chuột / phím
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let vp = convert(event.locationInWindow, from: nil)
        // Bấm icon mắt để che / xem lại ô blur
        for i in annotations.indices.reversed() where annotations[i].tool == .blur {
            if eyeBadgeRect(for: annotations[i]).contains(vp) {
                annotations[i].enabled.toggle()
                refresh()
                onChange?()
                return
            }
        }
        let ip = toImage(vp)
        if tool == .step {
            var a = Annotation(tool: .step)
            a.points = [ip]
            a.color = color
            a.fontSize = fontSize
            a.text = String(annotations.filter { $0.tool == .step }.count + 1)
            annotations.append(a)
            refresh()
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
        drawing = a
    }

    override func mouseDragged(with event: NSEvent) {
        guard var a = drawing, let start = dragStart else { return }
        let ip = toImage(convert(event.locationInWindow, from: nil))
        switch a.tool {
        case .pen, .highlight:
            a.points.append(ip)
        case .arrow:
            a.points = [start, ip]
        case .rect, .blur, .attention:
            a.rect = CGRect(x: min(start.x, ip.x), y: min(start.y, ip.y),
                            width: abs(ip.x - start.x), height: abs(ip.y - start.y))
        case .text, .step, .zoom, .attention:
            break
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
        case .text, .step, .zoom, .attention: ok = false
        }
        if ok {
            annotations.append(a)
            refresh()
            onChange?()
        } else {
            needsDisplay = true
        }
    }

    override func mouseMoved(with event: NSEvent) {
        mouseView = convert(event.locationInWindow, from: nil)
        if loupeEnabled { needsDisplay = true }
    }
    override func mouseExited(with event: NSEvent) {
        mouseView = nil
        needsDisplay = true
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow],
                                       owner: self, userInfo: nil))
    }
    // Cuộn chuột chỉnh kích thước công cụ như Sleekshot:
    // bút/mũi tên/khung = độ dày, chữ/bước = cỡ chữ, blur = mức blur.
    // Giữ ⌃ + cuộn = zoom kính lúp.
    override func scrollWheel(with event: NSEvent) {
        let up = event.scrollingDeltaY > 0
        if event.modifierFlags.contains(.control) {
            loupeZoom = min(6, max(1.5, loupeZoom + (up ? 0.25 : -0.25)))
        } else {
            switch tool {
            case .text, .step:
                fontSize = min(96, max(12, fontSize + (up ? 2 : -2)))
            case .blur:
                blurLevel = min(48, max(4, blurLevel + (up ? 2 : -2)))
            default:
                lineWidth = min(24, max(1, lineWidth + (up ? 1 : -1)))
            }
            mouseView = convert(event.locationInWindow, from: nil)
            sizeBadgeUntil = Date().addingTimeInterval(1.2)
        }
        needsDisplay = true
    }
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "z": onUndo?(); return
            case "c": onCopy?(); return
            default: break
            }
        }
        super.keyDown(with: event)
    }
}

// MARK: - Cửa sổ chỉnh ảnh
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    let canvas: EditorCanvas
    var onClose: ((EditorWindowController) -> Void)?
    private var checklistStack: NSStackView!
    private var statusLabel: NSTextField!
    private var wmToggle: NSButton!
    private var wmOpacitySlider: NSSlider!
    private var wmOpacityValue: NSTextField!
    private var wmSizeSlider: NSSlider!
    private var wmSizeValue: NSTextField!
    private var ocrButton: NSButton!

    init(image: NSImage, imageSize: CGSize) {
        canvas = EditorCanvas(image: image, imageSize: imageSize)
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable],
                           backing: .buffered, defer: false)
        win.title = "VDH Snap — Chỉnh ảnh"
        win.minSize = NSSize(width: 900, height: 560)
        super.init(window: win)
        win.delegate = self
        buildUI()
        canvas.onChange = { [weak self] in self?.rebuildChecklist() }
        canvas.onTextClick = { [weak self] p in self?.promptText(at: p) }
        canvas.onCopy = { [weak self] in self?.copyPNG() }
        canvas.onUndo = { [weak self] in self?.undo() }
        win.center()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func windowWillClose(_ notification: Notification) { onClose?(self) }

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
    private func slider(min: Double, max: Double, value: Double, _ action: Selector) -> NSSlider {
        let s = NSSlider(value: value, minValue: min, maxValue: max, target: self, action: action)
        s.isContinuous = true
        return s
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let W: CGFloat = 1180, H: CGFloat = 760, topH: CGFloat = 100, sideW: CGFloat = 252

        let top = NSView(frame: NSRect(x: 0, y: H - topH, width: W, height: topH))
        top.autoresizingMask = [.width, .minYMargin]
        content.addSubview(top)

        let tools = NSSegmentedControl(labels: ["Bút", "Mũi tên", "Khung", "Highlight", "Blur", "Chữ", "Bước 1-2-3", "Khung chú ý"],
                                       trackingMode: .selectOne, target: self, action: #selector(toolChanged(_:)))
        tools.selectedSegment = 1
        tools.frame = NSRect(x: 12, y: 58, width: 645, height: 28)
        top.addSubview(tools)

        let colorWell = NSColorWell(frame: NSRect(x: 452, y: 58, width: 44, height: 28))
        colorWell.color = .systemRed
        colorWell.target = self
        colorWell.action = #selector(colorChanged(_:))
        top.addSubview(colorWell)

        let undoBtn = button("Hoàn tác (⌘Z)", #selector(undoClicked))
        undoBtn.frame = NSRect(x: 721, y: 58, width: 110, height: 28)
        top.addSubview(undoBtn)

        let loupe = NSButton(checkboxWithTitle: "Kính lúp (⌃ + cuộn chỉnh zoom)", target: self, action: #selector(loupeChanged(_:)))
        loupe.state = .on
        loupe.frame = NSRect(x: 841, y: 60, width: 300, height: 24)
        top.addSubview(loupe)

        // Hàng 2: thanh trượt + nút xuất
        var x: CGFloat = 12
        for (title, minV, maxV, val, sel) in [
            ("Độ dày", 1.0, 16.0, 4.0, #selector(widthChanged(_:))),
            ("Cỡ chữ", 12.0, 72.0, 28.0, #selector(fontChanged(_:))),
            ("Mức blur", 4.0, 40.0, 16.0, #selector(blurChanged(_:)))
        ] as [(String, Double, Double, Double, Selector)] {
            let l = label(title)
            l.frame = NSRect(x: x, y: 18, width: 52, height: 20)
            top.addSubview(l)
            let s = slider(min: minV, max: maxV, value: val, sel)
            s.frame = NSRect(x: x + 54, y: 16, width: 96, height: 24)
            top.addSubview(s)
            x += 162
        }

        ocrButton = button("Tự mờ OCR", #selector(ocrClicked))
        ocrButton.frame = NSRect(x: x + 4, y: 14, width: 110, height: 30)
        top.addSubview(ocrButton)
        let copyBtn = button("COPY ẢNH", #selector(copyClicked))
        copyBtn.frame = NSRect(x: x + 122, y: 14, width: 110, height: 30)
        top.addSubview(copyBtn)
        let saveBtn = button("Lưu PNG", #selector(saveClicked))
        saveBtn.frame = NSRect(x: x + 240, y: 14, width: 100, height: 30)
        top.addSubview(saveBtn)
        let overlayBtn = button("Xuất lớp dấu chìm trong suốt", #selector(overlayClicked))
        overlayBtn.frame = NSRect(x: x + 348, y: 14, width: 220, height: 30)
        top.addSubview(overlayBtn)

        statusLabel = label("Kéo chuột trên ảnh để vẽ. Ô blur bấm icon mắt để xem lại/che lại.")
        statusLabel.frame = NSRect(x: 12, y: 40, width: 900, height: 16)
        statusLabel.textColor = .secondaryLabelColor
        top.addSubview(statusLabel)

        canvas.frame = NSRect(x: 0, y: 0, width: W - sideW, height: H - topH)
        canvas.autoresizingMask = [.width, .height]
        content.addSubview(canvas)

        // Panel phải: danh sách OCR + dấu chìm
        let side = NSView(frame: NSRect(x: W - sideW, y: 0, width: sideW, height: H - topH))
        side.autoresizingMask = [.height, .minXMargin]
        content.addSubview(side)

        let ocrTitle = label("Vùng tự mờ (OCR) — tích = đang che")
        ocrTitle.font = NSFont.boldSystemFont(ofSize: 12)
        ocrTitle.frame = NSRect(x: 12, y: H - topH - 30, width: sideW - 24, height: 20)
        ocrTitle.autoresizingMask = [.minYMargin]
        side.addSubview(ocrTitle)

        let scroll = NSScrollView(frame: NSRect(x: 8, y: 190, width: sideW - 16, height: H - topH - 228))
        scroll.autoresizingMask = [.height, .minYMargin]
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        checklistStack = NSStackView()
        checklistStack.orientation = .vertical
        checklistStack.alignment = .leading
        checklistStack.spacing = 4
        checklistStack.translatesAutoresizingMaskIntoConstraints = false
        let doc = NSView()
        doc.addSubview(checklistStack)
        NSLayoutConstraint.activate([
            checklistStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 6),
            checklistStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -6),
            checklistStack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 6),
            checklistStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -6),
            doc.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -18)
        ])
        scroll.documentView = doc
        side.addSubview(scroll)

        // Dấu chìm
        var y: CGFloat = 158
        let wmTitle = label("Dấu chìm VDH Snap (góc dưới phải)")
        wmTitle.font = NSFont.boldSystemFont(ofSize: 12)
        wmTitle.frame = NSRect(x: 12, y: y, width: sideW - 24, height: 20)
        side.addSubview(wmTitle)
        y -= 28
        wmToggle = NSButton(checkboxWithTitle: "Bật dấu chìm", target: self, action: #selector(wmChanged))
        wmToggle.frame = NSRect(x: 12, y: y, width: 160, height: 22)
        side.addSubview(wmToggle)
        y -= 30
        let opLabel = label("Độ mờ")
        opLabel.frame = NSRect(x: 12, y: y, width: 52, height: 20)
        side.addSubview(opLabel)
        wmOpacitySlider = slider(min: 25, max: 30, value: Settings.watermarkOpacity * 100, #selector(wmChanged))
        wmOpacitySlider.frame = NSRect(x: 66, y: y - 2, width: 118, height: 24)
        side.addSubview(wmOpacitySlider)
        wmOpacityValue = label("")
        wmOpacityValue.frame = NSRect(x: 188, y: y, width: 52, height: 20)
        side.addSubview(wmOpacityValue)
        y -= 30
        let szLabel = label("Kích thước")
        szLabel.frame = NSRect(x: 12, y: y, width: 66, height: 20)
        side.addSubview(szLabel)
        wmSizeSlider = slider(min: 5, max: 8, value: Settings.watermarkSizePercent, #selector(wmChanged))
        wmSizeSlider.frame = NSRect(x: 80, y: y - 2, width: 104, height: 24)
        side.addSubview(wmSizeSlider)
        wmSizeValue = label("")
        wmSizeValue.frame = NSRect(x: 188, y: y, width: 56, height: 20)
        side.addSubview(wmSizeValue)
        y -= 44
        let note = label("Kích thước tính theo % chiều rộng ảnh. Xuất PNG dấu chìm nền trong suốt ở cửa sổ chính hoặc nút “Xuất lớp dấu chìm” phía trên.")
        note.frame = NSRect(x: 12, y: y, width: sideW - 24, height: 44)
        note.lineBreakMode = .byWordWrapping
        note.maximumNumberOfLines = 3
        note.textColor = .secondaryLabelColor
        side.addSubview(note)

        syncWatermarkControls()
        rebuildChecklist()
    }

    private func syncWatermarkControls() {
        wmToggle.state = Settings.watermarkEnabled ? .on : .off
        wmOpacitySlider.doubleValue = Settings.watermarkOpacity * 100
        wmSizeSlider.doubleValue = Settings.watermarkSizePercent
        wmOpacityValue.stringValue = String(format: "%.0f%%", Settings.watermarkOpacity * 100)
        wmSizeValue.stringValue = String(format: "%.1f%%", Settings.watermarkSizePercent)
    }

    @objc private func wmChanged() {
        Settings.watermarkEnabled = wmToggle.state == .on
        Settings.watermarkOpacity = wmOpacitySlider.doubleValue / 100
        Settings.watermarkSizePercent = wmSizeSlider.doubleValue
        syncWatermarkControls()
        canvas.needsDisplay = true
    }
    @objc private func toolChanged(_ sender: NSSegmentedControl) {
        canvas.tool = ToolKind(rawValue: sender.selectedSegment) ?? .arrow
    }
    @objc private func colorChanged(_ sender: NSColorWell) { canvas.color = sender.color }
    @objc private func widthChanged(_ sender: NSSlider) { canvas.lineWidth = CGFloat(sender.doubleValue) }
    @objc private func fontChanged(_ sender: NSSlider) { canvas.fontSize = CGFloat(sender.doubleValue) }
    @objc private func blurChanged(_ sender: NSSlider) { canvas.blurLevel = CGFloat(sender.doubleValue) }
    @objc private func loupeChanged(_ sender: NSButton) {
        canvas.loupeEnabled = sender.state == .on
        canvas.needsDisplay = true
    }
    @objc private func undoClicked() { undo() }
    func undo() {
        if !canvas.annotations.isEmpty {
            canvas.annotations.removeLast()
            canvas.refresh()
            rebuildChecklist()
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
                a.color = canvas.color
                a.fontSize = canvas.fontSize
                canvas.annotations.append(a)
                canvas.refresh()
            }
        }
    }

    @objc private func ocrClicked() {
        ocrButton.isEnabled = false
        statusLabel.stringValue = "Đang quét OCR trên máy (không gửi ảnh lên mạng)…"
        OcrHelper.scan(image: canvas.baseImage) { [weak self] regions in
            guard let self = self else { return }
            self.ocrButton.isEnabled = true
            if regions.isEmpty {
                self.statusLabel.stringValue = "OCR không thấy vùng nhạy cảm nào. Kiểm tra lại bằng mắt trước khi gửi."
                return
            }
            for r in regions {
                var a = Annotation(tool: .blur)
                a.rect = r.rect
                a.blurLevel = self.canvas.blurLevel
                a.label = r.label
                a.ocrText = r.text
                a.enabled = true
                self.canvas.annotations.append(a)
            }
            self.canvas.refresh()
            self.rebuildChecklist()
            self.statusLabel.stringValue = "OCR đề xuất \(regions.count) vùng che. Bỏ tích hoặc bấm icon mắt để xem lại từng vùng."
        }
    }

    private func rebuildChecklist() {
        guard checklistStack != nil else { return }
        for v in checklistStack.arrangedSubviews {
            checklistStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        var any = false
        for (i, a) in canvas.annotations.enumerated() where a.tool == .blur && !a.label.isEmpty {
            any = true
            let title = "\(a.label): \(a.ocrText)"
            let cb = NSButton(checkboxWithTitle: String(title.prefix(34)), target: self,
                              action: #selector(checklistChanged(_:)))
            cb.state = a.enabled ? .on : .off
            cb.tag = i
            cb.toolTip = title
            checklistStack.addArrangedSubview(cb)
        }
        if !any {
            let l = label("Chưa có vùng OCR. Bấm “Tự mờ OCR”.")
            l.textColor = .secondaryLabelColor
            checklistStack.addArrangedSubview(l)
        }
    }
    @objc private func checklistChanged(_ sender: NSButton) {
        let i = sender.tag
        guard canvas.annotations.indices.contains(i) else { return }
        canvas.annotations[i].enabled = sender.state == .on
        canvas.refresh()
    }

    private func confirmExportIfOpenBlur() -> Bool {
        let open = canvas.annotations.filter { $0.tool == .blur && !$0.enabled }.count
        if open == 0 { return true }
        let alert = NSAlert()
        alert.messageText = "Còn \(open) ô blur đang mở mắt (chưa che)"
        alert.informativeText = "Xuất lúc này sẽ lộ nội dung trong các ô đó. Bạn vẫn muốn xuất?"
        alert.addButton(withTitle: "Vẫn xuất")
        alert.addButton(withTitle: "Hủy, quay lại che")
        return alert.runModal() == .alertFirstButtonReturn
    }

    @objc private func copyClicked() { copyPNG() }
    func copyPNG() {
        guard confirmExportIfOpenBlur() else { return }
        let img = canvas.renderFlattened(includeWatermark: true)
        let pb = NSPasteboard.general
        pb.clearContents()
        if let data = Watermark.pngData(from: img) {
            pb.setData(data, forType: .png)
        }
        pb.writeObjects([img])
        statusLabel.stringValue = "Đã copy ảnh PNG. Dán (⌘V) vào Zalo/Telegram/Word để gửi."
    }

    @objc private func saveClicked() {
        guard confirmExportIfOpenBlur() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "VDH-Snap-\(Self.timestamp()).png"
        if panel.runModal() == .OK, let url = panel.url {
            let img = canvas.renderFlattened(includeWatermark: true)
            if let data = Watermark.pngData(from: img) {
                do {
                    try data.write(to: url)
                    statusLabel.stringValue = "Đã lưu: \(url.lastPathComponent)"
                } catch {
                    statusLabel.stringValue = "Lưu lỗi: \(error.localizedDescription)"
                }
            }
        }
    }

    @objc private func overlayClicked() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "VDH-Snap-lop-dau-chim-trong-suot.png"
        panel.message = "PNG nền trong suốt đúng kích thước ảnh, phủ lên ảnh là dấu chìm khớp góc dưới phải."
        if panel.runModal() == .OK, let url = panel.url,
           let data = Watermark.overlayPNGData(imageSize: canvas.imageSize) {
            do {
                try data.write(to: url)
                statusLabel.stringValue = "Đã xuất lớp dấu chìm trong suốt: \(url.lastPathComponent)"
            } catch {
                statusLabel.stringValue = "Xuất lỗi: \(error.localizedDescription)"
            }
        }
    }

    static func timestamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }
}
