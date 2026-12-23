import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

// Quay MP4 H.264 15 FPS (tối đa 1920x1080), zoom theo chuột 2x,
// Highlight con trỏ + vòng click, thanh dừng nổi không lọt vào khung quay,
// giữ 75 giây khung gần nhất để xuất GIF. Dấu chìm áp theo cài đặt.
final class Recorder: NSObject {
    var onFinish: ((URL, [(time: Double, jpeg: Data)], CGSize, Double) -> Void)?
    var onStateChange: ((Bool) -> Void)?

    private(set) var isRecording = false
    private var timer: Timer?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var outputURL: URL?
    private var frameIndex: Int64 = 0
    private var startDate = Date()
    private var regionPoints: CGRect = .zero // vùng quay, tọa độ điểm gốc trên-trái màn hình chính
    private var outputSize: CGSize = .zero
    private var zoomEnabled = false
    private var zoomCenter: CGPoint = .zero // điểm, gốc trên-trái
    private var gifFrames: [(time: Double, jpeg: Data)] = []
    private var wasMouseDown = false
    private var clickRings: [(point: CGPoint, time: Double)] = [] // điểm màn hình gốc trên-trái
    private var stopBar: NSPanel?
    private var timeLabel: NSTextField?
    private var zoomButton: NSButton?
    private var watermarkOverlay: CGImage?
    private var captureInFlight = false

    private var displayID: CGDirectDisplayID { CGMainDisplayID() }
    private var displayBounds: CGRect { CGDisplayBounds(displayID) } // điểm, gốc trên-trái

    func start(region: CGRect?) {
        guard !isRecording else { return }
        let bounds = displayBounds
        regionPoints = region ?? bounds
        // Kích thước xuất: px thật (Retina x2) nhưng trần 1920x1080, số chẵn
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        var w = regionPoints.width * scale
        var h = regionPoints.height * scale
        let cap = min(1.0, min(1920 / w, 1080 / h))
        w = floor(w * cap / 2) * 2
        h = floor(h * cap / 2) * 2
        outputSize = CGSize(width: max(64, w), height: max(64, h))
        zoomCenter = CGPoint(x: regionPoints.midX, y: regionPoints.midY)
        zoomEnabled = false
        gifFrames = []
        clickRings = []
        frameIndex = 0
        wasMouseDown = false

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("VDH-Snap-quay-\(EditorWindowController.timestamp()).mp4")
        outputURL = url
        do {
            let wr = try AVAssetWriter(outputURL: url, fileType: .mp4)
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(outputSize.width),
                AVVideoHeightKey: Int(outputSize.height),
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 6_000_000,
                    AVVideoExpectedSourceFrameRateKey: 15
                ]
            ]
            let inp = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            inp.expectsMediaDataInRealTime = true
            let ad = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: inp,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: Int(outputSize.width),
                    kCVPixelBufferHeightKey as String: Int(outputSize.height)
                ])
            guard wr.canAdd(inp) else { throw NSError(domain: "VDHSnap", code: 1) }
            wr.add(inp)
            guard wr.startWriting() else { throw wr.error ?? NSError(domain: "VDHSnap", code: 2) }
            wr.startSession(atSourceTime: .zero)
            writer = wr
            input = inp
            adaptor = ad
        } catch {
            let alert = NSAlert()
            alert.messageText = "Không bắt đầu quay được"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return
        }

        if let overlay = Watermark.overlayImage(imageSize: outputSize) {
            watermarkOverlay = overlay.cgImage(forProposedRect: nil, context: nil, hints: nil)
        } else {
            watermarkOverlay = nil
        }

        isRecording = true
        startDate = Date()
        showStopBar()
        onStateChange?(true)
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
            self?.captureFrame()
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    func stop() {
        guard isRecording else { return }
        isRecording = false
        timer?.invalidate()
        timer = nil
        stopBar?.orderOut(nil)
        stopBar = nil
        onStateChange?(false)
        let duration = Date().timeIntervalSince(startDate)
        let frames = gifFrames
        let size = outputSize
        guard let wr = writer, let inp = input, let url = outputURL else { return }
        inp.markAsFinished()
        wr.finishWriting { [weak self] in
            DispatchQueue.main.async {
                self?.onFinish?(url, frames, size, duration)
            }
        }
        writer = nil
        input = nil
        adaptor = nil
    }

    private func mouseTopLeft() -> CGPoint {
        let m = NSEvent.mouseLocation // gốc dưới-trái màn hình chính
        let b = displayBounds
        return CGPoint(x: m.x - b.origin.x, y: b.height - (m.y - b.origin.y))
    }

    private func captureFrame() {
        let elapsed = Date().timeIntervalSince(startDate)
        timeLabel?.stringValue = String(format: "● Đang quay %02d:%02d",
                                        Int(elapsed) / 60, Int(elapsed) % 60)
        let mouse = mouseTopLeft()
        // Vòng click: phát hiện nhấn chuột trái
        let down = (NSEvent.pressedMouseButtons & 1) != 0
        if down && !wasMouseDown {
            clickRings.append((mouse, elapsed))
        }
        wasMouseDown = down
        clickRings.removeAll { elapsed - $0.time > 0.6 }

        // Vùng chụp khung này (zoom 2x theo chuột nếu bật)
        var captureRect = regionPoints
        if zoomEnabled {
            zoomCenter.x += (mouse.x - zoomCenter.x) * 0.18
            zoomCenter.y += (mouse.y - zoomCenter.y) * 0.18
            let zw = regionPoints.width / 2, zh = regionPoints.height / 2
            var zx = zoomCenter.x - zw / 2, zy = zoomCenter.y - zh / 2
            zx = min(max(zx, regionPoints.minX), regionPoints.maxX - zw)
            zy = min(max(zy, regionPoints.minY), regionPoints.maxY - zh)
            captureRect = CGRect(x: zx, y: zy, width: zw, height: zh)
        }

        guard !captureInFlight else { return }
        captureInFlight = true
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            let shot = await ScreenCapture.capture(region: captureRect)
            self.captureInFlight = false
            guard self.isRecording, let shot = shot else { return }
            self.writeFrame(shot: shot, captureRect: captureRect, mouse: mouse, elapsed: elapsed)
        }
    }

    private func writeFrame(shot: CGImage, captureRect: CGRect, mouse: CGPoint, elapsed: Double) {
        guard let frame = composeFrame(shot: shot, captureRect: captureRect,
                                       mouse: mouse, elapsed: elapsed) else { return }

        // Ghi MP4
        if let adaptor = adaptor, let input = input, input.isReadyForMoreMediaData,
           let pool = adaptor.pixelBufferPool {
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            if let pb = pb {
                CVPixelBufferLockBaseAddress(pb, [])
                if let base = CVPixelBufferGetBaseAddress(pb) {
                    let bpr = CVPixelBufferGetBytesPerRow(pb)
                    if let ctx = CGContext(data: base, width: Int(outputSize.width),
                                           height: Int(outputSize.height), bitsPerComponent: 8,
                                           bytesPerRow: bpr, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                               | CGBitmapInfo.byteOrder32Little.rawValue) {
                        ctx.translateBy(x: 0, y: outputSize.height)
                        ctx.scaleBy(x: 1, y: -1)
                        ctx.draw(frame, in: CGRect(origin: .zero, size: outputSize))
                    }
                }
                CVPixelBufferUnlockBaseAddress(pb, [])
                let pts = CMTime(value: frameIndex * 40, timescale: 600) // 15 FPS
                adaptor.append(pb, withPresentationTime: pts)
            }
        }
        frameIndex += 1

        // Giữ khung cho GIF (75 giây gần nhất, rộng tối đa 854)
        let gifW = min(854, outputSize.width)
        let gifH = outputSize.height * gifW / outputSize.width
        let thumb = NSImage(size: CGSize(width: gifW, height: gifH))
        thumb.lockFocus()
        NSImage(cgImage: frame, size: outputSize).draw(in: CGRect(x: 0, y: 0, width: gifW, height: gifH))
        thumb.unlockFocus()
        if let tiff = thumb.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.65]) {
            gifFrames.append((elapsed, jpeg))
            while let first = gifFrames.first, elapsed - first.time > 75 {
                gifFrames.removeFirst()
            }
        }
    }

    private func composeFrame(shot: CGImage, captureRect: CGRect, mouse: CGPoint, elapsed: Double) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: Int(outputSize.width), height: Int(outputSize.height),
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: outputSize.height)
        ctx.scaleBy(x: 1, y: -1) // từ đây tọa độ gốc trên-trái
        ctx.interpolationQuality = .high
        ctx.draw(shot, in: CGRect(origin: .zero, size: outputSize))

        func toOutput(_ p: CGPoint) -> CGPoint {
            CGPoint(x: (p.x - captureRect.minX) / captureRect.width * outputSize.width,
                    y: (p.y - captureRect.minY) / captureRect.height * outputSize.height)
        }
        // Highlight con trỏ
        let mp = toOutput(mouse)
        if mp.x >= -40 && mp.y >= -40 && mp.x <= outputSize.width + 40 && mp.y <= outputSize.height + 40 {
            ctx.setFillColor(NSColor.systemYellow.withAlphaComponent(0.35).cgColor)
            ctx.fillEllipse(in: CGRect(x: mp.x - 26, y: mp.y - 26, width: 52, height: 52))
            ctx.setStrokeColor(NSColor.systemYellow.withAlphaComponent(0.8).cgColor)
            ctx.setLineWidth(2)
            ctx.strokeEllipse(in: CGRect(x: mp.x - 26, y: mp.y - 26, width: 52, height: 52))
        }
        // Vòng click lan ra
        for ring in clickRings {
            let t = (elapsed - ring.time) / 0.6
            let r = 12 + 44 * t
            let p = toOutput(ring.point)
            ctx.setStrokeColor(NSColor.systemRed.withAlphaComponent(CGFloat(0.9 * (1 - t))).cgColor)
            ctx.setLineWidth(3.5)
            ctx.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        }
        // Dấu chìm
        if let overlay = watermarkOverlay {
            ctx.draw(overlay, in: CGRect(origin: .zero, size: outputSize))
        }
        return ctx.makeImage()
    }

    private func showStopBar() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 430, height: 52),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.sharingType = .none // thanh dừng không lọt vào khung quay
        panel.hasShadow = true
        let bg = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 430, height: 52))
        bg.material = .hudWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 14
        panel.contentView = bg

        timeLabel = NSTextField(labelWithString: "● Đang quay 00:00")
        timeLabel?.font = NSFont.boldSystemFont(ofSize: 14)
        timeLabel?.textColor = .systemRed
        timeLabel?.frame = NSRect(x: 16, y: 16, width: 150, height: 22)
        bg.addSubview(timeLabel!)

        zoomButton = NSButton(title: "Zoom theo chuột: Tắt", target: self, action: #selector(toggleZoom))
        zoomButton?.bezelStyle = .rounded
        zoomButton?.frame = NSRect(x: 168, y: 12, width: 150, height: 28)
        bg.addSubview(zoomButton!)

        let stopBtn = NSButton(title: "Dừng quay", target: self, action: #selector(stopClicked))
        stopBtn.bezelStyle = .rounded
        stopBtn.keyEquivalent = "\r"
        stopBtn.frame = NSRect(x: 326, y: 12, width: 92, height: 28)
        bg.addSubview(stopBtn)

        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.midX - 215, y: f.minY + 24))
        }
        panel.orderFrontRegardless()
        stopBar = panel
    }

    @objc private func toggleZoom() {
        zoomEnabled.toggle()
        zoomCenter = mouseTopLeft()
        zoomButton?.title = zoomEnabled ? "Zoom theo chuột: Bật" : "Zoom theo chuột: Tắt"
    }
    @objc private func stopClicked() { stop() }
}

// MARK: - Cửa sổ kết quả quay: Copy/Lưu MP4, xuất GIF
final class RecordingResultController: NSWindowController, NSWindowDelegate {
    var onClose: ((RecordingResultController) -> Void)?
    var onEditVideo: ((URL) -> Void)?
    private let mp4URL: URL
    private let frames: [(time: Double, jpeg: Data)]
    private let duration: Double
    private var gifURL: URL?
    private var fpsPopup: NSPopUpButton!
    private var widthPopup: NSPopUpButton!
    private var startSlider: NSSlider!
    private var estimateLabel: NSTextField!
    private var statusLabel: NSTextField!

    init(mp4URL: URL, frames: [(time: Double, jpeg: Data)], size: CGSize, duration: Double) {
        self.mp4URL = mp4URL
        self.frames = frames
        self.duration = duration
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 432),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = "VDH Snap — Đoạn quay xong"
        super.init(window: win)
        win.delegate = self
        buildUI(size: size)
        win.center()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func windowWillClose(_ notification: Notification) { onClose?(self) }

    private func label(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = NSFont.systemFont(ofSize: 13)
        return l
    }
    private func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        return b
    }

    private func buildUI(size: CGSize) {
        guard let content = window?.contentView else { return }
        let attrs = try? FileManager.default.attributesOfItem(atPath: mp4URL.path)
        let sizeMB = (attrs?[.size] as? NSNumber)?.doubleValue ?? 0
        let info = label(String(format: "MP4: %.0f giây, %d×%d, %.1f MB",
                                duration, Int(size.width), Int(size.height), sizeMB / 1_000_000))
        info.font = NSFont.boldSystemFont(ofSize: 14)
        info.frame = NSRect(x: 20, y: 384, width: 520, height: 22)
        content.addSubview(info)

        let copyMp4 = button("COPY FILE MP4", #selector(copyMp4Clicked))
        copyMp4.frame = NSRect(x: 20, y: 344, width: 160, height: 32)
        content.addSubview(copyMp4)
        let saveMp4 = button("Lưu MP4…", #selector(saveMp4Clicked))
        saveMp4.frame = NSRect(x: 192, y: 344, width: 130, height: 32)
        content.addSubview(saveMp4)
        let openBtn = button("Mở xem", #selector(openClicked))
        openBtn.frame = NSRect(x: 334, y: 344, width: 100, height: 32)
        content.addSubview(openBtn)

        let editBtn = button("Chỉnh sửa video / Blur (timeline, ghi chú, mũi tên…)", #selector(editVideoClicked))
        editBtn.frame = NSRect(x: 20, y: 296, width: 520, height: 36)
        content.addSubview(editBtn)

        let gifTitle = label("Xuất GIF từ đoạn quay (tối đa 30 giây, giữ 75 giây gần nhất)")
        gifTitle.font = NSFont.boldSystemFont(ofSize: 13)
        gifTitle.frame = NSRect(x: 20, y: 252, width: 520, height: 20)
        content.addSubview(gifTitle)

        let fpsLabel = label("FPS")
        fpsLabel.frame = NSRect(x: 20, y: 216, width: 36, height: 20)
        content.addSubview(fpsLabel)
        fpsPopup = NSPopUpButton(frame: NSRect(x: 58, y: 212, width: 80, height: 26))
        fpsPopup.addItems(withTitles: ["5", "10", "15"])
        fpsPopup.selectItem(at: 1)
        fpsPopup.target = self
        fpsPopup.action = #selector(gifOptionsChanged)
        content.addSubview(fpsPopup)

        let wLabel = label("Rộng")
        wLabel.frame = NSRect(x: 152, y: 216, width: 42, height: 20)
        content.addSubview(wLabel)
        widthPopup = NSPopUpButton(frame: NSRect(x: 196, y: 212, width: 90, height: 26))
        widthPopup.addItems(withTitles: ["480", "640", "854"])
        widthPopup.selectItem(at: 1)
        widthPopup.target = self
        widthPopup.action = #selector(gifOptionsChanged)
        content.addSubview(widthPopup)

        let startLabel = label("Bắt đầu tại giây")
        startLabel.frame = NSRect(x: 20, y: 178, width: 120, height: 20)
        content.addSubview(startLabel)
        let firstTime = frames.first?.time ?? 0
        startSlider = NSSlider(value: firstTime, minValue: firstTime,
                               maxValue: max(firstTime, duration - 1),
                               target: self, action: #selector(gifOptionsChanged))
        startSlider.frame = NSRect(x: 144, y: 176, width: 300, height: 24)
        content.addSubview(startSlider)
        estimateLabel = label("")
        estimateLabel.frame = NSRect(x: 452, y: 178, width: 92, height: 20)
        content.addSubview(estimateLabel)

        let exportGif = button("Xuất GIF…", #selector(exportGifClicked))
        exportGif.frame = NSRect(x: 20, y: 128, width: 130, height: 32)
        content.addSubview(exportGif)
        let copyGif = button("COPY FILE GIF", #selector(copyGifClicked))
        copyGif.frame = NSRect(x: 162, y: 128, width: 150, height: 32)
        content.addSubview(copyGif)

        statusLabel = label("Copy file rồi dán (⌘V) vào Zalo/Telegram để gửi.")
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.frame = NSRect(x: 20, y: 88, width: 520, height: 20)
        content.addSubview(statusLabel)
        updateEstimate()
    }

    private var gifFPS: Double { Double(fpsPopup.titleOfSelectedItem ?? "10") ?? 10 }
    private var gifWidth: CGFloat { CGFloat(Double(widthPopup.titleOfSelectedItem ?? "640") ?? 640) }

    private func selectedFrames() -> [(time: Double, jpeg: Data)] {
        let start = startSlider.doubleValue
        let end = min(duration, start + 30)
        let step = 1.0 / gifFPS
        var picked: [(time: Double, jpeg: Data)] = []
        var nextT = start
        for f in frames where f.time >= start && f.time <= end {
            if f.time >= nextT - 0.001 {
                picked.append(f)
                nextT = f.time + step
            }
        }
        return picked
    }

    @objc private func gifOptionsChanged() { updateEstimate() }
    private func updateEstimate() {
        let picked = selectedFrames()
        let avg = frames.isEmpty ? 0 : frames.reduce(0) { $0 + $1.jpeg.count } / frames.count
        let scaleRatio = pow(gifWidth / 854.0, 2)
        let estMB = Double(picked.count * avg) * scaleRatio * 0.85 / 1_000_000
        estimateLabel.stringValue = String(format: "≈ %.1f MB", estMB)
        statusLabel.stringValue = String(format: "GIF: %d khung, từ giây %.0f. Copy file rồi dán (⌘V) để gửi.",
                                         picked.count, startSlider.doubleValue)
    }

    private func makeGIF(to url: URL) -> Bool {
        let picked = selectedFrames()
        guard !picked.isEmpty else { return false }
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.gif.identifier as CFString, picked.count, nil) else { return false }
        let gifProps: [String: Any] = [kCGImagePropertyGIFDictionary as String:
                                       [kCGImagePropertyGIFLoopCount as String: 0]]
        CGImageDestinationSetProperties(dest, gifProps as CFDictionary)
        let delay = 1.0 / gifFPS
        let frameProps: [String: Any] = [kCGImagePropertyGIFDictionary as String:
                                         [kCGImagePropertyGIFDelayTime as String: delay]]
        for f in picked {
            guard let src = CGImageSourceCreateWithData(f.jpeg as CFData, nil),
                  let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
            let w = gifWidth
            let h = CGFloat(cg.height) * w / CGFloat(cg.width)
            let img = NSImage(size: CGSize(width: w, height: h))
            img.lockFocus()
            NSImage(cgImage: cg, size: CGSize(width: cg.width, height: cg.height))
                .draw(in: CGRect(x: 0, y: 0, width: w, height: h))
            img.unlockFocus()
            if let out = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                CGImageDestinationAddImage(dest, out, frameProps as CFDictionary)
            }
        }
        return CGImageDestinationFinalize(dest)
    }

    @objc private func copyMp4Clicked() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([mp4URL as NSURL])
        statusLabel.stringValue = "Đã copy file MP4. Dán (⌘V) vào Zalo/Telegram để gửi."
    }
    @objc private func saveMp4Clicked() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = mp4URL.lastPathComponent
        if panel.runModal() == .OK, let url = panel.url {
            do {
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
                try FileManager.default.copyItem(at: mp4URL, to: url)
                statusLabel.stringValue = "Đã lưu: \(url.lastPathComponent)"
            } catch {
                statusLabel.stringValue = "Lưu lỗi: \(error.localizedDescription)"
            }
        }
    }
    @objc private func openClicked() { NSWorkspace.shared.open(mp4URL) }
    @objc private func editVideoClicked() { onEditVideo?(mp4URL) }

    @objc private func exportGifClicked() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.gif]
        panel.nameFieldStringValue = "VDH-Snap-\(EditorWindowController.timestamp()).gif"
        if panel.runModal() == .OK, let url = panel.url {
            statusLabel.stringValue = "Đang xuất GIF…"
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let ok = self?.makeGIF(to: url) ?? false
                DispatchQueue.main.async {
                    self?.gifURL = ok ? url : nil
                    self?.statusLabel.stringValue = ok
                        ? "Đã xuất GIF: \(url.lastPathComponent). Bấm COPY FILE GIF để gửi."
                        : "Xuất GIF lỗi."
                }
            }
        }
    }
    @objc private func copyGifClicked() {
        if let url = gifURL {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([url as NSURL])
            statusLabel.stringValue = "Đã copy file GIF. Dán (⌘V) để gửi."
            return
        }
        // Chưa xuất: tạo file tạm rồi copy luôn
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("VDH-Snap-\(EditorWindowController.timestamp()).gif")
        statusLabel.stringValue = "Đang tạo GIF để copy…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ok = self?.makeGIF(to: url) ?? false
            DispatchQueue.main.async {
                guard let self = self else { return }
                if ok {
                    self.gifURL = url
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.writeObjects([url as NSURL])
                    self.statusLabel.stringValue = "Đã copy file GIF. Dán (⌘V) để gửi."
                } else {
                    self.statusLabel.stringValue = "Tạo GIF lỗi."
                }
            }
        }
    }
}
