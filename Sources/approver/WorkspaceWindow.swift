import ApplicationServices
import Foundation

/// Accessibility's window document follows the selected editor. Only the workspace
/// pane describes the project while another file is selected.
struct WorkspaceWindow: Equatable {
    let element: AXUIElement
    let path: String
    let closeButton: AXUIElement?

    static func inspect(_ window: AXUIElement) throws -> Self? {
        guard let children = try XcodeLook.read(window, kAXChildrenAttribute) as? [AXUIElement] else {
            throw XcodeLook.Error("Cannot inspect the Xcode workspace.")
        }
        let panes = try children.filter { child in
            try XcodeLook.role(child) == kAXSplitGroupRole &&
                XcodeLook.read(child, kAXIdentifierAttribute, optional: true) as? String == "Workspace window tab content"
        }
        guard panes.count == 1, let pane = panes.first,
              let value = try XcodeLook.read(pane, kAXDescriptionAttribute, optional: true) as? String,
              let path = WorkspaceSnapshot.projectPath(value) else { return nil }
        let button = try closeButton(of: window, children: children)
        return Self(element: window, path: path, closeButton: button)
    }
}

// MARK: - Private

private extension WorkspaceWindow {
    static func closeButton(of window: AXUIElement, children: [AXUIElement]) throws -> AXUIElement? {
        guard try XcodeLook.read(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              try XcodeLook.read(window, kAXModalAttribute) as? Bool == false,
              try XcodeLook.read(window, kAXMinimizedAttribute) as? Bool == false,
              try XcodeLook.read(window, kAXEditedAttribute, optional: true) as? Bool != true,
              try children.allSatisfy({ try XcodeLook.role($0) != kAXSheetRole }),
              let value = try XcodeLook.read(window, kAXCloseButtonAttribute, optional: true),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let button = value as! AXUIElement
        guard children.contains(button),
              try XcodeLook.role(button) == kAXButtonRole,
              try XcodeLook.read(button, kAXSubroleAttribute) as? String == kAXCloseButtonSubrole,
              try XcodeLook.read(button, kAXEnabledAttribute) as? Bool == true,
              let parent = try XcodeLook.read(button, kAXWindowAttribute),
              CFEqual(parent, window) else { return nil }
        return button
    }
}
