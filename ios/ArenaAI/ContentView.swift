import SwiftUI

/// Root view: the full-screen web shell plus the transient toast overlay.
///
/// The web page owns its entire UI (like the Android client, there is no native
/// navigation chrome). The forced dark scheme keeps the status bar text light
/// against the black window background and matches the web app's dark UI; the
/// page itself still controls its own appearance.
struct ContentView: View {
    @ObservedObject private var toastCenter = ToastCenter.shared

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
                .ignoresSafeArea()

            WebViewContainer()
                .ignoresSafeArea()

            if let message = toastCenter.message {
                Text(message)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.black.opacity(0.85)))
                    .padding(.bottom, 28)
                    .accessibilityLabel(message)
                    .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
    }
}
