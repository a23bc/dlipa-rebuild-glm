import SwiftUI

/// Deployment target is 15.0, so no LabeledContent: it needs 16.
private struct Row: View {
    let title: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}

struct SettingsScreen: View {
    /// Set once the Diagnostics tab has been unlocked. Shared with RootTabView.
    static let showDiagnosticsKey = "com.a23bc.dliparebuild.showDiagnostics"
    /// Search result limit: 25 / 50 / 100, or -1 for the custom value below.
    static let resultLimitKey = "com.a23bc.dliparebuild.searchResultLimit"
    static let customLimitKey = "com.a23bc.dliparebuild.searchCustomLimit"

    /// Taps needed on the About row before the Diagnostics tab appears.
    private static let unlockTaps = 5
    private static let repositoryURL = URL(string: "https://github.com/a23bc/dlipa-rebuild-glm")!

    static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
    }

    @AppStorage(showDiagnosticsKey) private var showDiagnostics = false
    @AppStorage(resultLimitKey) private var resultLimit = 50
    @AppStorage(customLimitKey) private var customLimit = 50
    @AppStorage(AppLanguage.preferenceKey) private var language = AppLanguage.system
    @Environment(\.appLocalization) private var localization

    /// Read on appear and again after a regeneration: the value lives in
    /// UserDefaults, not in observable state.
    @State private var guid = HardwareIdentity.current().guid
    @State private var confirmingReset = false
    @State private var confirmingWipe = false
    @State private var unlockTapsSoFar = 0
    @State private var lastTap = Date.distantPast

    var body: some View {
        NavigationView {
            List {
                Section {
                    NavigationLink {
                        LanguageSettingsView(selection: $language)
                    } label: {
                        Row(title: localization.text("settings_language"), value: localization.name(for: language))
                    }
                }

                // Search sits above Identity: the result limit is the setting
                // people reach for most often.
                Section(localization.text("search_title")) {
                    NavigationLink {
                        ResultLimitView(limit: $resultLimit, custom: $customLimit)
                    } label: {
                        Row(title: localization.text("settings_result_limit"), value: resultLimitLabel)
                    }
                }

                Section(localization.text("settings_identity")) {
                    Row(title: localization.text("settings_device_guid"), value: guid)
                    Button(role: .destructive) {
                        confirmingReset = true
                    } label: {
                        Text(localization.text("settings_generate_guid"))
                    }
                }

                if showDiagnostics {
                    Section {
                        Toggle(localization.text("settings_show_diagnostics"), isOn: $showDiagnostics)
                    }
                }

                // The wipe sits immediately above About, so the destructive
                // action is near the identity it destroys rather than buried.
                Section {
                    Button(role: .destructive) {
                        confirmingWipe = true
                    } label: {
                        Text(localization.text("settings_reset_data"))
                    }
                }

                // About is last. A tap on Version unlocks the Diagnostics tab.
                Section(localization.text("settings_about")) {
                    Link(destination: Self.repositoryURL) {
                        HStack {
                            Text(localization.text("settings_github_repo"))
                                .foregroundColor(.primary)
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(Color(uiColor: .tertiaryLabel))
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    Button {
                        registerUnlockTap()
                    } label: {
                        Row(title: localization.text("settings_version"), value: Self.appVersion)
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle(localization.text("settings_title"))
            .onAppear {
                guid = HardwareIdentity.current().guid
            }
            .alert(isPresented: $confirmingReset) {
                Alert(
                    title: Text(localization.text("alert_generate_guid_message")),
                    message: Text(localization.text("settings_regenerate_warning")),
                    primaryButton: .destructive(Text(localization.text("settings_regenerate"))) { regenerate() },
                    secondaryButton: .cancel(Text(localization.text("common_cancel"))))
            }
            .alert(isPresented: $confirmingWipe) {
                Alert(
                    title: Text(localization.text("settings_reset_data_question")),
                    message: Text(localization.text("settings_reset_data_warning")),
                    primaryButton: .destructive(Text(localization.text("alert_reset"))) { wipeAll() },
                    secondaryButton: .cancel(Text(localization.text("common_cancel"))))
            }
        }
        .navigationViewStyle(.stack)
    }

    private var resultLimitLabel: String {
        resultLimit < 0 ? localization.format("settings_custom_results", customLimit) : "\(resultLimit)"
    }

    /// Counts taps on the About row. A gap longer than a second starts over, so
    /// stray taps over a session never add up to an unlock.
    private func registerUnlockTap() {
        guard !showDiagnostics else { return }
        let now = Date()
        if now.timeIntervalSince(lastTap) > 1.0 {
            unlockTapsSoFar = 0
        }
        lastTap = now
        unlockTapsSoFar += 1
        if unlockTapsSoFar >= Self.unlockTaps {
            unlockTapsSoFar = 0
            showDiagnostics = true
            AppLog.info("diagnostics tab unlocked", .app)
        }
    }

    private func regenerate() {
        SAPSigner.forgetAllCachedKBSync()
        guid = HardwareIdentity.regenerate().guid
    }

    /// Clears everything the app owns: accounts and tokens (UserDefaults), stored
    /// passwords and the anisette state (Keychain), cached kbsync blobs and the
    /// search history. The process is told to leave so no in-memory state survives.
    private func wipeAll() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("com.a23bc.dliparebuild") {
            defaults.removeObject(forKey: key)
        }
        Keychain.removeAll()
        SAPSigner.forgetAllCachedKBSync()
        AppLog.clear()
        AppLog.info("all app data reset", .app)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            exit(0)
        }
    }
}

private struct LanguageSettingsView: View {
    @Binding var selection: AppLanguage
    @Environment(\.appLocalization) private var localization

    var body: some View {
        List {
            ForEach(AppLanguage.allCases) { language in
                Button {
                    selection = language
                } label: {
                    HStack {
                        Text(localization.name(for: language))
                            .foregroundColor(.primary)
                        Spacer()
                        if selection == language {
                            Image(systemName: "checkmark")
                                .foregroundColor(.accentColor)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(selection == language ? .isSelected : [])
                .accessibilityIdentifier("app-language-\(language.rawValue)")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(localization.text("settings_language"))
    }
}

/// The second-level page for the result limit. Custom is edited here, so the
/// main settings list never grows a stepper that pushes rows around.
private struct ResultLimitView: View {
    @Binding var limit: Int
    @Binding var custom: Int
    @Environment(\.appLocalization) private var localization

    var body: some View {
        Form {
            Section {
                Picker(localization.text("settings_preset"), selection: $limit) {
                    Text("25").tag(25)
                    Text("50").tag(50)
                    Text("100").tag(100)
                    Text(localization.text("settings_custom")).tag(-1)
                }
                .pickerStyle(.inline)
            }
            if limit < 0 {
                Section(localization.text("settings_custom_limit")) {
                    Stepper(value: $custom, in: 1...1000, step: 5) {
                        Text(localization.format("settings_results_count", custom))
                    }
                }
            }
        }
        .navigationTitle(localization.text("settings_result_limit"))
    }
}
