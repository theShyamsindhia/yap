import SwiftUI
import YapCore

/// Settings → On-Device Models & Storage: how much room Yap's models take on this iPhone,
/// the three tiers, the engines that run after speech recognition, and what can be removed.
///
/// The page itself is `SpeechModelsView`, which Compute also pushes as its on-device
/// fallback. This is that page under the name Settings gives it.
struct ModelStorageSettingsView: View {
    @ObservedObject var storage: YapModelStorageManager

    var body: some View {
        SpeechModelsView(storage: storage, title: "Models & Storage")
            .accessibilityIdentifier("model_storage_settings")
    }
}
