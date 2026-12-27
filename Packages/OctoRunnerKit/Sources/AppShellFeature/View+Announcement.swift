import SwiftUI

extension View {
    /// Tells VoiceOver users about a result that appears away from the control they used.
    func announces(_ message: String?) -> some View {
        onChange(of: message) {
            if let message, !message.isEmpty { AccessibilityNotification.Announcement(message).post() }
        }
    }
}
