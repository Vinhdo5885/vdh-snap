import AppKit
import Carbon
import UniformTypeIdentifiers

// VDH Snap — bản Mac native 0.1-test
// Chụp toàn màn/vùng, chỉnh ảnh, blur + OCR tự mờ, quay MP4, xuất GIF,
// dấu chìm VDH Snap (bật/tắt, mờ 25–30%, rộng 5–8%, góc dưới phải,
// xuất PNG nền trong suốt).

final class RegionSelectorView: NSView {
    var onSelect: ((CGRect?) -> Void)? // rect điểm, gốc trên-trái màn hình chính
    private var start: CGPoint?
    private var current: CGPoint?
    override var acceptsFirstResponder: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()
        if let s = start, let c = current {
            let r = CGRect(x: min(s.x, c.x), y: min(s.y, c.y),
                           width: abs(c.x - s.x), height: abs(c.y - s.y))
            NSGraphicsContext.current?.compositingOperation = .clear
            r.fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.systemBlue.setStroke()
            let path = NSBezierPath(rect: r)
            path.lineWidth = 2
            path.stroke()
            let info = "\(Int(r.width)) × \(Int(r.height)) — thả chuột để chụp, Esc để hủy"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: 14),
                .foregroundColor: NSColor.white,
                .backgroundColor: NSColor.black.withAlphaComponent(0.7)
            ]
            (info as NSString).draw(at: CGPoint(x: r.minX, y: r.maxY + 8), withAttributes: attrs)
        } else {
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
    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        current = start
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard let s = start, let c = current else { onSelect?(nil); return }
        let r = CGRect(x: min(s.x, c.x), y: min(s.y, c.y),
                       width: abs(c.x - s.x), height: abs(c.y - s.y))
        if r.width < 8 || r.height < 8 { onSelect?(nil); return }
        // View gốc dưới-trái -> màn hình gốc trên-trái
        let topLeft = CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height)
        onSelect?(topLeft)
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onSelect?(nil) } else { super.keyDown(with: event) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?
    private var mainWindow: NSWindow!
    private var editors: [EditorWindowController] = []
    private var results: [RecordingResultController] = []
    private var videoEditors: [VideoEditorController] = []
    private let recorder = Recorder()
    private var selectorWindow: NSWindow?
    private var wmToggle: NSButton!
    private var wmOpacitySlider: NSSlider!
    private var wmOpacityValue: NSTextField!
    private var wmSizeSlider: NSSlider!
    private var wmSizeValue: NSTextField!
    private var recordButton: NSButton!
    private var statusLabel: NSTextField!
    private var hotKeyRefs: [EventHotKeyRef?] = []
    private var hotKeyButtons: [Int: NSButton] = [:]
    private var recordingHotKeyId: Int?
    private var hotKeyMonitor: Any?
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var popover: NSPopover?
    private var overlay: OverlayController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        buildMenu()
        buildMainWindow()
        buildStatusItem()
        registerHotKeys()
        recorder.onStateChange = { [weak self] recording in
            self?.recordButton.title = recording ? "Dừng quay (⌘⇧1)" : "Quay toàn màn (⌘⇧1)"
            self?.statusLabel.stringValue = recording
                ? "Đang quay… thanh dừng nổi ở dưới màn hình (không lọt vào khung quay)."
                : "Quay xong."
        }
        recorder.onFinish = { [weak self] url, frames, size, duration in
            guard let self = self else { return }
            let rc = RecordingResultController(mp4URL: url, frames: frames, size: size, duration: duration)
            rc.onClose = { [weak self] c in self?.results.removeAll { $0 === c } }
            rc.onEditVideo = { [weak self] url in self?.openVideoEditor(url: url) }
            self.results.append(rc)
            rc.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        mainWindow.makeKeyAndOrderFront(nil)
        return true
    }

    private func buildMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Giới thiệu VDH Snap", action: #selector(aboutClicked), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Thoát VDH Snap", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        NSApp.mainMenu = mainMenu
    }

    @objc private func aboutClicked() {
        let alert = NSAlert()
        alert.messageText = "VDH Snap 0.8-test (Mac)"
        alert.informativeText = "Chụp/quay màn hình, ghi chú, blur, tự mờ OCR, dấu chìm VDH Snap.\nĐược phát triển bởi VINHDH - VNPT HCM"
        alert.runModal()
    }

    private func label(_ s: String, bold: Bool = false, size: CGFloat = 14) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
        return l
    }
    private func button(_ title: String, _ action: Selector, icon: String? = nil) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        b.font = NSFont.systemFont(ofSize: 15)
        if let icon = icon,
           let img = NSImage(systemSymbolName: icon, accessibilityDescription: title) {
            b.image = img
            b.imagePosition = .imageLeading
        }
        return b
    }

    private func buildMainWindow() {
        let W: CGFloat = 560, H: CGFloat = 840
        let scale: CGFloat = 0.75 // cửa sổ chính bằng 75% kích thước ban đầu
        mainWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: W * scale, height: H * scale),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        mainWindow.title = "VDH Snap — Mac 0.8-test"
        mainWindow.isReleasedWhenClosed = false
        let container = NSView(frame: NSRect(x: 0, y: 0, width: W * scale, height: H * scale))
        container.scaleUnitSquare(to: NSSize(width: scale, height: scale))
        mainWindow.contentView = container
        let content = container

        let title = label("VDH Snap", bold: true, size: 26)
        title.frame = NSRect(x: 24, y: H - 56, width: 300, height: 34)
        content.addSubview(title)
        let sub = label("Chụp màn hình · Quay video · Blur · Tự mờ OCR · Dấu chìm")
        sub.textColor = .secondaryLabelColor
        sub.frame = NSRect(x: 24, y: H - 82, width: 512, height: 20)
        content.addSubview(sub)

        var y = H - 140
        // 2 hàng × 2 cột: hàng chụp, hàng quay
        let capFull = button("Chụp toàn màn (⌃⇧1)", #selector(captureFullClicked), icon: "camera.fill")
        capFull.frame = NSRect(x: 24, y: y, width: 250, height: 48)
        content.addSubview(capFull)
        let capRegion = button("Chụp vùng (⌃⇧2)", #selector(captureRegionClicked), icon: "camera.viewfinder")
        capRegion.frame = NSRect(x: 286, y: y, width: 250, height: 48)
        content.addSubview(capRegion)
        y -= 60
        recordButton = button("Quay toàn màn (⌘⇧1)", #selector(recordFullClicked), icon: "record.circle.fill")
        recordButton.frame = NSRect(x: 24, y: y, width: 250, height: 48)
        content.addSubview(recordButton)
        let recordRegion = button("Quay vùng (⌘⇧2)", #selector(recordRegionClicked), icon: "video.fill")
        recordRegion.frame = NSRect(x: 286, y: y, width: 250, height: 48)
        content.addSubview(recordRegion)
        y -= 60
        let openBtn = button("Mở ảnh có sẵn để chỉnh / đóng dấu chìm…", #selector(openImageClicked))
        openBtn.frame = NSRect(x: 24, y: y, width: 512, height: 40)
        content.addSubview(openBtn)
        y -= 52
        let openVideoBtn = button("Mở video để chỉnh sửa / blur…", #selector(openVideoClicked))
        openVideoBtn.frame = NSRect(x: 24, y: y, width: 512, height: 40)
        content.addSubview(openVideoBtn)

        y -= 44
        let wmTitle = label("Dấu chìm VDH Snap — góc dưới bên phải", bold: true, size: 16)
        wmTitle.frame = NSRect(x: 24, y: y, width: 512, height: 22)
        content.addSubview(wmTitle)
        y -= 34
        wmToggle = NSButton(checkboxWithTitle: "Bật dấu chìm (áp cho ảnh chụp, MP4, GIF)",
                            target: self, action: #selector(wmChanged))
        wmToggle.frame = NSRect(x: 24, y: y, width: 420, height: 24)
        content.addSubview(wmToggle)
        y -= 36
        let opLabel = label("Độ mờ")
        opLabel.frame = NSRect(x: 24, y: y, width: 70, height: 22)
        content.addSubview(opLabel)
        wmOpacitySlider = NSSlider(value: Settings.watermarkOpacity * 100, minValue: 25, maxValue: 30,
                                   target: self, action: #selector(wmChanged))
        wmOpacitySlider.isContinuous = true
        wmOpacitySlider.frame = NSRect(x: 98, y: y - 2, width: 340, height: 26)
        content.addSubview(wmOpacitySlider)
        wmOpacityValue = label("")
        wmOpacityValue.frame = NSRect(x: 448, y: y, width: 80, height: 22)
        content.addSubview(wmOpacityValue)
        y -= 36
        let szLabel = label("Kích thước")
        szLabel.frame = NSRect(x: 24, y: y, width: 84, height: 22)
        content.addSubview(szLabel)
        wmSizeSlider = NSSlider(value: Settings.watermarkSizePercent, minValue: 5, maxValue: 8,
                                target: self, action: #selector(wmChanged))
        wmSizeSlider.isContinuous = true
        wmSizeSlider.frame = NSRect(x: 112, y: y - 2, width: 326, height: 26)
        content.addSubview(wmSizeSlider)
        wmSizeValue = label("")
        wmSizeValue.frame = NSRect(x: 448, y: y, width: 88, height: 22)
        content.addSubview(wmSizeValue)
        y -= 30
        let wmNote = label("Độ mờ 25–30% · Kích thước 5–8% chiều rộng ảnh")
        wmNote.textColor = .secondaryLabelColor
        wmNote.frame = NSRect(x: 24, y: y, width: 512, height: 20)
        content.addSubview(wmNote)
        y -= 48
        let exportWm = button("Xuất dấu chìm PNG nền trong suốt…", #selector(exportWatermarkClicked))
        exportWm.frame = NSRect(x: 24, y: y, width: 512, height: 38)
        content.addSubview(exportWm)

        y -= 44
        let hkTitle = label("Phím tắt — bấm vào nút rồi bấm tổ hợp phím mới", bold: true, size: 16)
        hkTitle.frame = NSRect(x: 24, y: y, width: 512, height: 22)
        content.addSubview(hkTitle)
        for (id, name) in [(1, "Chụp toàn màn"), (2, "Chụp vùng"), (3, "Quay toàn màn"),
                           (4, "Quay vùng"), (6, "Chụp/Quay (kéo vùng)")] {
            y -= 40
            let l = label(name)
            l.frame = NSRect(x: 24, y: y + 4, width: 220, height: 22)
            content.addSubview(l)
            let b = NSButton(title: hotKeyName(id), target: self,
                             action: #selector(recordHotKeyClicked(_:)))
            b.bezelStyle = .rounded
            b.tag = id
            b.frame = NSRect(x: 256, y: y, width: 200, height: 32)
            content.addSubview(b)
            hotKeyButtons[id] = b
        }

        y -= 52
        let permBtn = button("Cấp quyền Ghi màn hình (Screen Recording)…", #selector(permissionClicked))
        permBtn.frame = NSRect(x: 24, y: y, width: 512, height: 36)
        content.addSubview(permBtn)

        statusLabel = label("Lần đầu chụp/quay, macOS sẽ hỏi quyền Ghi màn hình — bấm Cho phép, rồi chụp lại.")
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 2
        statusLabel.frame = NSRect(x: 24, y: 16, width: 512, height: 36)
        content.addSubview(statusLabel)

        syncWatermarkControls()
        mainWindow.center()
        // Kiểu Sleekshot: app nằm trên thanh menu, cửa sổ chính là Cài đặt
        statusLabel.stringValue = "VDH Snap ở thanh menu phía trên. ⌃⇧1 chụp toàn màn · ⌃⇧2 chụp vùng · ⌘⇧1 quay toàn màn · ⌘⇧2 quay vùng."
    }

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = item.button {
            btn.image = NSImage(systemSymbolName: "camera.viewfinder",
                                accessibilityDescription: "VDH Snap")
            btn.toolTip = "VDH Snap"
        }
        let menu = NSMenu()
        func addMenuItem(_ title: String, _ action: Selector, _ key: String = "") {
            let mi = NSMenuItem(title: title, action: action, keyEquivalent: key)
            mi.target = self
            menu.addItem(mi)
        }
        addMenuItem("Chụp toàn màn hình (⌃⇧1)", #selector(captureFullClicked))
        addMenuItem("Chụp / Quay vùng chọn (⌃⇧2 · F13)", #selector(captureRegionClicked))
        menu.addItem(.separator())
        addMenuItem("Quay toàn màn hình (⌘⇧1)", #selector(recordFullClicked))
        addMenuItem("Quay vùng chọn (⌘⇧2)", #selector(recordRegionClicked))
        menu.addItem(.separator())
        addMenuItem("Mở ảnh có sẵn…", #selector(openImageClicked))
        addMenuItem("Mở video chỉnh sửa / blur…", #selector(openVideoClicked))
        menu.addItem(.separator())
        addMenuItem("Cài đặt VDH Snap…", #selector(settingsClicked), ",")
        addMenuItem("Giới thiệu VDH Snap", #selector(aboutClicked))
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Thoát VDH Snap",
                              action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
        statusMenu = menu
        if let btn = item.button {
            btn.target = self
            btn.action = #selector(statusItemClicked)
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        applyTheme()
    }

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            statusItem?.menu = statusMenu
            statusItem?.button?.performClick(nil)
            statusItem?.menu = nil
            return
        }
        togglePopover()
    }
    private func togglePopover() {
        if let pop = popover, pop.isShown { pop.close(); return }
        let pop = NSPopover()
        pop.behavior = .transient
        let vc = NSViewController()
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 560))
        var y: CGFloat = 500
        func addButton(_ title: String, _ action: Selector) {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            b.alignment = .left
            b.frame = NSRect(x: 16, y: y, width: 268, height: 38)
            view.addSubview(b)
            y -= 46
        }
        let title = NSTextField(labelWithString: "VDH Snap")
        title.font = .boldSystemFont(ofSize: 17)
        title.frame = NSRect(x: 16, y: 522, width: 268, height: 26)
        view.addSubview(title)
        addButton("✂️  Chụp vùng chọn", #selector(captureRegionClicked))
        addButton("📷  Chụp toàn màn hình", #selector(captureFullClicked))
        addButton("🪟  Chụp cửa sổ (kéo vùng)", #selector(captureRegionClicked))
        addButton("⏱️  Chụp hẹn giờ 3 giây", #selector(captureTimerClicked))
        addButton("🎬  Quay vùng chọn", #selector(recordRegionClicked))
        addButton("🖍️  Chỉnh ảnh / OCR tự mờ", #selector(openImageClicked))
        addButton("🎞️  Chỉnh sửa video / blur", #selector(openVideoClicked))
        addButton("🗂️  Thư viện ảnh/video", #selector(openLibraryClicked))
        addButton("💧  Dấu chìm / Phím tắt / Thiết lập", #selector(settingsClicked))
        let theme = NSSegmentedControl(labels: ["Tự động", "Sáng", "Tối"],
            trackingMode: .selectOne, target: self, action: #selector(themeChanged(_:)))
        theme.frame = NSRect(x: 16, y: y - 6, width: 268, height: 30)
        theme.selectedSegment = ["auto", "light", "dark"].firstIndex(
            of: UserDefaults.standard.string(forKey: "theme") ?? "auto") ?? 0
        view.addSubview(theme)
        vc.view = view
        pop.contentViewController = vc
        pop.contentSize = NSSize(width: 300, height: 560)
        popover = pop
        if let btn = statusItem?.button {
            pop.show(relativeTo: btn.bounds, of: btn, preferredEdge: .minY)
        }
    }
    @objc private func captureTimerClicked() {
        popover?.close()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.captureFullClicked()
        }
    }
    @objc private func openLibraryClicked() {
        popover?.close()
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Pictures/VDH Snap")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }
    @objc private func themeChanged(_ sender: NSSegmentedControl) {
        UserDefaults.standard.set(["auto", "light", "dark"][sender.selectedSegment],
                                  forKey: "theme")
        applyTheme()
    }
    private func applyTheme() {
        switch UserDefaults.standard.string(forKey: "theme") ?? "auto" {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    @objc private func settingsClicked() {
        mainWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func syncWatermarkControls() {
        wmToggle.state = Settings.watermarkEnabled ? .on : .off
        wmOpacitySlider.doubleValue = Settings.watermarkOpacity * 100
        wmSizeSlider.doubleValue = Settings.watermarkSizePercent
        wmOpacityValue.stringValue = String(format: "%.0f%%", Settings.watermarkOpacity * 100)
        wmSizeValue.stringValue = String(format: "%.1f%% rộng", Settings.watermarkSizePercent)
    }
    @objc private func wmChanged() {
        Settings.watermarkEnabled = wmToggle.state == .on
        Settings.watermarkOpacity = wmOpacitySlider.doubleValue / 100
        Settings.watermarkSizePercent = wmSizeSlider.doubleValue
        syncWatermarkControls()
    }

    @objc private func exportWatermarkClicked() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "VDH-Snap-dau-chim-trong-suot.png"
        panel.message = "PNG nền trong suốt, độ mờ theo thanh trượt, để ghép lên ảnh khác."
        if panel.runModal() == .OK, let url = panel.url,
           let data = Watermark.transparentPNGData() {
            do {
                try data.write(to: url)
                statusLabel.stringValue = "Đã xuất dấu chìm PNG trong suốt: \(url.lastPathComponent)"
            } catch {
                statusLabel.stringValue = "Xuất lỗi: \(error.localizedDescription)"
            }
        }
    }

    @objc private func permissionClicked() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        statusLabel.stringValue = "Trong Cài đặt hệ thống → Quyền riêng tư & Bảo mật → Ghi màn hình: bật VDH Snap, rồi thoát và mở lại app."
    }

    // MARK: Chụp
    @objc private func captureFullClicked() { startOverlay(preselectFull: true) }
    @objc private func captureRegionClicked() { startOverlay(preselectFull: false) }

    private func startOverlay(preselectFull: Bool) {
        overlay?.close()
        overlay = nil
        Task { @MainActor in
            guard await ensurePermission() else {
                mainWindow.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            mainWindow.orderOut(nil)
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let screen = NSScreen.main,
                  let frozen = await ScreenCapture.capture(region: nil) else {
                mainWindow.makeKeyAndOrderFront(nil)
                statusLabel.stringValue = "Chụp không được — kiểm tra quyền Ghi màn hình rồi thử lại."
                return
            }
            let ov = OverlayController(frozen: frozen, screenFrame: screen.frame)
            ov.onClose = { [weak self] in self?.overlay = nil }
            ov.onRecord = { [weak self] rect in self?.startRecording(region: rect) }
            overlay = ov
            ov.show(preselectFull: preselectFull)
        }
    }
    @objc private func recordFullClicked() {
        if recorder.isRecording { recorder.stop() } else { startRecording(region: nil) }
    }
    @objc private func recordRegionClicked() {
        if recorder.isRecording { recorder.stop(); return }
        selectRegion { [weak self] rect in
            if let rect = rect { self?.startRecording(region: rect) }
        }
    }

    private func startRecording(region: CGRect?) {
        Task { @MainActor in
            guard await ensurePermission() else {
                mainWindow.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            mainWindow.orderOut(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.recorder.start(region: region)
            }
        }
    }

    private func ensurePermission() async -> Bool {
        if ScreenCapture.hasPermission { return true }
        ScreenCapture.requestPermission()
        statusLabel.stringValue = "Chưa có quyền Ghi màn hình. Bấm Cho phép ở hộp thoại của macOS, hoặc bật VDH Snap trong Cài đặt hệ thống → Quyền riêng tư & Bảo mật → Ghi màn hình, rồi thoát và mở lại app."
        let alert = NSAlert()
        alert.messageText = "VDH Snap cần quyền Ghi màn hình"
        alert.informativeText = "Bấm Cho phép ở hộp thoại của macOS. Nếu không thấy hộp thoại: mở Cài đặt hệ thống → Quyền riêng tư & Bảo mật → Ghi màn hình, bật VDH Snap, rồi thoát và mở lại app."
        alert.addButton(withTitle: "Mở Cài đặt hệ thống")
        alert.addButton(withTitle: "Đóng")
        if alert.runModal() == .alertFirstButtonReturn { permissionClicked() }
        return false
    }

    private func capture(region: CGRect?) {
        // Kiểm tra quyền khi cửa sổ chính còn hiện, tránh hộp thoại bị ẩn làm app như bị đơ
        Task { @MainActor in
            guard await ensurePermission() else {
                mainWindow.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            mainWindow.orderOut(nil)
            performCapture(region: region)
        }
    }

    private func performCapture(region: CGRect?) {
        for e in editors { e.window?.orderOut(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self = self else { return }
            Task { @MainActor in
                let shot = await ScreenCapture.capture(region: region)
                self.mainWindow.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                for e in self.editors { e.window?.orderFront(nil) }
                guard let cg = shot else {
                    self.statusLabel.stringValue = "Chụp không được — kiểm tra quyền Ghi màn hình rồi thử lại."
                    return
                }
                let size = CGSize(width: cg.width, height: cg.height)
                let img = NSImage(cgImage: cg, size: size)
                self.openEditor(image: img, size: size)
            }
        }
    }

    @objc private func openImageClicked() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .gif, .bmp]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url, let img = NSImage(contentsOf: url) {
            var size = img.size
            if let rep = img.representations.first {
                size = CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
            }
            img.size = size
            openEditor(image: img, size: size)
        }
    }

    @objc private func openVideoClicked() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, .movie]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            openVideoEditor(url: url)
        }
    }

    private func openVideoEditor(url: URL) {
        let editor = VideoEditorController(url: url)
        editor.onClose = { [weak self] e in self?.videoEditors.removeAll { $0 === e } }
        videoEditors.append(editor)
        editor.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func openEditor(image: NSImage, size: CGSize) {
        let editor = EditorWindowController(image: image, imageSize: size)
        editor.onClose = { [weak self] e in self?.editors.removeAll { $0 === e } }
        editors.append(editor)
        editor.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func selectRegion(completion: @escaping (CGRect?) -> Void) {
        guard let screen = NSScreen.main else { completion(nil); return }
        mainWindow.orderOut(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self = self else { return }
            let win = NSWindow(contentRect: screen.frame, styleMask: [.borderless],
                               backing: .buffered, defer: false)
            win.level = .screenSaver
            win.isOpaque = false
            win.backgroundColor = .clear
            win.sharingType = .none
            let view = RegionSelectorView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.onSelect = { [weak self] rect in
                self?.selectorWindow?.orderOut(nil)
                self?.selectorWindow = nil
                // Hiện lại cửa sổ chính trước khi kiểm tra quyền/chụp,
                // tránh hộp thoại quyền bị ẩn làm app như bị đơ
                self?.mainWindow.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                completion(rect)
            }
            win.contentView = view
            self.selectorWindow = win
            win.makeKeyAndOrderFront(nil)
            win.makeFirstResponder(view)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func hotKeyDefault(_ id: Int) -> (UInt32, UInt32) {
        switch id {
        case 1: return (UInt32(kVK_ANSI_1), UInt32(controlKey | shiftKey))
        case 2: return (UInt32(kVK_ANSI_2), UInt32(controlKey | shiftKey))
        case 3: return (UInt32(kVK_ANSI_1), UInt32(cmdKey | shiftKey))
        case 4: return (UInt32(kVK_ANSI_2), UInt32(cmdKey | shiftKey))
        case 5: return (UInt32(kVK_F13), 0)
        default: return (UInt32(kVK_ANSI_3), UInt32(controlKey | shiftKey))
        }
    }
    private func hotKeyValue(_ id: Int) -> (UInt32, UInt32) {
        let d = UserDefaults.standard
        if d.object(forKey: "hk\(id)Code") != nil {
            return (UInt32(d.integer(forKey: "hk\(id)Code")),
                    UInt32(d.integer(forKey: "hk\(id)Mods")))
        }
        return hotKeyDefault(id)
    }
    private func hotKeyName(_ id: Int) -> String {
        let (code, mods) = hotKeyValue(id)
        var name = ""
        if mods & UInt32(controlKey) != 0 { name += "⌃" }
        if mods & UInt32(optionKey) != 0 { name += "⌥" }
        if mods & UInt32(shiftKey) != 0 { name += "⇧" }
        if mods & UInt32(cmdKey) != 0 { name += "⌘" }
        let keyNames: [UInt32: String] = [
            UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2", UInt32(kVK_ANSI_3): "3",
            UInt32(kVK_ANSI_4): "4", UInt32(kVK_ANSI_5): "5", UInt32(kVK_F13): "F13",
            UInt32(kVK_Space): "Space", UInt32(kVK_Return): "↩"
        ]
        return name + (keyNames[code] ?? "Phím \(code)")
    }
    @objc private func recordHotKeyClicked(_ sender: NSButton) {
        recordingHotKeyId = sender.tag
        sender.title = "Bấm tổ hợp phím…"
        if let m = hotKeyMonitor { NSEvent.removeMonitor(m) }
        hotKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, let id = self.recordingHotKeyId else { return event }
            var mods: UInt32 = 0
            if event.modifierFlags.contains(.control) { mods |= UInt32(controlKey) }
            if event.modifierFlags.contains(.option) { mods |= UInt32(optionKey) }
            if event.modifierFlags.contains(.shift) { mods |= UInt32(shiftKey) }
            if event.modifierFlags.contains(.command) { mods |= UInt32(cmdKey) }
            let d = UserDefaults.standard
            d.set(Int(event.keyCode), forKey: "hk\(id)Code")
            d.set(Int(mods), forKey: "hk\(id)Mods")
            self.recordingHotKeyId = nil
            if let m = self.hotKeyMonitor { NSEvent.removeMonitor(m); self.hotKeyMonitor = nil }
            self.registerHotKeys()
            self.hotKeyButtons[id]?.title = self.hotKeyName(id)
            return nil
        }
    }

    // MARK: Phím tắt toàn cục: ⌃⇧1/2 chụp, ⌘⇧1/2 quay
    private var hotKeyHandlerInstalled = false
    private func registerHotKeys() {
        for ref in hotKeyRefs { if let ref = ref { UnregisterEventHotKey(ref) } }
        hotKeyRefs.removeAll()
        if !hotKeyHandlerInstalled {
        hotKeyHandlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject),
                              EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            DispatchQueue.main.async {
                switch hotKeyID.id {
                case 1: AppDelegate.shared?.capture(region: nil)
                case 2: AppDelegate.shared?.captureRegionClicked()
                case 3: AppDelegate.shared?.recordFullClicked()
                case 4: AppDelegate.shared?.recordRegionClicked()
                case 5, 6: AppDelegate.shared?.captureRegionClicked()
                default: break
                }
            }
            return noErr
        }, 1, &spec, nil, nil)
        }

        let signature: OSType = 0x5644_4853 // 'VDHS'
        let keys: [(UInt32, UInt32, UInt32, String)] = [1, 2, 3, 4, 5, 6].map { id in
            let (code, mods) = hotKeyValue(id)
            return (UInt32(id), code, mods, hotKeyName(id))
        }
        for (id, code, mods, name) in keys {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(code, mods,
                                EventHotKeyID(signature: signature, id: id),
                                GetApplicationEventTarget(), 0, &ref)
            if status != noErr {
                statusLabel.stringValue = "Phím tắt \(name) bị ứng dụng khác chiếm, dùng nút bấm trên cửa sổ chính."
            }
            hotKeyRefs.append(ref)
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
