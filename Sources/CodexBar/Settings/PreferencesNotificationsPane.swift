import SwiftUI

@MainActor
struct NotificationsPane: View {
    @Bindable var settings: SettingsStore
    @AppStorage(LemelsonResetReminders.enabledKey) private var resetRemindersEnabled = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: self.$settings.credentialExpiryNotificationsEnabled) {
                    SettingsRowLabel(
                        L("credential_expiry_notifications_title"),
                        subtitle: L("credential_expiry_notifications_subtitle"))
                }

                Toggle(isOn: self.$settings.sessionQuotaNotificationsEnabled) {
                    SettingsRowLabel(
                        L("quota_depleted_title"),
                        subtitle: L("session_quota_notifications_subtitle"))
                }

                Toggle(isOn: self.$settings.quotaWarningNotificationsEnabled) {
                    SettingsRowLabel(
                        L("threshold_warnings_title"),
                        subtitle: L("quota_warning_notifications_subtitle"))
                }

                Toggle(isOn: self.$settings.predictivePaceWarningNotificationsEnabled) {
                    SettingsRowLabel(
                        L("predictive_pace_warnings_title"),
                        subtitle: L("predictive_pace_warnings_subtitle"))
                }

                Toggle(isOn: self.$settings.limitResetNotificationsEnabled) {
                    SettingsRowLabel(
                        L("limit_reset_notifications_title"),
                        subtitle: L("limit_reset_notifications_subtitle"))
                }

                Toggle(isOn: self.$settings.codexResetCreditExpiryNotificationsEnabled) {
                    SettingsRowLabel(
                        L("codex_reset_credit_expiry_notifications_title"),
                        subtitle: L("codex_reset_credit_expiry_notifications_subtitle"))
                }

                Toggle(isOn: self.$resetRemindersEnabled) {
                    SettingsRowLabel(
                        "Reset credit reminders and Codex auto-reset",
                        subtitle: "Reminders start an hour before expiry. Codex auto-applies a single available " +
                            "credit in the last five minutes unless you cancel. Claude resets open Usage settings.")
                }

                Toggle(isOn: self.$settings.upcomingResetNotificationsEnabled) {
                    SettingsRowLabel(
                        L("upcoming_reset_notifications_title"),
                        subtitle: L("upcoming_reset_notifications_subtitle"))
                }

                let warningSettingsVisibility = QuotaWarningSettingsVisibility(
                    thresholdWarningsEnabled: self.settings.quotaWarningNotificationsEnabled,
                    predictiveWarningsEnabled: self.settings.predictivePaceWarningNotificationsEnabled)
                if warningSettingsVisibility.showsDeliveryControls {
                    GlobalQuotaWarningSettingsView(
                        settings: self.settings,
                        showsThresholdControls: warningSettingsVisibility.showsThresholdControls)
                }
            } header: {
                Text(L("section_alerts"))
            }

            Section {
                SettingsMenuPicker(
                    selection: self.$settings.confettiCelebrationOption,
                    options: NotificationsSettingsMenuOptions.confettiCelebrations,
                    label: {
                        SettingsRowLabel(
                            L("confetti_on_reset_title"),
                            subtitle: L("confetti_on_reset_subtitle"))
                    },
                    optionLabel: { option in
                        Text(option.label)
                    })
            } header: {
                Text(L("section_celebrations"))
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .scrollContentBackground(.hidden)
        .background(FocusResigningBackground())
    }
}
