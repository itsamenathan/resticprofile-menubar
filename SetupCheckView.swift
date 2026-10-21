import SwiftUI

struct SetupCheckView: View {
    @ObservedObject var store: ScheduleStore
    let back: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Button(action: back) { Image(systemName: "chevron.left").frame(width: 30, height: 30) }.buttonStyle(.plain).accessibilityLabel("Back to jobs")
                Text("Check setup").font(.system(size: 24, weight: .medium, design: .rounded))
                Spacer()
                Button("Check again") { store.rescan() }.buttonStyle(.bordered)
            }
            Text("Checks local files and launchd state. No backup commands run and no settings change.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if store.jobs.isEmpty { Text("No user LaunchAgent schedules found. Create a schedule with resticprofile, then rescan.").font(.system(size: 13)) }
                    ForEach(store.jobs) { status in
                        VStack(alignment: .leading, spacing: 12) {
                            Text(status.job.title).font(.system(size: 14, weight: .semibold))
                            ForEach(SetupCheck.inspect(job: status.job, statusAvailable: status.statusAvailable, isLoaded: status.isLoaded, isPaused: status.isPaused)) { check in
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: symbol(check.level)).foregroundStyle(color(check.level)).frame(width: 16).padding(.top, 1)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(check.title).font(.system(size: 12, weight: .medium))
                                        Text(check.detail).font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
                                    }
                                }
                            }
                        }.padding(18).frame(maxWidth: .infinity, alignment: .leading).background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
                    }
                    if let error = store.errorMessage { Text(error).font(.system(size: 12)).foregroundStyle(.orange) }
                }
            }
        }.padding(24)
    }

    private func symbol(_ level: SetupCheck.Level) -> String {
        switch level { case .passed: "checkmark.circle.fill"; case .info: "info.circle"; case .warning: "exclamationmark.triangle"; case .failed: "xmark.circle.fill" }
    }
    private func color(_ level: SetupCheck.Level) -> Color {
        switch level { case .passed: .mint; case .info: .secondary; case .warning: .orange; case .failed: .red }
    }
}
