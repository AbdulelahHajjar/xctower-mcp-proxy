enum ConnectionStage: String {
    case closed, launching, ambiguous, queued, initializing, discovering, disconnected, failed
    case local, bridge, approver

    var advice: String {
        switch self {
        case .closed:
            "Xcode is closed. Open and focus a project first."
        case .launching:
            "Xcode is still launching. Wait for a project window to open."
        case .ambiguous:
            "Multiple Xcode instances are open. Choose one."
        case .queued:
            "Another connection is starting. Check Xcode for an earlier Allow prompt. If none appears, check the first client."
        case .initializing, .discovering:
            "Xcode has not answered. Check for an Allow prompt and confirm external access in Xcode’s Intelligence settings."
        case .local:
            "Cannot coordinate startup. Check access to XCTower’s settings and local logs."
        case .approver:
            "Waiting for the approval helper. Check Accessibility and run xctower attach-approver."
        case .bridge:
            "Cannot verify or start the Xcode bridge. Use a full Apple Xcode installation with mcpbridge."
        case .disconnected:
            "Xcode is disconnected. Confirm Xcode is still running and reconnect."
        case .failed:
            "Discovery failed. Focus a project, verify external access in Xcode’s Intelligence settings and check the local shim log."
        }
    }
}
