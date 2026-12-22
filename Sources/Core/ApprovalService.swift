import Foundation

/// One connection covers one startup or one workspace handoff. The peer PID comes from XPC.
/// A zero attempt checks service access without authorizing any request.
@objc(XCTowerApprovalService)
package protocol ApprovalService {
    func prepare(
        _ revision: Int,
        xcode: Int32,
        attempt: Int64,
        reply: @escaping @Sendable (String) -> Void
    )

    /// Supply the requested path once before opening, then nil to observe the result.
    func handoff(
        _ revision: Int,
        opening: String?,
        deadline: TimeInterval,
        reply: @escaping @Sendable (String?, String?) -> Void
    )
}
