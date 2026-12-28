import Foundation
import os

/// Intervals for Instruments (Points of Interest). They cost next to nothing while nobody records.
enum Signposts {
    static let poster = OSSignposter(subsystem: "Exposure", category: .pointsOfInterest)

    /// From the hotkey, menu or URL to the overlay being on screen.
    private static var overlay: OSSignpostIntervalState?
    /// From the finished capture to the editor being on screen.
    private static var editor: OSSignpostIntervalState?

    @MainActor static func captureRequested() {
        cancelOverlay()
        overlay = poster.beginInterval("Hotkey to overlay")
    }
    @MainActor static func overlayShown() {
        if let s = overlay { poster.endInterval("Hotkey to overlay", s); overlay = nil }
    }
    /// Modes without an overlay never end the interval, so it is closed before the next one begins.
    @MainActor private static func cancelOverlay() {
        if let s = overlay { poster.endInterval("Hotkey to overlay", s, "no overlay"); overlay = nil }
    }
    @MainActor static func captured() { if editor == nil { editor = poster.beginInterval("Capture to editor") } }
    @MainActor static func editorShown() {
        if let s = editor { poster.endInterval("Capture to editor", s); editor = nil }
    }

    /// With EXPOSURE_TIME_LAUNCH=1, prints the time from process start until hotkeys work.
    static func launched() {
        guard ProcessInfo.processInfo.environment["EXPOSURE_TIME_LAUNCH"] != nil else { return }
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return }
        let t = info.kp_proc.p_starttime
        let start = Double(t.tv_sec) + Double(t.tv_usec) / 1e6
        FileHandle.standardError.write(Data("launched in \(Int((Date().timeIntervalSince1970 - start) * 1000)) ms\n".utf8))
    }
}
