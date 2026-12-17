import SwiftUI

/// Alerts the owner hid, by id, with when they were hidden. Each comes back after a week.
enum HiddenAlerts {
    static let key = "sparc.hiddenAlerts.v1"
    static let hideFor: TimeInterval = 7 * 86_400

    static func decode(_ raw: String) -> [String: Date] {
        var result: [String: Date] = [:]
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let seconds = TimeInterval(parts[1]) else { continue }
            result[String(parts[0])] = Date(timeIntervalSince1970: seconds)
        }
        return result
    }
    static func encode(_ value: [String: Date], now: Date) -> String {
        value.filter { now.timeIntervalSince($0.value) < hideFor }
            .map { "\($0.key.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " "))\t\(Int($0.value.timeIntervalSince1970))" }
            .sorted().joined(separator: "\n")
    }
    static func isHidden(_ alert: BoxAlert, in raw: String, now: Date) -> Bool {
        guard alert.dismissible, let at = decode(raw)[alert.id] else { return false }
        return now.timeIntervalSince(at) < hideFor
    }
}

/// One alert: what's wrong in a few words, and the button that fixes it.
struct BoxAlertRow: View {
    let alert: BoxAlert
    var busy = false
    var detailLines = 2
    let onAction: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: alert.symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(alert.title).sparcFont(15, weight: .semibold)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = alert.detail {
                    Text(detail).sparcFont(13).foregroundStyle(SPARCTheme.muted)
                        .lineLimit(detailLines)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 6)
            if let action = alert.action {
                Button(action: onAction) {
                    ZStack {
                        Text(action.title).opacity(busy ? 0 : 1)
                        if busy { ProgressView().controlSize(.small).tint(SPARCTheme.onSpark) }
                    }
                    .sparcFont(14, weight: .semibold)
                    .foregroundStyle(SPARCTheme.onSpark)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 34)
                    .background(SPARCTheme.spark, in: Capsule())
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SPARCPressStyle())
                .disabled(busy)
                .accessibilityLabel(action.title)
                .accessibilityIdentifier("alert.\(alert.id).action")
            }
        }
    }

    private var tint: Color { alert.tone == .warning ? SPARCTheme.warning : SPARCTheme.muted }
}

/// Home's alert box: the most important alert, and how many more there are.
struct BoxAlertBanner: View {
    let alerts: [BoxAlert]
    let busyID: String?
    let onAction: (BoxAlert) -> Void
    let onShowAll: () -> Void

    var body: some View {
        if let first = alerts.first {
            VStack(spacing: 0) {
                BoxAlertRow(alert: first, busy: busyID == first.id, detailLines: 2) { onAction(first) }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                if alerts.count > 1 {
                    Rectangle().fill(SPARCTheme.line).frame(height: 1)
                    Button(action: onShowAll) {
                        HStack {
                            Text("\(alerts.count - 1) more").sparcFont(13.5, weight: .semibold).foregroundStyle(SPARCTheme.muted)
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(SPARCTheme.tertiary)
                        }
                        .padding(.horizontal, 16).frame(minHeight: 42)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SPARCPressStyle())
                    .accessibilityIdentifier("home.alerts.more")
                }
            }
            .frame(maxWidth: .infinity)
            .background(SPARCTheme.warning.opacity(first.tone == .warning ? 0.06 : 0),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .sparcSurface(radius: 20)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home.alertBox")
        }
    }
}

/// Every alert, with the hidden ones below.
struct BoxAlertsSheet: View {
    let alerts: [BoxAlert]
    let hiddenRaw: String
    let now: Date
    let busyID: String?
    let onAction: (BoxAlert) -> Void
    let onHide: (BoxAlert, Bool) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let hidden = alerts.filter { HiddenAlerts.isHidden($0, in: hiddenRaw, now: now) }
        let shown = alerts.filter { !HiddenAlerts.isHidden($0, in: hiddenRaw, now: now) }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if alerts.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "checkmark.seal").font(.system(size: 34, weight: .semibold))
                                .foregroundStyle(SPARCTheme.spark)
                            Text("All good").sparcFont(17, weight: .semibold).foregroundStyle(SPARCTheme.muted)
                        }
                        .frame(maxWidth: .infinity, minHeight: 260)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("alerts.empty")
                    }
                    ForEach(shown) { alert in card(alert, hidden: false) }
                    if !hidden.isEmpty {
                        Text("Hidden").sparcFont(13, weight: .semibold).foregroundStyle(SPARCTheme.muted)
                            .padding(.top, 10)
                        ForEach(hidden) { alert in card(alert, hidden: true).opacity(0.6) }
                    }
                }
                .padding(16)
                .frame(maxWidth: 640).frame(maxWidth: .infinity)
            }
            .background(SPARCTheme.background)
            .navigationTitle("Alerts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .tint(.white)
        .presentationDetents([.medium, .large])
    }

    private func card(_ alert: BoxAlert, hidden: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            BoxAlertRow(alert: alert, busy: busyID == alert.id, detailLines: 4) { onAction(alert) }
            if alert.dismissible {
                Button(hidden ? "Show on Home" : "Hide for a week") { onHide(alert, !hidden) }
                    .sparcFont(13, weight: .semibold).foregroundStyle(SPARCTheme.tertiary)
                    .padding(.leading, 48).frame(minHeight: 30)
                    .accessibilityIdentifier("alert.\(alert.id).hide")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sparcSurface(radius: 20)
    }
}

/// The bell on Home, with the number of alerts that need you.
struct BoxAlertBell: View {
    let count: Int
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: count > 0 ? "bell.badge" : "bell")
                .symbolRenderingMode(.palette)
                .foregroundStyle(count > 0 ? SPARCTheme.warning : .white, .white)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 46, height: 46)
                .background(Color(white: 14 / 255), in: Circle())
                .overlay(Circle().stroke(Color(white: 38 / 255)))
                .contentShape(Circle())
        }
        .buttonStyle(SPARCPressStyle())
        .accessibilityLabel(count > 0 ? "Alerts, \(count)" : "Alerts")
        .accessibilityIdentifier("home.alerts")
    }
}
