import AppKit
import ApplicationServices

/// Target one web control in the selected document of an inactive window.
/// Do not use global hit testing, raise a window, or send mouse/keyboard events.
enum BackgroundAX {
    private static func attr(_ el: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, key as CFString, &value) == .success ? value : nil
    }

    private static func control(_ pid: pid_t, bounds: CGRect, url: String, dom: String, role: String) throws -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        let deadline = Date().addingTimeInterval(2)
        // The first AX read can wake WebKit before the web area is available.
        for _ in 0..<4 {
            let windows = attr(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
            guard !windows.isEmpty else {
                throw ToolError("--ax: Safari has no windows Accessibility can reach on this desktop; no action sent")
            }
            // A different window can show the same URL. Stay in the window
            // matched by the extension and the window server.
            let candidates = windows.filter {
                guard let rect = Capture.frame($0) else { return false }
                return abs(rect.minX - bounds.minX) < 2 && abs(rect.minY - bounds.minY) < 2
                    && abs(rect.width - bounds.width) < 2 && abs(rect.height - bounds.height) < 2
            }
            guard candidates.count <= 1 else { throw ToolError("--ax: ambiguous Safari window") }
            var queue = candidates.map { ($0, false) }
            var head = 0
            var matches: [AXUIElement] = []
            while head < queue.count {
                guard head < 1500, Date() < deadline else { throw ToolError("--ax could not safely identify the control in time") }
                let (el, web) = queue[head]
                head += 1
                let kind = attr(el, kAXRoleAttribute) as? String
                if kind == "AXWebArea" {
                    guard !web, (attr(el, kAXURLAttribute) as? URL)?.absoluteString == url else { continue }
                } else if web, kind == role, attr(el, "AXDOMIdentifier") as? String == dom {
                    matches.append(el)
                }
                if let kids = attr(el, kAXChildrenAttribute) as? [AXUIElement] {
                    for child in kids { queue.append((child, web || kind == "AXWebArea")) }
                }
            }
            if matches.count == 1 { return matches[0] }
            if !matches.isEmpty { break }
            usleep(100_000)
        }
        throw ToolError("--ax could not uniquely match the control in Safari; no action sent")
    }

    static func perform(wid: Int, url: String, dom: String, role: String, text: String?, arm: () throws -> Void) throws {
        guard let (bounds, pid) = Capture.window(wid),
              let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier == "com.apple.Safari" else {
            throw ToolError("--ax could not identify Safari's window")
        }
        // Accessibility lists only windows on the current desktop that are not minimized.
        guard Capture.onScreen(wid) else {
            throw ToolError("--ax: the tab's window is on another desktop (Space), minimized or hidden, where Accessibility cannot reach it; move it to this desktop or use --os. No action sent")
        }
        let el = try control(pid, bounds: bounds, url: url, dom: dom, role: role)
        func verify() throws {
            guard Capture.onScreen(wid), Capture.window(wid)?.pid == pid, !app.isActive, !Capture.isFront(wid),
                  attr(el, "AXDOMIdentifier") as? String == dom,
                  attr(el, kAXEnabledAttribute) as? Bool == true else {
                throw ToolError("--ax needs an enabled control in inactive Safari")
            }
        }
        try verify()
        try arm()
        try verify()
        if let text {
            guard AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else {
                throw ToolError("--ax could not focus the field")
            }
            usleep(100_000)
            try verify()
            guard attr(el, kAXFocusedAttribute) as? Bool == true,
                  AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, text as CFString) == .success else {
                throw ToolError("--ax could not set the field")
            }
        } else {
            guard AXUIElementPerformAction(el, kAXPressAction as CFString) == .success else {
                throw ToolError("--ax could not confirm the press; do not repeat automatically")
            }
        }
        usleep(200_000)
    }
}
