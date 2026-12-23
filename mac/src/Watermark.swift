import AppKit

// Dấu chìm VDH Snap theo thông số đã chốt:
// - Độ mờ (alpha) 25–30%, mặc định 28%
// - Vị trí: góc dưới bên phải
// - Kích thước: rộng 5–8% chiều rộng ảnh, mặc định 6,5%
// - Bật/tắt được; xuất PNG nền trong suốt để ghép ảnh
enum Settings {
    static var watermarkEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "wmEnabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "wmEnabled") }
    }
    static var watermarkOpacity: Double { // 0.25 ... 0.30
        get {
            let v = UserDefaults.standard.double(forKey: "wmOpacity")
            return v == 0 ? 0.28 : min(0.30, max(0.25, v))
        }
        set { UserDefaults.standard.set(min(0.30, max(0.25, newValue)), forKey: "wmOpacity") }
    }
    static var watermarkSizePercent: Double { // 5 ... 8 (% chiều rộng ảnh)
        get {
            let v = UserDefaults.standard.double(forKey: "wmSize")
            return v == 0 ? 6.5 : min(8.0, max(5.0, v))
        }
        set { UserDefaults.standard.set(min(8.0, max(5.0, newValue)), forKey: "wmSize") }
    }
}

enum Watermark {
    static let text = "VDH Snap"

    /// Kích thước dấu chìm (rộng, cao) cho ảnh rộng `imageWidth` px.
    static func size(imageWidth: CGFloat) -> CGSize {
        let w = imageWidth * CGFloat(Settings.watermarkSizePercent) / 100.0
        // Chữ "VDH Snap" + biểu tượng ống kính: tỉ lệ cao/rộng ~ 0.24
        return CGSize(width: w, height: w * 0.24)
    }

    /// Vẽ dấu chìm vào ngữ cảnh hiện tại (tọa độ gốc trên-trái, flipped).
    /// `imageSize` là kích thước ảnh đích tính bằng px.
    static func draw(imageSize: CGSize) {
        guard Settings.watermarkEnabled else { return }
        let s = size(imageWidth: imageSize.width)
        let margin = max(6, imageSize.width * 0.012)
        let origin = CGPoint(x: imageSize.width - margin - s.width,
                             y: imageSize.height - margin - s.height)
        draw(at: origin, size: s)
    }

    /// Vẽ dấu chìm tại vị trí/kích thước cho trước (gốc trên-trái).
    static func draw(at origin: CGPoint, size s: CGSize) {
        let alpha = CGFloat(Settings.watermarkOpacity)
        let iconD = s.height // đường kính biểu tượng ống kính
        let gap = s.height * 0.28
        let textWidth = s.width - iconD - gap

        // Biểu tượng ống kính: vòng tròn + chấm giữa, trắng mờ, viền tối nhẹ
        let iconRect = CGRect(x: origin.x, y: origin.y, width: iconD, height: iconD)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(alpha * 0.9)
        shadow.shadowOffset = NSSize(width: 0, height: -max(1, s.height * 0.04))
        shadow.shadowBlurRadius = max(1, s.height * 0.06)
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        NSColor.white.withAlphaComponent(alpha).setStroke()
        let ring = NSBezierPath(ovalIn: iconRect.insetBy(dx: iconD * 0.06, dy: iconD * 0.06))
        ring.lineWidth = max(1, iconD * 0.11)
        ring.stroke()
        NSColor.white.withAlphaComponent(alpha).setFill()
        let dotD = iconD * 0.34
        NSBezierPath(ovalIn: CGRect(x: iconRect.midX - dotD / 2, y: iconRect.midY - dotD / 2,
                                    width: dotD, height: dotD)).fill()

        // Chữ: chọn cỡ chữ để bề rộng chữ khớp textWidth
        var fontSize: CGFloat = 100
        var font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        var measured = (text as NSString).size(withAttributes: [.font: font]).width
        if measured > 0 {
            fontSize = 100 * textWidth / measured
            font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
            measured = (text as NSString).size(withAttributes: [.font: font]).width
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white.withAlphaComponent(alpha)
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let textOrigin = CGPoint(x: origin.x + iconD + gap,
                                 y: origin.y + (s.height - textSize.height) / 2)
        (text as NSString).draw(at: textOrigin, withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// PNG dấu chìm nền trong suốt, cắt sát dấu chìm (để ghép lên ảnh khác).
    /// Độ mờ lấy theo thanh trượt hiện tại. Rộng mặc định 1600 px cho nét.
    static func transparentPNGData(width: CGFloat = 1600) -> Data? {
        let s = CGSize(width: width, height: width * 0.24)
        let pad = width * 0.02
        let canvas = CGSize(width: s.width + pad * 2, height: s.height + pad * 2)
        let img = NSImage(size: canvas)
        img.lockFocusFlipped(true)
        // Không tô nền -> trong suốt
        draw(at: CGPoint(x: pad, y: pad), size: s)
        img.unlockFocus()
        return pngData(from: img)
    }

    /// Lớp dấu chìm trong suốt đúng kích thước ảnh (phủ lên là khớp góc dưới phải).
    static func overlayPNGData(imageSize: CGSize) -> Data? {
        guard imageSize.width > 0, imageSize.height > 0 else { return nil }
        let img = NSImage(size: imageSize)
        img.lockFocusFlipped(true)
        let wasEnabled = Settings.watermarkEnabled
        if !wasEnabled { Settings.watermarkEnabled = true }
        draw(imageSize: imageSize)
        if !wasEnabled { Settings.watermarkEnabled = false }
        img.unlockFocus()
        return pngData(from: img)
    }

    /// Ảnh lớp phủ trong suốt (dùng cho quay MP4/GIF).
    static func overlayImage(imageSize: CGSize) -> NSImage? {
        guard Settings.watermarkEnabled, imageSize.width > 0 else { return nil }
        let img = NSImage(size: imageSize)
        img.lockFocusFlipped(true)
        draw(imageSize: imageSize)
        img.unlockFocus()
        return img
    }

    static func pngData(from image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
