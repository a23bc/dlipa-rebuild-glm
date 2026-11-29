import SwiftUI
import UIKit

private struct AppLocalizationKey: EnvironmentKey {
    static var defaultValue: AppLocalization { .current }
}

extension EnvironmentValues {
    var appLocalization: AppLocalization {
        get { self[AppLocalizationKey.self] }
        set { self[AppLocalizationKey.self] = newValue }
    }
}

/// Updates the existing view hierarchy when the language changes, preserving
/// tab selection, search results and other SwiftUI state.
struct AppLanguageScope<Content: View>: View {
    @AppStorage(AppLanguage.preferenceKey) private var selection = AppLanguage.system
    @State private var preferences = Locale.preferredLanguages

    @ViewBuilder let content: () -> Content

    var body: some View {
        let localization = AppLocalization(selection: selection, preferences: preferences)
        content()
            .environment(\.appLocalization, localization)
            .environment(\.locale, localization.locale)
            .environment(\.layoutDirection, localization.language == .arabic ? .rightToLeft : .leftToRight)
            .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in
                preferences = Locale.preferredLanguages
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                preferences = Locale.preferredLanguages
            }
    }
}
