import Cocoa
import ScreenCaptureKit

@MainActor
final class ScreenCaptureService {
    struct CaptureResult {
        let image: CGImage
        let screen: NSScreen
    }

    private struct CachedScreenTarget {
        let filter: SCContentFilter
        let config: SCStreamConfiguration
    }

    private static var cachedTargets: [CGDirectDisplayID: CachedScreenTarget] = [:]
    private static var screenObserver: Any?

    static func warmup() {
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    cachedTargets.removeAll()
                    guard CGPreflightScreenCaptureAccess() else { return }
                    _ = try? await refreshTargets()
                }
            }
        }

        Task {
            guard CGPreflightScreenCaptureAccess() else { return }
            _ = try? await refreshTargets()
        }
    }

    private static func refreshTargets() async throws -> [CGDirectDisplayID: CachedScreenTarget] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        var map: [CGDirectDisplayID: CachedScreenTarget] = [:]
        for display in content.displays {
            let matchingScreen = NSScreen.screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == display.displayID
            }
            let scale = matchingScreen?.backingScaleFactor ?? 2.0
            let width = Int((matchingScreen?.frame.width ?? CGFloat(display.width)) * scale)
            let height = Int((matchingScreen?.frame.height ?? CGFloat(display.height)) * scale)

            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            config.width = width
            config.height = height
            config.showsCursor = false
            config.capturesAudio = false

            map[display.displayID] = CachedScreenTarget(filter: filter, config: config)
        }
        cachedTargets = map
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
            var target = cachedTargets[screenNumber]
            if target == nil {
                let map = try await refreshTargets()
                target = map[screenNumber] ?? map.values.first
            }
            guard let resolved = target else { return nil }

            let image = try await SCScreenshotManager.captureImage(
                contentFilter: resolved.filter,
                configuration: resolved.config
            )
            return CaptureResult(image: image, screen: targetScreen)
        } catch {
            cachedTargets.removeAll()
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
