import AppKit

enum AppVisibility {
    /// False when no part of any HealthyMac window is on screen: minimised, hidden, fully
    /// covered or on another desktop. Refresh loops skip their work then, so the app costs
    /// nothing while nobody is looking at it.
    @MainActor
    static var isVisible: Bool {
        // No NSApp when run from the unit tests.
        NSApp?.occlusionState.contains(.visible) ?? true
    }
}
