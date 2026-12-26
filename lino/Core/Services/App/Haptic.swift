import SwiftUI

func performHapticFeedback(pattern: NSHapticFeedbackManager.FeedbackPattern) {
    guard SettingsStore.shared.hapticFeedbackEnabled else { return }
    let manager = NSHapticFeedbackManager.defaultPerformer
    manager.perform(pattern, performanceTime: .drawCompleted)
}
