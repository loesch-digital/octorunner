import CoreModels
import SwiftUI

struct HistoryRetentionSettings: View {
    @Environment(AppPreferencesStore.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        SettingsCard("History retention", symbol: "clock",
                     subtitle: "OctoRunner automatically removes older entries from its local database. Running jobs and unreviewed local job failures are kept.") {
            Picker(selection: $preferences.historyRetention.jobDays) {
                options
            } label: {
                Text("Completed jobs and workflows", bundle: .module)
            }
            Picker(selection: $preferences.historyRetention.auditDays) {
                options
            } label: {
                Text("Audit entries", bundle: .module)
            }
        }
    }

    @ViewBuilder private var options: some View {
        ForEach(HistoryRetentionPolicy.periods, id: \.self) { days in
            Text("\(days) days", bundle: .module).tag(Optional(days))
        }
        Text("Unlimited", bundle: .module).tag(nil as Int?)
    }
}
