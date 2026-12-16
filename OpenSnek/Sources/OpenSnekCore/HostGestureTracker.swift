// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
/// Recognizes a click or one direction per physical hold.
public struct HostGestureTracker: Sendable {
    private static let swipeThreshold = 32.0
    private static let clickTolerance = 12.0
    private static let maxCrossAxisRatio = 0.67
    private var x = 0.0
    private var y = 0.0
    private var peak = 0.0
    private var committed = false

    public init() {}

    /// Recognize on the motion report that crosses the threshold.
    public mutating func move(dx: Int, dy: Int) -> HostGesture? {
        guard !committed else { return nil }
        x += Double(dx)
        y += Double(dy)
        let horizontal = abs(x)
        let vertical = abs(y)
        let primary = max(horizontal, vertical)
        let cross = min(horizontal, vertical)
        peak = max(peak, primary)
        guard primary >= Self.swipeThreshold, cross <= primary * Self.maxCrossAxisRatio else { return nil }
        committed = true
        if horizontal > vertical { return x > 0 ? .right : .left }
        return y > 0 ? .down : .up
    }

    /// An ambiguous drag never falls through to the single-click action.
    public func release() -> HostGesture? { !committed && peak <= Self.clickTolerance ? .click : nil }
}
