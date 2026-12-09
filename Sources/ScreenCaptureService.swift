import Cocoa
import ScreenCaptureKit

@MainActor
final class ScreenCaptureService {
    struct CaptureResult {
        let image: CGImage
        let screen: NSScreen
    }

    private static var cachedDisplays: [CGDirectDisplayID: SCDisplay] = [:]

    static func warmup() {
        Task {
            guard CGPreflightScreenCaptureAccess() else { return }
            _ = try? await refreshDisplays()
        }
    }

    private static func refreshDisplays() async throws -> [CGDirectDisplayID: SCDisplay] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        var map: [CGDirectDisplayID: SCDisplay] = [:]
        for display in content.displays {
            map[display.displayID] = display
        }
        cachedDisplays = map
        return map
    }

    static func currentMouseScreen() -> NSScreen {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens[0]
    }

    static func captureCurrentScreen() async -> CaptureResult? {
        let targetScreen = currentMouseScreen()
        guard let screenNumber = targetScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            return nil
        }

        do {
            var display = cachedDisplays[screenNumber]
            if display == nil {
                let map = try await refreshDisplays()
                display = map[screenNumber] ?? map.values.first
            }
            guard let targetDisplay = display else { return nil }

            let filter = SCContentFilter(display: targetDisplay, excludingWindows: [])
            let config = SCStreamConfiguration()
            let scale = targetScreen.backingScaleFactor
            config.width = Int(targetScreen.frame.width * scale)
            config.height = Int(targetScreen.frame.height * scale)
            config.showsCursor = false
            config.capturesAudio = false

            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
            return CaptureResult(image: image, screen: targetScreen)
        } catch {
            cachedDisplays.removeAll()
            let nsErr = error as NSError
            if nsErr.domain == SCStreamErrorDomain && nsErr.code == SCStreamError.userDeclined.rawValue {
                CGRequestScreenCaptureAccess()
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
                ToastHUD.show("请在「屏幕录制」中允许 MacKeyLegend（若已有旧项请先点 - 删除再重加）", duration: 3.0)
            } else {
                ToastHUD.show("截屏失败：\(error.localizedDescription)")
            }
            return nil
        }
    }
}
