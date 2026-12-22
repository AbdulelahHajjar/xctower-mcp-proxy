import ApplicationServices
import CoreGraphics
import Foundation

/// A window query is either complete or unusable for deciding whether a dialog is unique.
struct XcodeLook {
    let windows: [AXUIElement]
    let onScreen: [CGWindowID]
    var blind: Bool { windows.isEmpty && onScreen.isEmpty == false }

    static func summary(accessible: Int, visible: Int) -> String {
        "Xcode windows · Accessibility \(accessible) · On screen \(visible)"
    }

    init(pid: pid_t) throws {
        let app = AXUIElementCreateApplication(pid)
        guard let list = try Self.read(app, kAXWindowsAttribute) as? [AXUIElement] else {
            throw Error("Xcode returned an invalid window list.")
        }
        let visible = Self.visibleWindows(pid: pid)
        var found = [AXUIElement]()
        for window in list {
            var owner: pid_t = 0
            let result = AXUIElementGetPid(window, &owner)
            guard result == .success, owner == pid else {
                throw Error("Cannot verify the owner of an Xcode window (AX \(result.rawValue)).", status: result)
            }
            guard try Self.role(window) == kAXWindowRole else {
                throw Error("Accessibility returned a non-window for Xcode. \(visible.count) windows are visible.")
            }
            found.append(window)
        }
        windows = found
        onScreen = visible
    }

    /// A window can vanish between enumeration and reading its title. Discard the
    /// entire snapshot before reading again. A decision or press runs only after this returns.
    static func snapshot<T>(_ read: () throws -> T) throws -> T {
        do {
            return try read()
        } catch let error as Error where error.status == .invalidUIElement || error.status == .cannotComplete {
            return try read()
        }
    }

    static func role(_ element: AXUIElement) throws -> String {
        guard let value = try read(element, kAXRoleAttribute) as? String else {
            throw Error("Missing Accessibility role.")
        }
        return value
    }

    static func isDialog(_ window: AXUIElement) throws -> Bool {
        try read(window, kAXSubroleAttribute, optional: true) as? String == kAXDialogSubrole
    }

    static func title(_ element: AXUIElement) throws -> String? {
        try read(element, kAXTitleAttribute, optional: true) as? String
    }

    static func value(_ element: AXUIElement) throws -> String? {
        try read(element, kAXValueAttribute, optional: true) as? String
    }

    static func elements(in window: AXUIElement, limit: Int) throws -> [AXUIElement] {
        var all = [AXUIElement]()
        func visit(_ element: AXUIElement, depth: Int) throws {
            guard all.count < limit, depth <= 40 else {
                throw Error("Xcode's window exceeded the inspection limit.")
            }
            all.append(element)
            guard let children = try read(element, kAXChildrenAttribute, optional: true) else { return }
            guard let children = children as? [AXUIElement] else {
                throw Error("Invalid Accessibility children.")
            }
            for child in children { try visit(child, depth: depth + 1) }
        }
        try visit(window, depth: 0)
        return all
    }

    static func read(_ element: AXUIElement, _ attribute: String, optional: Bool = false) throws -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        if optional && (result == .noValue || result == .attributeUnsupported) { return nil }
        guard result == .success else { throw Error("Cannot read \(attribute) (AX \(result.rawValue)).", status: result) }
        return value
    }
}

// MARK: - Private

private extension XcodeLook {
    // WindowServer is diagnostic only. It cannot identify or approve a trust request.
    static func visibleWindows(pid: pid_t) -> [CGWindowID] {
        let info = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
        return (info ?? []).compactMap { window in
            guard (window[kCGWindowOwnerPID as String] as? Int) == Int(pid),
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let id = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  rect.width >= 100, rect.height >= 100 else { return nil }
            return id
        }
    }
}

// MARK: - XcodeLook.Error

extension XcodeLook {
    struct Error: LocalizedError {
        let errorDescription: String?

        let status: AXError?

        init(_ message: String, status: AXError? = nil) {
            self.status = status
            errorDescription = message
        }
    }
}
