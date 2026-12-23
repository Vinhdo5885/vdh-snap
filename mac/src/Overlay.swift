import AppKit
import UniformTypeIdentifiers

// Kiểu Sleekshot: đóng băng màn hình, kéo chọn vùng, thanh công cụ nổi
// ngay dưới vùng chọn, vẽ/chỉnh sửa tại chỗ rồi Copy/Lưu/Ghim/Quay.
final class OverlayController: NSObject {
    var onClose: (() -> Void)?
    var onRecord: ((CGRect) -> Void)? // rect điểm, gốc trên-trái

    private let frozen: CGImage
    private let screenFrame: CGRect
    private var window: NSWindow!
    private var root: OverlayRootView!
    private var canvas: EditorCanvas?
    private var toolbar: NSVisualEffectView?
    private var selection: CGRect? // điểm, gốc dưới-trái (tọa độ view)
    private var stepCounter = 0

    init(frozen: CGImage, screenFrame: CGRect) {
        self.frozen = frozen
        self.screenFrame = screenFrame
        super.init()
    }

    func show(preselectFull: Bool) {
        let win = NSWindow(contentRect: screenFrame, styleMask: [.borderless],
                           backing: .buffered, defer: false)
        win.level = .screenSaver
        win.isOpaque = false
        win.backgroundColor = .clear
        win.sharingType = .none
        root = OverlayRootView(frame: NSRect(origin: .zero, size: screenFrame.size))
        root.frozen = NSImage(cgImage: frozen, size: screenFrame.size)
        root.onSelect = { [weak self] rect in self?.selected(rect) }
        root.onCancel = { [weak self] in self?.close() }
        win.contentView = root
        window = win
        win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder(root)
        NSApp.activate(ignoringOtherApps: true)
        if preselectFull {
            selected(CGRect(origin: .zero, size: screenFrame.size))
        }
    }

    func close() {
        window?.orderOut(nil)
        window = nil
        onClose?()
    }

    private func selected(_ rect: CGRect) {
        selection = rect
        root.selection = rect
        root.needsDisplay = true
        // Cắt ảnh đóng băng theo vùng chọn (pixel)
        let scale = CGFloat(frozen.width) / screenFrame.width
        let px = CGRect(x: rect.minX * scale,
                        y: (screenFrame.height - rect.maxY) * scale,
                        width: rect.width * scale, height: rect.height * scale)
        guard let cropped = frozen.cropping(to: px) else { return }
        let size = CGSize(width: cropped.width, height: cropped.height)
        let img = NSImage(cgImage: cropped, size: size)
        let c = EditorCanvas(image: img, imageSize: size)
        c.loupeEnabled = false
        c.frame = rect
        c.onTextClick = { [weak self] p in self?.promptText(at: p) }
        c.onCopy = { [weak self] in self?.copyClicked() }
        c.onUndo = { [weak self] in self?.undoClicked() }
        canvas?.removeFromSuperview()
        canvas = c
        root.addSubview(c)
        window.makeFirstResponder(c)
        buildToolbar(below: rect)
    }

    private func buildToolbar(below rect: CGRect) {
        toolbar?.removeFromSuperview()
        let bar = NSVisualEffectView()
        bar.material = .hudWindow
        bar.blendingMode = .withinWindow
        bar.state = .active
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 12
        bar.layer?.masksToBounds = true
        let tools = NSSegmentedControl(
            labels: ["Bút", "Mũi tên", "Khung", "Highlight", "Blur", "Chữ", "Bước", "Chú ý"],
            trackingMode: .selectOne, target: self, action: #selector(toolChanged(_:)))
        tools.selectedSegment = 1
        let colorWell = NSColorWell()
        colorWell.color = .systemRed
        colorWell.target = self
        colorWell.action = #selector(colorChanged(_:))
        let ocr = barButton("Tự mờ OCR", #selector(ocrClicked))
        let undo = barButton("Hoàn tác", #selector(undoClicked))
        let record = barButton("Quay vùng", #selector(recordClicked))
        let pin = barButton("Ghim", #selector(pinClicked))
        let copy = barButton("COPY", #selector(copyClicked))
        let save = barButton("Lưu PNG", #selector(saveClicked))
        let closeBtn = barButton("Đóng", #selector(closeClicked))
        let row = NSStackView(views: [tools, colorWell, ocr, undo, record, pin, copy, save, closeBtn])
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -10),
            row.topAnchor.constraint(equalTo: bar.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -8),
            tools.widthAnchor.constraint(equalToConstant: 470),
            colorWell.widthAnchor.constraint(equalToConstant: 40)
        ])
        let barW: CGFloat = 980, barH: CGFloat = 46
        var x = min(max(8, rect.minX), max(8, screenFrame.width - barW - 8))
        var y = rect.minY - barH - 10
        if y < 8 { y = min(rect.maxY + 10, screenFrame.height - barH - 8) }
        if screenFrame.width < barW + 16 { x = 8 }
        bar.frame = NSRect(x: x, y: y, width: min(barW, screenFrame.width - 16), height: barH)
        root.addSubview(bar)
        toolbar = bar
    }

    private func barButton(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        return b
    }

    @objc private func toolChanged(_ sender: NSSegmentedControl) {
        canvas?.tool = ToolKind(rawValue: sender.selectedSegment) ?? .arrow
    }
    @objc private func colorChanged(_ sender: NSColorWell) { canvas?.color = sender.color }
    @objc private func undoClicked() {
        guard let c = canvas, !c.annotations.isEmpty else { return }
        c.annotations.removeLast()
        c.refresh()
    }
    @objc private func closeClicked() { close() }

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
            if !t.isEmpty, let c = canvas {
                var a = Annotation(tool: .text)
                a.points = [p]
                a.text = t
                a.color = c.color
                a.fontSize = c.fontSize
                c.annotations.append(a)
                c.refresh()
            }
        }
    }

    @objc private func ocrClicked() {
        guard let c = canvas else { return }
        OcrHelper.scan(image: c.baseImage) { [weak self] regions in
            guard let self = self, let c = self.canvas else { return }
            for r in regions {
                var a = Annotation(tool: .blur)
                a.rect = r.rect
                a.blurLevel = c.blurLevel
                a.label = r.label
                a.ocrText = r.text
                a.enabled = true
                c.annotations.append(a)
            }
            c.refresh()
        }
    }

    private func confirmOpenBlur() -> Bool {
        guard let c = canvas else { return false }
        let open = c.annotations.filter { $0.tool == .blur && !$0.enabled }.count
        if open == 0 { return true }
        let alert = NSAlert()
        alert.messageText = "Còn \(open) ô blur đang mở mắt (chưa che)"
        alert.informativeText = "Xuất lúc này sẽ lộ nội dung trong các ô đó. Bạn vẫn muốn xuất?"
        alert.addButton(withTitle: "Vẫn xuất")
        alert.addButton(withTitle: "Hủy, quay lại che")
        return alert.runModal() == .alertFirstButtonReturn
    }

    @objc private func copyClicked() {
        guard let c = canvas, confirmOpenBlur() else { return }
        let img = c.renderFlattened(includeWatermark: true)
        let pb = NSPasteboard.general
        pb.clearContents()
        if let data = Watermark.pngData(from: img) { pb.setData(data, forType: .png) }
        pb.writeObjects([img])
        close()
    }

    @objc private func saveClicked() {
        guard let c = canvas, confirmOpenBlur() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "VDH-Snap-\(EditorWindowController.timestamp()).png"
        if panel.runModal() == .OK, let url = panel.url {
            let img = c.renderFlattened(includeWatermark: true)
            if let data = Watermark.pngData(from: img) { try? data.write(to: url) }
            close()
        }
    }

    @objc private func pinClicked() {
        guard let c = canvas, let sel = selection, confirmOpenBlur() else { return }
        let img = c.renderFlattened(includeWatermark: true)
        let pinWin = NSWindow(contentRect: sel, styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        pinWin.title = "VDH Snap — Ghim"
        pinWin.level = .floating
        pinWin.isReleasedWhenClosed = false
        let iv = NSImageView(frame: NSRect(origin: .zero, size: sel.size))
        iv.image = img
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.autoresizingMask = [.width, .height]
        pinWin.contentView = iv
        pinWin.makeKeyAndOrderFront(nil)
        close()
    }

    @objc private func recordClicked() {
        guard let sel = selection else { return }
        let topLeft = CGRect(x: sel.minX, y: screenFrame.height - sel.maxY,
                             width: sel.width, height: sel.height)
        close()
        onRecord?(topLeft)
    }
}

final class OverlayRootView: NSView {
    var frozen: NSImage?
    var selection: CGRect?
    var onSelect: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?
    private var start: CGPoint?
    private var current: CGPoint?

    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        frozen?.draw(in: bounds)
        NSColor.black.withAlphaComponent(0.35).setFill()
        if let sel = selection ?? dragRect() {
            // Làm tối ngoài vùng chọn
            let path = NSBezierPath(rect: bounds)
            path.append(NSBezierPath(rect: sel))
            path.windingRule = .evenOdd
            path.fill()
            NSColor.systemBlue.setStroke()
            let border = NSBezierPath(rect: sel)
            border.lineWidth = 2
            border.stroke()
            let info = "\(Int(sel.width)) × \(Int(sel.height))"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: 13),
                .foregroundColor: NSColor.white,
                .backgroundColor: NSColor.black.withAlphaComponent(0.7)
            ]
            (info as NSString).draw(at: CGPoint(x: sel.minX, y: sel.maxY + 6), withAttributes: attrs)
        } else {
            bounds.fill()
            let info = "Kéo chuột chọn vùng — Esc để hủy"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: 16),
                .foregroundColor: NSColor.white,
                .backgroundColor: NSColor.black.withAlphaComponent(0.7)
            ]
            let size = (info as NSString).size(withAttributes: attrs)
            (info as NSString).draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY),
                                    withAttributes: attrs)
        }
    }

    private func dragRect() -> CGRect? {
        guard let s = start, let c = current else { return nil }
        return CGRect(x: min(s.x, c.x), y: min(s.y, c.y),
                      width: abs(c.x - s.x), height: abs(c.y - s.y))
    }

    override func mouseDown(with event: NSEvent) {
        if selection != nil { return }
        start = convert(event.locationInWindow, from: nil)
        current = start
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        if selection != nil { return }
        current = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        if selection != nil { return }
        guard let r = dragRect(), r.width >= 8, r.height >= 8 else {
            start = nil; current = nil; needsDisplay = true
            return
        }
        start = nil; current = nil
        onSelect?(r)
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?() } else { super.keyDown(with: event) }
    }
}
