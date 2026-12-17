import SwiftUI
import UIKit

/// Settings → SPARC box → Software Update. Everything shown comes from the box; a choice goes to the box,
/// which installs only when charging is safe and undoes the update itself if its checks fail.
struct SoftwareUpdateView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var updates: SoftwareUpdates
    @EnvironmentObject private var push: PushAlerts
    @Environment(\.sparcToast) private var toast
    @Environment(\.openURL) private var openURL
    @State private var confirmInstall = false
    @State private var confirmDecline = false

    private static let times = [1320, 1380, 0, 60, 120, 180, 240, 300]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let message = updates.errorMessage { notice(message).padding(.bottom, 12) }
                if updates.supported == false {
                    header(symbol: "shippingbox", title: "Legacy version", detail: SoftwareUpdateRequest.legacyMessage)
                } else if let status = updates.status {
                    content(status)
                } else {
                    HStack(spacing: 10) {
                        ProgressView().tint(.white)
                        Text(store.isControllerConnected ? "Checking…" : "Connect to your SPARC box").foregroundStyle(SPARCTheme.muted)
                    }
                    .sparcFont(15)
                    .frame(maxWidth: .infinity, minHeight: 120)
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 40)
            .frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background(Color.black.ignoresSafeArea())
        .navigationTitle("Software Update")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await updates.perform(.check) }
        .task {
            await updates.refresh()
            await push.refreshPermission()
            // While something is happening on the box, follow it.
            while !Task.isCancelled, updates.status.map(Self.isBusy) == true {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                await updates.refresh()
            }
        }
    }

    private static func isBusy(_ status: SoftwareUpdateStatus) -> Bool {
        [.downloading, .verifying, .queued, .installing].contains(status.state)
    }

    // MARK: Pieces

    @ViewBuilder private func content(_ status: SoftwareUpdateStatus) -> some View {
        header(symbol: SoftwareUpdateWording.symbol(status.state), title: SoftwareUpdateWording.title(status),
               detail: jobDetail(status))
        facts(status).padding(.top, 12)
        if let offer = status.offer { offerCard(offer, status: status).padding(.top, 12) }
        else if let release = status.requestable { requestCard(release, status: status).padding(.top, 12) }
        if let result = status.lastResult, result.outcome != "deferred" { resultCard(result).padding(.top, 12) }
        if status.state != .unavailable {
            label("Automatic Updates")
            autoCard(status)
            label("Notifications")
            notifyCard(status)
        }
        SPARCActionButton(title: "Check Now", symbol: "arrow.clockwise", kind: .secondary, height: 48,
                          busy: updates.working == .check) {
            Task { await updates.perform(.check) }
        }
        .disabled(updates.working != nil || status.state == .unavailable)
        .padding(.top, 24)
        .accessibilityIdentifier("update.check")
    }

    private func jobDetail(_ status: SoftwareUpdateStatus) -> String? {
        if let job = status.job {
            if job.phase == "waiting", let next = SoftwareUpdateWording.date(job.nextChance) {
                return job.detail.map { "\($0) · next try \(SPARCFormat.time(next))" } ?? "Next try \(SPARCFormat.time(next))"
            }
            return job.detail
        }
        if status.state == .unavailable { return "Ask SPARC support for the one-time updater install." }
        if status.state == .offline { return "SPARC keeps your current version." }
        if status.state == .paused { return "Paused by SPARC" }
        return nil
    }

    private func header(symbol: String, title: String, detail: String?) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(SPARCTheme.spark)
                .frame(width: 52, height: 52)
                .background(SPARCTheme.spark.opacity(0.12), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).sparcFont(19, weight: .bold)
                if let detail { Text(detail).sparcFont(13).foregroundStyle(SPARCTheme.muted).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
            if let status = updates.status, Self.isBusy(status) { ProgressView().tint(.white) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sparcSurface(radius: 22)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("update.status")
    }

    private func facts(_ status: SoftwareUpdateStatus) -> some View {
        VStack(spacing: 0) {
            fact("SPARC box", store.boxName)
            if let board = status.box.boardName { divider; fact("Model", board) }
            divider; fact("Installed", status.installedText)
            if let latest = status.offer?.version ?? status.requestable?.version { divider; fact("Latest", latest) }
            if let previous = status.box.previous?.version { divider; fact("Previous", previous == "legacy" ? "Legacy" : previous) }
            divider; fact("Checked", SoftwareUpdateWording.date(status.lastCheck).map { SPARCFormat.ago($0) } ?? "Not yet")
        }
        .sparcSurface(radius: 22)
    }

    private func fact(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(SPARCTheme.muted)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing)
        }
        .sparcFont(15)
        .padding(.horizontal, 16).frame(minHeight: 46)
        .accessibilityElement(children: .combine)
    }

    private var divider: some View { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1).padding(.leading, 16) }

    private func releaseLines(version: String, size: Int?, published: String?, restart: Int?, notes: [String]?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("SPARC \(version)").sparcFont(17, weight: .bold)
            let details = [SoftwareUpdateWording.size(size),
                           SoftwareUpdateWording.date(published).map { "Released \(SoftwareUpdateWording.day($0))" },
                           SoftwareUpdateWording.restart(restart)].compactMap { $0 }
            if !details.isEmpty { Text(details.joined(separator: " · ")).sparcFont(13).foregroundStyle(SPARCTheme.muted) }
            if let notes, !notes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("•").foregroundStyle(SPARCTheme.spark)
                            Text(note).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .sparcFont(14)
            }
        }
    }

    private func offerCard(_ offer: SoftwareUpdateStatus.Offer, status: SoftwareUpdateStatus) -> some View {
        let installable = offer.status == "active" && offer.compatible != false && status.job == nil
        let decision = status.decision?.decision
        return VStack(alignment: .leading, spacing: 14) {
            releaseLines(version: offer.version, size: offer.size, published: offer.publishedAt,
                         restart: offer.restartSeconds, notes: offer.notes)
            if offer.compatible == false, let reason = offer.reason {
                Label(reason, systemImage: "exclamationmark.triangle").sparcFont(13).foregroundStyle(SPARCTheme.warning)
            }
            if let decision, decision != "later", let by = status.decision?.by {
                Text(decision == "tonight" ? "Tonight · chosen by \(by)" : "Chosen by \(by)").sparcFont(13).foregroundStyle(SPARCTheme.muted)
            }
            if installable {
                if decision != "install" {
                    SPARCActionButton(title: "Download and Install", symbol: "arrow.down.circle", kind: .primary, height: 50,
                                      busy: isWorking(.install)) { confirmInstall = true }
                        .accessibilityIdentifier("update.install")
                }
                if decision == nil || decision == "later" {
                    SPARCActionButton(title: "Install Tonight", symbol: "moon", kind: .secondary, height: 46,
                                      busy: isWorking(.tonight)) { choose(.tonight, offer) }
                        .accessibilityIdentifier("update.tonight")
                    HStack(spacing: 10) {
                        SPARCActionButton(title: "Remind Me Later", kind: .plain, height: 44, busy: isWorking(.later)) { choose(.later, offer) }
                            .accessibilityIdentifier("update.later")
                        SPARCActionButton(title: "Decline", kind: .danger, height: 44, busy: isWorking(.decline)) { confirmDecline = true }
                            .accessibilityIdentifier("update.decline")
                    }
                } else {
                    SPARCActionButton(title: "Decline", kind: .danger, height: 44, busy: isWorking(.decline)) { confirmDecline = true }
                        .accessibilityIdentifier("update.decline")
                }
            }
        }
        .disabled(updates.working != nil)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sparcSurface(radius: 22)
        .confirmationDialog("Install SPARC \(offer.version)?", isPresented: $confirmInstall, titleVisibility: .visible) {
            Button("Download and Install") { choose(.install, offer) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("SPARC waits until charging is safe. \(SoftwareUpdateWording.restart(offer.restartSeconds) ?? "It restarts briefly").")
        }
        .confirmationDialog("Decline SPARC \(offer.version)?", isPresented: $confirmDecline, titleVisibility: .visible) {
            Button("Decline", role: .destructive) { choose(.decline, offer) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your SPARC box keeps \(status.installedText).")
        }
    }

    private func requestCard(_ release: SoftwareUpdateStatus.Release, status: SoftwareUpdateStatus) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            releaseLines(version: release.version ?? release.releaseId, size: release.size, published: release.publishedAt,
                         restart: nil, notes: release.notes)
            if let request = status.request {
                Label(request.status == "declined" ? "Request declined" : "Requested · waiting for SPARC",
                      systemImage: request.status == "declined" ? "xmark.circle" : "paperplane")
                    .sparcFont(14, weight: .semibold)
                    .foregroundStyle(request.status == "declined" ? SPARCTheme.warning : SPARCTheme.mint)
            } else {
                SPARCActionButton(title: "Request Update", symbol: "paperplane", kind: .primary, height: 48,
                                  busy: updates.working == .request(releaseId: release.releaseId)) {
                    Task {
                        await updates.perform(.request(releaseId: release.releaseId))
                        if updates.errorMessage == nil { toast("Requested") }
                    }
                }
                .disabled(updates.working != nil)
                .accessibilityIdentifier("update.request")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sparcSurface(radius: 22)
    }

    private func resultCard(_ result: SoftwareUpdateStatus.Result) -> some View {
        let (symbol, title, tint): (String, String, Color) = switch result.outcome {
        case "installed": ("checkmark.circle", "Installed \(result.version ?? "")", SPARCTheme.spark)
        case "rolled_back": ("arrow.uturn.backward.circle", "Rolled back", SPARCTheme.warning)
        case "cancelled": ("xmark.circle", "Cancelled", SPARCTheme.muted)
        default: ("exclamationmark.triangle", "Didn't install", SPARCTheme.danger)
        }
        let previous = result.previous?.version.map { $0 == "legacy" ? "Legacy" : $0 }
        let when = SoftwareUpdateWording.date(result.at).map { SPARCFormat.ago($0) }
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).sparcFont(15, weight: .semibold)
                if let reason = result.reason { Text(reason).sparcFont(13).foregroundStyle(SPARCTheme.muted).fixedSize(horizontal: false, vertical: true) }
                if result.outcome == "rolled_back", let previous { Text("Back on \(previous)").sparcFont(13).foregroundStyle(SPARCTheme.muted) }
                if let when { Text(when).sparcFont(12).foregroundStyle(SPARCTheme.tertiary) }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sparcSurface(radius: 22)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("update.lastResult")
    }

    private func autoCard(_ status: SoftwareUpdateStatus) -> some View {
        let minutes = status.auto.preferredMinutes
        let times = Self.times.contains(minutes) ? Self.times : Self.times + [minutes]
        return VStack(spacing: 0) {
            Toggle(isOn: Binding(get: { status.auto.enabled }, set: { value in
                Task { await updates.perform(.setAuto(enabled: value, preferredMinutes: nil)) }
            })) {
                Label("Automatic Updates", systemImage: "arrow.triangle.2.circlepath").sparcFont(15, weight: .semibold)
            }
            .tint(SPARCTheme.spark)
            .padding(.horizontal, 16).frame(minHeight: 52)
            .accessibilityIdentifier("update.auto")
            if status.auto.enabled {
                divider
                Picker(selection: Binding(get: { minutes }, set: { value in
                    Task { await updates.perform(.setAuto(enabled: true, preferredMinutes: value)) }
                })) {
                    ForEach(times, id: \.self) { Text(SoftwareUpdateWording.time(minutes: $0)).tag($0) }
                } label: {
                    Label("Install around", systemImage: "clock").sparcFont(15)
                }
                .tint(SPARCTheme.muted)
                .padding(.horizontal, 16).frame(minHeight: 48)
                .accessibilityIdentifier("update.autoTime")
            }
        }
        .disabled(updates.working != nil)
        .sparcSurface(radius: 22)
    }

    private func notifyCard(_ status: SoftwareUpdateStatus) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Toggle(isOn: Binding(get: { status.notify ?? true }, set: { value in
                Task { await updates.perform(.setNotify(enabled: value)) }
            })) {
                Label("Update Notifications", systemImage: "bell").sparcFont(15, weight: .semibold)
            }
            .tint(SPARCTheme.spark)
            .disabled(updates.working != nil || status.notify == nil)
            .padding(.horizontal, 16).frame(minHeight: 52)
            .accessibilityIdentifier("update.notify")
            if push.denied, status.notify != false {
                divider
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: {
                    HStack {
                        Text("Off in iOS Settings").foregroundStyle(SPARCTheme.warning)
                        Spacer()
                        Image(systemName: "arrow.up.forward").foregroundStyle(SPARCTheme.muted)
                    }
                    .sparcFont(14)
                    .padding(.horizontal, 16).frame(minHeight: 44)
                }
                .buttonStyle(SPARCPressStyle())
            }
        }
        .sparcSurface(radius: 22)
    }

    private func label(_ title: String) -> some View {
        Text(title)
            .sparcFont(12, weight: .semibold).tracking(1)
            .textCase(.uppercase)
            .foregroundStyle(SPARCTheme.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 22).padding(.bottom, 8).padding(.horizontal, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func notice(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(SPARCTheme.danger).accessibilityHidden(true)
            Text(message).sparcFont(13).foregroundStyle(SPARCTheme.dangerText).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SPARCTheme.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func isWorking(_ choice: SoftwareUpdateRequest.Choice) -> Bool {
        if case .decide(_, let current) = updates.working { return current == choice }
        return false
    }

    private func choose(_ choice: SoftwareUpdateRequest.Choice, _ offer: SoftwareUpdateStatus.Offer) {
        Task {
            await updates.perform(.decide(offer: offer, choice: choice))
            guard updates.errorMessage == nil else { return }
            switch choice {
            case .install: toast("Installing when charging is safe")
            case .tonight: toast("Installs tonight")
            case .later: toast("We'll remind you")
            case .decline: toast("Declined")
            }
        }
    }
}

/// The row in Settings → SPARC box that opens Software Update, with a dot when there's something to see.
struct SoftwareUpdateRow: View {
    @EnvironmentObject private var updates: SoftwareUpdates

    var body: some View {
        NavigationLink { SoftwareUpdateView() } label: {
            HStack(spacing: 14) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(SPARCTheme.spark)
                    .frame(width: 36, height: 36)
                    .background(SPARCTheme.spark.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Software Update").sparcFont(15, weight: .semibold)
                    Text(subtitle).sparcFont(12.5).foregroundStyle(SPARCTheme.muted)
                }
                Spacer(minLength: 8)
                if updates.status?.needsAttention == true {
                    Circle().fill(SPARCTheme.danger).frame(width: 9, height: 9).accessibilityLabel("Needs attention")
                }
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color(white: 0.43)).accessibilityHidden(true)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .sparcSurface(radius: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(SPARCPressStyle())
        .accessibilityIdentifier("profile.softwareUpdate")
        .task { await updates.refreshIfNeeded() }
    }

    private var subtitle: String {
        if updates.supported == false { return "Legacy version" }
        guard let status = updates.status else { return "Version and updates" }
        return status.state == .upToDate ? "Up to date · \(status.installedText)" : SoftwareUpdateWording.title(status)
    }
}
