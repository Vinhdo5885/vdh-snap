import AppKit
import ScreenCaptureKit

// Chụp màn hình bằng ScreenCaptureKit (macOS 14+): đúng quyền Ghi màn hình,
// không xin quyền âm thanh, không dùng CGDisplayCreateImage đã bị Apple
// loại bỏ từ macOS 15 (gây hộp thoại lạ và có thể thoát đột ngột).
enum ScreenCapture {
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    /// Chụp màn hình chính; region tính bằng điểm, gốc trên-trái. nil = toàn màn.
    static func capture(region: CGRect?) async -> CGImage? {
        if #available(macOS 14.0, *) {
            return await captureSCK(region: region)
        }
        let display = CGMainDisplayID()
        if let region = region {
            return CGDisplayCreateImage(display, rect: region)
        }
        return CGDisplayCreateImage(display)
    }

    @available(macOS 14.0, *)
    private static func captureSCK(region: CGRect?) async -> CGImage? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: true)
            let mainID = CGMainDisplayID()
            guard let display = content.displays.first(where: { $0.displayID == mainID })
                    ?? content.displays.first else { return nil }
            // Loại cửa sổ của chính VDH Snap khỏi ảnh chụp
            let ownWindows = content.windows.filter {
                $0.owningApplication?.bundleIdentifier == Bundle.main.bundleIdentifier
            }
            let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
            let full = CGRect(x: 0, y: 0, width: CGFloat(display.width),
                              height: CGFloat(display.height))
            let rect = (region ?? full).intersection(full)
            guard rect.width > 4, rect.height > 4 else { return nil }
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            let config = SCStreamConfiguration()
            config.sourceRect = rect
            config.width = max(2, Int(rect.width * scale))
            config.height = max(2, Int(rect.height * scale))
            config.showsCursor = true
            config.capturesAudio = false
            config.ignoreShadowsDisplay = true
            return try await SCScreenshotManager.captureImage(
                contentFilter: filter, configuration: config)
        } catch {
            return nil
        }
    }
}
