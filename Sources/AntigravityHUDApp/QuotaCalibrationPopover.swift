import HUDShaders
import SwiftUI
import TelemetryCore

struct QuotaCalibrationPopover: View {
    @ObservedObject var appState: HUDAppState
    @Environment(\.dismiss) private var dismiss

    @State private var primaryPercent: Double = 85
    @State private var primaryResetHours: Double = 4.5
    @State private var secondaryPercent: Double = 95
    @State private var secondaryResetHours: Double = 5.0
    @State private var didSeedFromState = false

    private var hasClaudeBuckets: Bool {
        appState.snapshot.quotas.contains { $0.id.lowercased().hasPrefix("3p-") }
            || appState.engine.calibratedQuotas.contains { $0.id.lowercased().hasPrefix("3p-") }
    }

    var body: some View {
        let theme = appState.theme
        let calibratingClaude = hasClaudeBuckets
        let primaryTitle = calibratingClaude ? "CLAUDE / 3P 5H POOL" : "FRONTIER / PRO POOL"
        let secondaryTitle = calibratingClaude ? "CLAUDE / 3P WEEKLY" : "FLASH / FAST POOL"
        let secondaryMaxHours: Double = calibratingClaude ? 168.0 : 24.0
        let secondaryStep: Double = calibratingClaude ? 1.0 : (1.0 / 12.0)

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(theme.primary)
                Text(calibratingClaude ? "CALIBRATE CLAUDE / 3P RINGS" : "CALIBRATE QUOTA RINGS")
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(theme.textSecondary)
                }
                .buttonStyle(.plain)
            }

            Text(
                calibratingClaude
                    ? "Antigravity CLI doesn't always refresh 3P/Claude quotas live. Match Antigravity Settings → Models here (down to 0% if exhausted)."
                    : "Match the bars in Antigravity Settings → Models, or enable the Live CLI Hook for automatic exact quota telemetry."
            )
            .font(.system(size: 11))
            .foregroundStyle(theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)

            Divider().overlay(theme.primary.opacity(0.2))

            // Primary Pool Calibration (Claude/3P 5h or Frontier)
            calibrationBlock(
                title: primaryTitle,
                percent: $primaryPercent,
                resetHours: $primaryResetHours,
                maxHours: calibratingClaude ? 5.0 : 24.0,
                stepHours: 1.0 / 12.0,
                accent: theme.primary,
                theme: theme
            )

            // Secondary Pool Calibration (Claude/3P Weekly or Flash)
            calibrationBlock(
                title: secondaryTitle,
                percent: $secondaryPercent,
                resetHours: $secondaryResetHours,
                maxHours: secondaryMaxHours,
                stepHours: secondaryStep,
                accent: theme.accent,
                theme: theme
            )

            Divider().overlay(theme.primary.opacity(0.2))

            HStack(spacing: 8) {
                Button {
                    appState.toggleCLIStatusLineHook()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: appState.snapshot.hookInstalled ? "checkmark.seal.fill" : "bolt.fill")
                        Text(appState.snapshot.hookInstalled ? "CLI Hook Active" : "Enable CLI Hook")
                    }
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7).fill(theme.accent.opacity(0.16)))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(theme.accent.opacity(0.5), lineWidth: 0.8))
                    .foregroundStyle(theme.accent)
                }
                .buttonStyle(.plain)

                Spacer()

                Button("Reset Auto") {
                    appState.engine.clearCalibratedQuotas()
                    TelemetryAudio.shared.playModeSwitch()
                    appState.showToast(icon: "arrow.counterclockwise", message: "QUOTA RINGS RESET TO AUTO")
                    dismiss()
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(theme.textSecondary)
                .buttonStyle(.plain)

                Button {
                    if calibratingClaude {
                        appState.engine.setCalibratedQuota(
                            id: "3p-5h",
                            label: "Claude/3P 5h",
                            remainingFraction: primaryPercent / 100.0,
                            resetHours: primaryResetHours
                        )
                        appState.engine.setCalibratedQuota(
                            id: "3p-weekly",
                            label: "Claude/3P Wk",
                            remainingFraction: secondaryPercent / 100.0,
                            resetHours: secondaryResetHours
                        )
                    } else {
                        appState.engine.setCalibratedQuota(
                            id: "frontier-pool",
                            label: "Frontier 5h",
                            remainingFraction: primaryPercent / 100.0,
                            resetHours: primaryResetHours
                        )
                        appState.engine.setCalibratedQuota(
                            id: "flash-pool",
                            label: "Flash 5h",
                            remainingFraction: secondaryPercent / 100.0,
                            resetHours: secondaryResetHours
                        )
                    }
                    TelemetryAudio.shared.playPinSound()
                    appState.showToast(icon: "dial.high.fill", message: "QUOTA RINGS CALIBRATED")
                    dismiss()
                } label: {
                    Text("Apply")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 7).fill(theme.primary.opacity(0.28)))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(theme.primary.opacity(0.8), lineWidth: 0.9))
                        .foregroundStyle(theme.textPrimary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(width: 344)
        .background(Color(red: 0.04, green: 0.06, blue: 0.10))
        .onAppear {
            guard !didSeedFromState else { return }
            didSeedFromState = true
            if hasClaudeBuckets {
                let c5h = appState.engine.calibratedQuotas.first { $0.id == "3p-5h" }
                    ?? appState.snapshot.quotas.first { $0.id == "3p-5h" }
                if let c5h {
                    primaryPercent = c5h.isUnsynced ? 0 : (c5h.remainingFraction * 100.0).rounded()
                    primaryResetHours = c5h.resetInSeconds.map { Self.snappedResetHours(fromSeconds: $0, maxHours: 5.0) } ?? 5.0
                }
                let cWk = appState.engine.calibratedQuotas.first { $0.id == "3p-weekly" }
                    ?? appState.snapshot.quotas.first { $0.id == "3p-weekly" }
                if let cWk {
                    secondaryPercent = cWk.isUnsynced ? 0 : (cWk.remainingFraction * 100.0).rounded()
                    secondaryResetHours = cWk.resetInSeconds.map { Self.snappedResetHours(fromSeconds: $0, maxHours: 168.0, step: 1.0) } ?? 168.0
                }
            } else {
                let source = appState.engine.calibratedQuotas.isEmpty ? appState.snapshot.quotas : appState.engine.calibratedQuotas
                if let frontier = source.first(where: { $0.id == "frontier-pool" }) ?? source.first {
                    primaryPercent = (frontier.remainingFraction * 100.0).rounded()
                    if let secs = frontier.resetInSeconds {
                        primaryResetHours = Self.snappedResetHours(fromSeconds: secs)
                    }
                }
                if let flash = source.first(where: { $0.id == "flash-pool" }) ?? source.dropFirst().first {
                    secondaryPercent = (flash.remainingFraction * 100.0).rounded()
                    if let secs = flash.resetInSeconds {
                        secondaryResetHours = Self.snappedResetHours(fromSeconds: secs)
                    }
                }
            }
        }
    }

    private static let resetTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    private static func snappedResetHours(
        fromSeconds secs: TimeInterval,
        maxHours: Double = 24.0,
        step: Double = 1.0 / 12.0
    ) -> Double {
        let rawHours = min(max(secs / 3600.0, step), maxHours)
        return min(max((rawHours / step).rounded() * step, step), maxHours)
    }

    @ViewBuilder
    private func calibrationBlock(
        title: String,
        percent: Binding<Double>,
        resetHours: Binding<Double>,
        maxHours: Double,
        stepHours: Double,
        accent: Color,
        theme: HUDTheme
    ) -> some View {
        let now = Date()
        let resetSecs = (resetHours.wrappedValue * 3600.0).rounded()
        let durationText = HUDFormatters.countdown(resetTime: nil, fallbackSeconds: resetSecs, now: now)
        let resetClockText = Self.resetTimeFormatter.string(from: now.addingTimeInterval(resetSecs))

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(accent)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(Int(percent.wrappedValue.rounded()))% · \(durationText) (\(resetHours.wrappedValue > 24 ? "Resets in \(durationText)" : "Resets \(resetClockText)"))")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
            }

            HStack(spacing: 8) {
                Text("REM")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: 28, alignment: .leading)
                Slider(value: percent, in: 0...100, step: 1)
                    .tint(accent)
            }

            HStack(spacing: 8) {
                Text("RST")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: 28, alignment: .leading)
                Slider(value: resetHours, in: stepHours...maxHours, step: stepHours)
                    .tint(theme.secondary)
            }
        }
    }
}
