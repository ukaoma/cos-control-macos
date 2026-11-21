import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

// Connect your AI's views (onboarding P1): the rows, the Welcome step, the card the menu-bar panel shows in place,
// and the small guide rows that sit with it (the session pet introduction, Jev, glasses). House rules: 390pt-safe, no
// eyebrow labels, no pill rows, inline cards and never sheets; a status is a dot and a word. Logic lives in
// ProviderConnectModel.swift.

extension DockPresence {
    /// Dock (a regular app) or menu bar only (an accessory app). The menu-bar icon is there either way.
    @MainActor static func apply(_ mode: Mode) {
        _ = NSApp.setActivationPolicy(mode == .dock ? .regular : .accessory)
    }
}

/// Receives the Dock click (and opening COS Control again from Finder or Spotlight) and applies the Dock setting at
/// launch. COSControlApp wires `onReopen`.
@MainActor
final class COSAppDelegate: NSObject, NSApplicationDelegate {
    static var onTerminate: (@MainActor () -> Void)?
    func applicationWillTerminate(_ notification: Notification) { Self.onTerminate?() }
    static var onReopen: (@MainActor () -> Void)?
    static var onOpenActivity: (@MainActor () -> Void)?
    static var onSetupGuide: (@MainActor () -> Void)?
    static var onSettings: (@MainActor () -> Void)?
    static var recordingAvailable: (@MainActor () -> Bool)?
    static var onOpenRecording: (@MainActor () -> Void)?
    @objc func dockOpenRecording() { Self.onOpenRecording?() }

    /// Right-click on the Dock icon: Open Activity, Setup guide…, Settings….
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { Self.makeDockMenu(target: self) }
    @objc func dockOpenActivity() { Self.onOpenActivity?() }
    @objc func dockSetupGuide() { Self.onSetupGuide?() }
    @objc func dockSettings() { Self.onSettings?() }

    func applicationWillFinishLaunching(_ notification: Notification) {
        DockPresence.apply(DockPresence.mode(stored: UserDefaults.standard.string(forKey: DockPresence.modeKey)))
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Self.onReopen?()
        return false
    }

    /// Cmd-Tab into COS Control with nothing on screen opens Activity, as a Dock click does. Checked a moment later,
    /// so the menu-bar panel opening (which also activates the app) is never mistaken for it.
    static var panelVisible: (@MainActor () -> Bool)?
    func applicationDidBecomeActive(_ notification: Notification) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            let visible = NSApp.windows.filter { window in
                let name = String(describing: type(of: window))
                return window.isVisible && !(window is NSPanel) && window.level == .normal
                    && !name.contains("StatusBar") && !name.contains("MenuBarExtra")
            }.count
            let mode = DockPresence.mode(stored: UserDefaults.standard.string(forKey: DockPresence.modeKey))
            if DockPresence.openActivityOnActivate(mode: mode, visibleWindows: visible, panelVisible: Self.panelVisible?() ?? false) {
                Self.onReopen?()
            }
        }
    }
}

private func toneColor(_ tone: ProviderTone) -> Color {
    switch tone {
    case .good: COSPalette.green
    case .needsYou: COSPalette.amber
    case .neutral, .optional: COSPalette.muted
    }
}

struct ProviderStatusMark: View {
    let row: ProviderRowModel
    var body: some View {
        HStack(spacing: 5) {
            if row.waiting {
                ProgressView().controlSize(.mini)
            } else {
                Circle().fill(toneColor(row.tone)).frame(width: 7, height: 7)
            }
            Text(row.status)
                .font(COSType.body(11, weight: row.tone == .needsYou ? .semibold : .regular))
                .foregroundStyle(row.tone == .good || row.tone == .needsYou ? toneColor(row.tone) : COSPalette.muted)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// A command with its Copy button. The text is selectable and wraps; nothing is truncated.
struct ProviderCommandLine: View {
    let command: String
    let copy: () -> Void
    @State private var copied = false

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(command)
                .font(COSType.mono(10.5))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(copied ? "Copied" : "Copy") {
                copy()
                copied = true
            }
            .buttonStyle(COSTextButtonStyle())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(COSPalette.raised, in: RoundedRectangle(cornerRadius: 7))
    }
}

/// One provider: its status, what to do next, the exact commands, and Pass to an installed AI app.
struct ProviderRowView: View {
    @ObservedObject var guide: ProviderGuide
    let provider: AIProvider
    /// Settings hub: the hub's type for the name and the line under it.
    @Environment(\.settingsHubHosted) private var hosted

    var body: some View {
        let row = guide.row(provider)
        let status = guide.report?.status(provider)
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(provider.title).font(COSType.body(hosted ? 14.5 : 12.5, weight: .semibold))
                Text(provider.cliName == provider.title ? "" : provider.cliName)
                    .font(COSType.body(10.5)).foregroundStyle(COSPalette.muted)
                Spacer(minLength: 6)
                ProviderStatusMark(row: row)
            }
            if let detail = row.detail {
                Text(detail)
                    .font(COSType.body(hosted ? 13 : 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if provider != .ollama, row.tone != .good, status != nil {
                Text(provider.usage).font(COSType.body(10.5)).foregroundStyle(COSPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            switch row.action {
            case .install: installSteps(status)
            case .signIn: signInSteps(status, row: row)
            case .none: EmptyView()
            }
        }
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func installSteps(_ status: ProviderLocalStatus?) -> some View {
        if let command = ProviderInstall.command(provider) {
            claudeInstallSteps(command, installing: guide.installing.contains(provider) && guide.row(provider).waiting)
        } else {
            if let command = provider.installCommand {
                Text("Install it in Terminal, no administrator password needed:")
                    .font(COSType.body(11)).foregroundStyle(.secondary)
                ProviderCommandLine(command: command) { guide.copy(command) }
            } else if provider == .codex {
                Text("Codex comes with the ChatGPT app for Mac. Install or update the app, then come back.")
                    .font(COSType.body(11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Button("Get \(provider == .claude ? "Claude Code" : provider.appName)") {
                    _ = guide.openURL(provider == .claude ? URL(string: "https://claude.com/product/claude-code")! : provider.downloadURL)
                }
                .buttonStyle(COSQuietButtonStyle())
                if provider != .ollama { passButton }
                Spacer(minLength: 0)
            }
            .padding(.top, 2)
        }
    }

    /// 0.5.387 (lane D1): Claude Code installs with one click. The exact command shows first and Copy stays as the manual
    /// path; Install types it into Terminal only when the person clicks it.
    @ViewBuilder private func claudeInstallSteps(_ command: String, installing: Bool) -> some View {
        if !installing {
            Text("COS can install \(provider.cliName) for you. Install opens Terminal and runs Claude's official installer, shown below. It installs into your home folder and needs no administrator password.")
                .font(COSType.body(11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        ProviderCommandLine(command: command) { guide.copy(command) }
        HStack(spacing: 12) {
            if installing {
                Button("Run it again") { Task { await guide.install(provider) } }.buttonStyle(COSQuietButtonStyle()).disabled(guide.installStarting.contains(provider))
                Button("Stop waiting") { guide.stopWaiting(provider) }.buttonStyle(COSTextButtonStyle())
            } else {
                Button("Install \(provider.cliName)") { Task { await guide.install(provider) } }.buttonStyle(COSPrimaryButtonStyle()).disabled(guide.installStarting.contains(provider))
                passButton
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
    }

    @ViewBuilder private func signInSteps(_ status: ProviderLocalStatus?, row: ProviderRowModel) -> some View {
        if let command = ProviderLogin.command(provider, binaryPath: status?.binaryPath) {
            if !row.waiting {
                Text("Sign in so Sessions and Continue work. Sign in opens Terminal and runs this command for you:")
                    .font(COSType.body(11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ProviderCommandLine(command: command) { guide.copy(command) }
        }
        HStack(spacing: 12) {
            if row.waiting {
                Button("Open Terminal again") { Task { await guide.signIn(provider) } }.buttonStyle(COSQuietButtonStyle())
                Button("Stop waiting") { guide.stopWaiting(provider) }.buttonStyle(COSTextButtonStyle())
            } else if guide.expired.contains(provider) {
                Button("Check again") { Task { await guide.checkAgain(provider) } }.buttonStyle(COSPrimaryButtonStyle())
                Button("Sign in") { Task { await guide.signIn(provider) } }.buttonStyle(COSQuietButtonStyle())
                // 0.5.388 (C1): Skip only while another AI reads signed in (ProviderGate.skipAllowed, in row.canSkip).
                if row.canSkip {
                    Button("Skip for now") { guide.skip(provider) }.buttonStyle(COSTextButtonStyle())
                }
            } else {
                Button("Sign in") { Task { await guide.signIn(provider) } }.buttonStyle(COSPrimaryButtonStyle())
                if row.canSkip {
                    Button("Skip for now") { guide.skip(provider) }.buttonStyle(COSTextButtonStyle())
                }
                passButton
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
    }

    @ViewBuilder private var passButton: some View {
        if provider != .ollama, let app = ProviderPass.target(for: provider, installedApps: guide.installedApps) {
            Button("Pass to \(app.appName)") {
                var generator = SystemRandomNumberGenerator()
                guide.pass(provider, to: app, tag: ProviderPass.newTag(using: &generator))
            }
            .buttonStyle(COSTextButtonStyle())
            .help("Opens a new \(app.appName) chat with COS's setup steps filled in. Nothing is sent until you press Send there.")
        }
    }
}

/// The rows, shared by the Welcome step and the panel card. Ollama is last and optional.
struct ProviderConnectList: View {
    @ObservedObject var guide: ProviderGuide
    var includeOllama = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array((includeOllama ? AIProvider.allCases : AIProvider.agents).enumerated()), id: \.element.id) { index, provider in
                if index > 0 { Divider() }
                ProviderRowView(guide: guide, provider: provider)
            }
        }
    }
}

/// Polls only while it is on screen (its own task ends when it goes away): every 3 s, backing off to 15 s, never past
/// 15 minutes. Reads the app list once on appear.
private struct ProviderPolling: ViewModifier {
    @ObservedObject var guide: ProviderGuide
    func body(content: Content) -> some View {
        content
            .task(id: guide.waiting.count) {
                guide.refreshApps()
                await guide.poll()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await guide.refresh() }
            }
    }
}

extension View {
    func providerPolling(_ guide: ProviderGuide) -> some View { modifier(ProviderPolling(guide: guide)) }
}

/// The Welcome window's Connect your AI step, before Get started.
struct ConnectYourAIStep: View {
    @ObservedObject var guide: ProviderGuide
    let setupProviderInstalled: Bool
    let busy: Bool
    let failed: Bool
    /// Re-reads Get started's gate (the helper's setupProviderInstalled) when a CLI appears while this is open.
    let recheckGate: () -> Void
    let getStarted: () -> Void

    private var line: ProviderGate.Line {
        ProviderGate.line(setupProviderInstalled: setupProviderInstalled, report: guide.report, skipped: guide.skipped)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connect your AI").font(COSType.body(18, weight: .semibold))
            Text("COS works through the AI plan you already have. Install one, then sign in, so Sessions and Continue work from the start.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ProviderConnectList(guide: guide)
                .padding(.horizontal, 14)
                .background(COSPalette.card, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(COSPalette.line, lineWidth: 1))
            if let notice = guide.notice {
                Text(notice).font(COSType.body(12)).foregroundStyle(COSPalette.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = guide.error {
                Text(error).font(COSType.body(12)).foregroundStyle(COSPalette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // 0.5.388 (C1): setup proves one signed-in AI at its last step, so the line says so before (ProviderGate.line).
            switch line {
            case .install:
                Text("Install Claude Code, Codex or Cursor Agent to continue. This list updates by itself.")
                    .font(COSType.body(12)).foregroundStyle(.secondary)
            case .needsSignedIn:
                Text(ProviderGate.needsSignedInWords)
                    .font(COSType.body(12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .signInOrSkip:
                Text("Sign in to each AI you installed, or choose Skip for now.")
                    .font(COSType.body(12)).foregroundStyle(.secondary)
            case .getStarted:
                Text("Get started downloads the COS components and starts them. You do not set up a server yourself.")
                    .font(COSType.body(12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 14) {
                // The hard gate is unchanged from 0.5.267: installed. Sign-in never disables Get started.
                if ProviderGate.getStartedPrimary(line) {
                    Button(failed ? "Try again" : "Get started") { getStarted() }
                        .buttonStyle(COSPrimaryButtonStyle())
                        .disabled(!ProviderGate.getStartedEnabled(setupProviderInstalled: setupProviderInstalled, busy: busy))
                } else {
                    Button(failed ? "Try again" : "Get started") { getStarted() }
                        .buttonStyle(COSQuietButtonStyle())
                        .disabled(!ProviderGate.getStartedEnabled(setupProviderInstalled: setupProviderInstalled, busy: busy))
                }
                Button("Check again") { Task { await guide.refresh() } }
                    .buttonStyle(COSTextButtonStyle())
            }
        }
        .providerPolling(guide)
        // Re-read Get started's gate only when the set of installed CLIs changes, never on every poll.
        .onChange(of: Set(AIProvider.agents.filter { guide.report?.status($0)?.installed == true })) { _, installed in
            if !installed.isEmpty && !setupProviderInstalled { recheckGate() }
        }
    }
}

/// The card the menu-bar panel shows in place (its own route flag, `guide.panelRouteActive`, written only by
/// `openInPanel` and `closePanelRoute`).
struct ProviderConnectCard: View {
    @ObservedObject var guide: ProviderGuide
    @ObservedObject var model: ControllerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Setup guide").font(COSType.display(13, weight: .semibold))
                Text(SetupGuideRules.finishTitle(SetupGuideRules.rows(model.setupFacts(provider: guide, guide: model.setupGuide), skipped: model.setupGuide.skipped))
                        .replacingOccurrences(of: "Finish setup · ", with: ""))
                    .font(COSType.body(11)).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { guide.closePanelRoute() }.buttonStyle(COSTextButtonStyle())
            }
            Text("Each AI you sign in to can run your sessions. Skip any step and come back later.")
                .font(COSType.body(11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error = guide.error {
                Text(error).font(COSType.body(11)).foregroundStyle(COSPalette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SetupGuideView(model: model, provider: guide, guide: model.setupGuide, permissions: model.permissionGuide, pairing: model.glassesPairing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .background(COSPalette.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(COSPalette.line, lineWidth: 1))
    }
}

/// The panel line ("AI apps · 1 needs you") that opens the card in place.
struct PanelConnectAIRow: View {
    @ObservedObject var guide: ProviderGuide
    @ObservedObject var model: ControllerModel
    /// Settings hub: the hub's row (label and description on the left, the summary on the right).
    @Environment(\.settingsHubHosted) private var hosted

    var body: some View {
        Group {
            if guide.panelRouteActive {
                ProviderConnectCard(guide: guide, model: model)
            } else {
                Button { guide.openInPanel() } label: {
                    HStack(spacing: 8) {
                        if hosted {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Setup guide").font(COSType.body(14.5, weight: .semibold)).foregroundStyle(TodayInk.ink)
                                Text(SettingsHubCatalog.item("SG-01")?.detail ?? "").font(COSType.body(13)).foregroundStyle(TodayInk.sub)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        } else {
                        Label("Setup guide", systemImage: "sparkles")
                            .font(COSType.body(12, weight: .medium))
                        }
                        Spacer(minLength: 6)
                        if guide.needCount > 0 {
                            Circle().fill(COSPalette.amber).frame(width: 7, height: 7)
                        }
                        Text(guide.summary)
                            .font(COSType.body(hosted ? 13 : 11.5, weight: guide.needCount > 0 ? .semibold : .regular))
                            .foregroundStyle(guide.needCount > 0 ? COSPalette.amber : Color.secondary)
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Set up your AI, voice, glasses and permissions, one step at a time.")
                // One read for the summary; no polling until the card is open.
                .task { if guide.report == nil { await guide.refresh() } }
            }
        }
    }
}

/// A QR from CoreImage's CIQRCodeGenerator at correction level Q (contract, correction Q): one pixel per module, scaled
/// by a whole number so every module stays a square, and shown with interpolation off so it is crisp at any size.
@MainActor enum QRImage {
    private static var cache: [String: NSImage] = [:]

    /// `cached: false` (0.5.367, the phone sign-in QR): the link carries a one-use sign-in ticket, so its image is never kept.
    static func make(_ text: String, cached: Bool = true) -> NSImage? {
        if cached, let hit = cache[text] { return hit }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "Q"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let image = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        let result = NSImage(cgImage: image, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
        guard cached else { return result }
        if cache.count > 8 { cache.removeAll() }
        cache[text] = result
        return result
    }

    /// Modules per side (the generator's own margin included), for checks.
    static func modules(_ text: String) -> Int? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "Q"
        return filter.outputImage.map { Int($0.extent.width) }
    }
}

/// A QR on white, so it scans in dark mode too.
struct QRCodeView: View {
    let text: String
    let side: CGFloat
    /// What VoiceOver says (never the QR's own text, which carries the code and the address).
    var label = "QR code"
    /// Off for a QR that carries a secret (QRImage.make).
    var cached = true

    var body: some View {
        Group {
            if let image = QRImage.make(text, cached: cached) {
                Image(nsImage: image).interpolation(.none).resizable().aspectRatio(1, contentMode: .fit)
            } else {
                Color.clear
            }
        }
        .frame(width: side, height: side)
        .padding(12)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

/// The setup guide's Glasses section (contract 2026-10-09): Tailscale on this Mac, Tailscale on the iPhone, and the
/// pairing QR. Uncounted in Finish setup. Its task is the only thing that makes a code, so codes exist only while it
/// is on screen.
struct GlassesSetupRows: View {
    @ObservedObject var model: ControllerModel
    @ObservedObject var pairing: GlassesPairingState
    let openURL: (URL) -> Void
    /// Off in offscreen renders, which seed the state themselves.
    var polls = true

    var body: some View {
        let facts = pairing.facts(serverRunning: model.status.running, pairingSupported: model.status.pairingSupported)
        let rows = GlassesRules.rows(facts)
        VStack(alignment: .leading, spacing: 0) {
            GlassesRowView(row: rows[0]) {
                if rows[0].action == .getTailscale {
                    Button("Get Tailscale") { openURL(GlassesRules.tailscaleDownload) }.buttonStyle(COSPrimaryButtonStyle())
                } else if rows[0].action == .openTailscale {
                    Button("Open Tailscale") { openTailscale() }.buttonStyle(COSPrimaryButtonStyle())
                }
            }
            Divider()
            GlassesRowView(row: rows[1]) {
                if !rows[1].done {
                    HStack(alignment: .center, spacing: 12) {
                        QRCodeView(text: GlassesRules.tailscalePhoneDownload, side: 112, label: "Tailscale download link")
                        Text(GlassesRules.tailscalePhoneCaption)
                            .font(COSType.body(10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Divider()
            if GlassesRules.showsAppLine(GlassesRules.stage(facts)) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(GlassesRules.appTitle).font(COSType.body(12.5, weight: .semibold))
                    Text(GlassesRules.appLine).font(COSType.body(11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button(GlassesRules.appLink) { openURL(GuideExtras.glassesAppURL) }.buttonStyle(COSTextButtonStyle()).padding(.top, 2)
                }
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
            }
            GlassesRowView(row: rows[2]) { connectBody(facts) }
        }
        .background(WindowProbe(holder: windowHolder))
        // S4: a phone has just asked. The window comes forward so the 60 seconds are not spent behind another one.
        .onChange(of: facts.status?.pending?.nonce) { old, new in
            if GlassesRules.shouldComeForward(old: old, new: new) { windowHolder.comeForward() }
        }
        .task(id: polls) {
            guard polls else { return }
            // Polls (and makes codes) only while this copy of the section is on screen: the menu-bar panel open, or its
            // window visible, not minimized and not covered (QA 2026-10-09 W3).
            await pairing.run(gate: { [model, windowHolder] in
                GlassesGate(serverRunning: model.status.running, pairingSupported: model.status.pairingSupported,
                            serverVersion: model.status.version, visible: windowHolder.onScreen(panelVisible: model.panelVisible))
            })
        }
    }

    @StateObject private var windowHolder = GlassesWindowHolder()

    @ViewBuilder private func connectBody(_ facts: GlassesFacts) -> some View {
        switch GlassesRules.stage(facts) {
        case .serverOff, .checking, .allowedWaiting:
            EmptyView()
        case .updateServer:
            // The panel's own server update, with its gates (Views.swift, Update Server).
            if model.status.installed && model.status.managedContract && model.status.ownershipVerified {
                Button("Update Server") { model.updateServer(from: ServerUpdateCaller.glassesPairing) }
                    .buttonStyle(COSPrimaryButtonStyle())
                    .disabled(model.status.meetingWorkBlockingRestart || model.busy)
                    .help(model.status.meetingWorkBlockingRestart ? model.status.meetingWorkBlockReason : "")
                ServerUpdateResultLine(model: model, caller: ServerUpdateCaller.glassesPairing)
            }
        case .madeElsewhere:
            Button("Show a new code") { Task { await pairing.showNewCode() } }.buttonStyle(COSPrimaryButtonStyle())
        case .failed:
            Button("Try again") { Task { await pairing.showNewCode() } }.buttonStyle(COSPrimaryButtonStyle())
        case .noHosts:
            VStack(alignment: .leading, spacing: 8) {
                lanToggle
                Button("Show a new code") { Task { await pairing.showNewCode() } }.buttonStyle(COSTextButtonStyle())
            }
        case .code:
            if let code = facts.code { codeCard(code) }
        case .pending:
            if let pending = facts.status?.pending { allowCard(pending, facts: facts) }
        case .paired:
            Button("Pair another phone") { Task { await pairing.pairAnother() } }.buttonStyle(COSTextButtonStyle())
        }
    }

    /// 0.5.390 line (Miles 2026-11-12, direction A plus paste). The code is the largest thing on the card and carries this
    /// Mac's address, so the phone needs nothing else; Copy puts it on the clipboard for an iPhone on the same Apple ID.
    /// 0.5.393: the pairing QR is gone from the card (see GlassesRules.typedNote). The address is no longer small, grey and
    /// unlabelled beside the code (S10): one labelled line keeps it for a phone app from before the long code.
    @ViewBuilder private func codeCard(_ code: PairingCode) -> some View {
        let shown = GlassesRules.shownCode(code)
        VStack(alignment: .leading, spacing: 8) {
            // Redrawn every second for the time left; the time itself comes from the pairing state's own clock.
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    if GlassesRules.showsNewCodeNote(replacedAt: pairing.codeReplacedAt, now: pairing.now()) {
                        Text(GlassesRules.newCodeNote)
                            .font(COSType.body(11, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(COSPalette.amber.opacity(0.16), in: RoundedRectangle(cornerRadius: 6))
                    }
                    HStack(alignment: .center, spacing: 10) {
                        Text(shown).font(COSType.mono(22, weight: .bold)).textSelection(.enabled)
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .accessibilityLabel("Pairing code \(shown)")
                        Spacer(minLength: 0)
                        Button(copiedCode == shown ? GlassesRules.pairCopied : GlassesRules.pairCopy) { copy(shown) }
                            .buttonStyle(COSPrimaryButtonStyle())
                            .accessibilityLabel("Copy the pairing code")
                    }
                    if copiedCode == shown {
                        Text(GlassesRules.pairCopiedNote)
                            .font(COSType.body(10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Text(GlassesRules.expiryLine(code.expiresAt, now: pairing.now())).font(COSType.body(10.5)).foregroundStyle(COSPalette.muted)
                }
            }
            HStack(spacing: 12) {
                Button("Show a new code") { Task { await pairing.showNewCode() } }.buttonStyle(COSTextButtonStyle())
                Spacer(minLength: 0)
            }
            // 0.5.393, direction 1: no pairing QR is drawn. The server still sends one; nothing here reads it.
            Text(GlassesRules.underCodeLine(code)).font(COSType.body(11)).foregroundStyle(.secondary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let wifi = GlassesRules.wifiCode(code) {
                Text(GlassesRules.wifiLine(wifi)).font(COSType.body(11)).foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            lanToggle
        }
    }

    /// The code Copy last copied (so the button and its line belong to that code only).
    @State private var copiedCode: String?

    private func copy(_ shown: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(shown, forType: .string)
        copiedCode = shown
    }

    private var lanToggle: some View {
        Toggle("Allow pairing on this Wi-Fi (home only)", isOn: Binding(get: { pairing.lanToggleOn },
                                                                       set: { on in Task { await pairing.setAllowLan(on) } }))
            .toggleStyle(COSSwitchStyle())
            .font(COSType.body(11))
            .help("Lets a phone on this Wi-Fi pair without Tailscale for the next 10 minutes. Use it only at home.")
    }

    @ViewBuilder private func allowCard(_ pending: PairingStatusFacts.Pending, facts: GlassesFacts) -> some View {
        let who = GlassesRules.requester(ip: pending.ip, whois: facts.whois[pending.ip])
        let warning = GlassesRules.accountWarning(ip: pending.ip, whois: facts.whois[pending.ip])
        VStack(alignment: .leading, spacing: 8) {
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(COSType.body(12, weight: .semibold)).foregroundStyle(COSPalette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("\(who) wants to pair")
                .font(COSType.body(12, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            Text("Allow only if this is your phone. It gets full access to COS on this Mac.")
                .font(COSType.body(10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button("Allow") { Task { await pairing.decide(allow: true) } }.buttonStyle(COSPrimaryButtonStyle())
                    .accessibilityLabel("Allow \(who) to pair")
                Button("Deny") { Task { await pairing.decide(allow: false) } }.buttonStyle(COSTextButtonStyle())
                    .accessibilityLabel("Deny \(who)")
                Spacer(minLength: 0)
                // S4: the phone shows the same seconds. The server stops waiting when they run out.
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    if let left = GlassesRules.allowLeft(pending, now: pairing.now()) {
                        Text(left).font(COSType.mono(11, weight: .semibold)).foregroundStyle(COSPalette.amber)
                            .accessibilityLabel("Time left to answer: \(left)")
                    }
                }
            }
            .disabled(pairing.deciding)
        }
        .padding(10)
        .background(COSPalette.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke((warning == nil ? COSPalette.amber : COSPalette.danger).opacity(0.6), lineWidth: 1))
    }

    private func openTailscale() { if !GlassesWindowHolder.openTailscaleApp() { openURL(GlassesRules.tailscaleDownload) } }
}

/// 0.5.367 (server 6.99.3): Open COS on your phone (PhoneSignInState, Sources/ProviderConnectModel.swift). A QR the iPhone
/// camera opens in Safari already signed in to Control Web, and a short code to type on the sign-in page instead. Its task is
/// the only thing that asks for either, and only while this row is on screen (its window visible, not minimized or covered).
struct PhoneSignInRow: View {
    @ObservedObject var model: ControllerModel
    @ObservedObject var state: PhoneSignInState
    /// Off in offscreen renders.
    var polls = true
    @StateObject private var windowHolder = GlassesWindowHolder()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(PhoneSignInRules.title).font(COSType.body(14.5, weight: .semibold)).foregroundStyle(TodayInk.ink)
                Text(PhoneSignInRules.subtitle).font(COSType.body(13)).foregroundStyle(TodayInk.sub)
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                Text(PhoneSignInRules.bothDevices).font(COSType.body(11)).foregroundStyle(COSPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            if let handoff = state.handoff {
                QRCodeView(text: handoff.url, side: 228, label: "Sign-in QR for your phone's browser", cached: false).frame(maxWidth: .infinity)
                Text(PhoneSignInRules.qrNote).font(COSType.body(10.5)).foregroundStyle(COSPalette.muted).frame(maxWidth: .infinity)
            } else if let line = state.line {
                Text(line).font(COSType.body(12)).foregroundStyle(COSPalette.amber).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(PhoneSignInRules.making).font(COSType.body(12)).foregroundStyle(.secondary)
            }
            if let code = state.code {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(code.code).font(COSType.mono(24, weight: .bold)).textSelection(.enabled)
                        .accessibilityLabel("Sign-in code \(code.code)")
                    Text(PhoneSignInRules.left(code.expiresAt.timeIntervalSince(state.clock))).font(COSType.mono(11)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                Text(PhoneSignInRules.codeNote).font(COSType.body(10.5)).foregroundStyle(COSPalette.muted).fixedSize(horizontal: false, vertical: true)
            } else if let codeLine = state.codeLine {
                Text(codeLine).font(COSType.body(12)).foregroundStyle(COSPalette.amber).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 14) {
                Button(state.code == nil ? PhoneSignInRules.showCode : PhoneSignInRules.newCode) { Task { await state.showCode() } }
                    .buttonStyle(COSTextButtonStyle())
                    .disabled(state.codeBusy)
                Button(state.handoff == nil && state.line != nil ? PhoneSignInRules.tryAgain : PhoneSignInRules.newQR) { Task { await state.showNewQR() } }
                    .buttonStyle(COSTextButtonStyle())
                    .controlSize(.small)
                    .disabled(state.minting)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WindowProbe(holder: windowHolder))
        .task(id: polls) {
            guard polls else { return }
            await state.run(visible: { [model, windowHolder] in windowHolder.onScreen(panelVisible: model.panelVisible) })
        }
    }
}

/// 0.5.368: the row in its Settings block, as Devices mounts it. On a server without the phone sign-in (before 6.99.3, or no
/// route at all) the row hides: no height, nothing drawn, no clicks, nothing for VoiceOver. It stays mounted, so the row's
/// task still knows when it is on screen and asks once per appearance. Anand fix b (2026-11-12): in its place the block says
/// the server needs an update, with the panel's own Update Server, and asks again once the server changes.
struct PhoneSignInBlock: View {
    @ObservedObject var model: ControllerModel
    @ObservedObject var state: PhoneSignInState
    /// Off in offscreen renders.
    var polls = true

    var body: some View {
        let hidden = state.serverTooOld
        VStack(alignment: .leading, spacing: 0) {
            if hidden { SettingsHubBlock { PhoneSignInOldServer(model: model) } }
            SettingsHubBlock { PhoneSignInRow(model: model, state: state, polls: polls) }
                .frame(height: hidden ? 0 : nil, alignment: .top)
                .clipped()
                .opacity(hidden ? 0 : 1)
                .allowsHitTesting(!hidden)
                .accessibilityHidden(hidden)
        }
        .onChange(of: model.status.version) { _, _ in state.recheckAfterServerChange() }
    }
}

/// Anand fix b (2026-11-12): the phone row on a server before 6.99.3. Its title, the line, and Update Server (the panel's own
/// update with its gates, as Setup's server row runs it).
struct PhoneSignInOldServer: View {
    @ObservedObject var model: ControllerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(PhoneSignInRules.title).font(COSType.body(14.5, weight: .semibold)).foregroundStyle(TodayInk.ink)
            Text(PhoneSignInRules.needsUpdate).font(COSType.body(12)).foregroundStyle(COSPalette.amber)
                .fixedSize(horizontal: false, vertical: true)
            Button("Update Server") { model.updateServer(from: ServerUpdateCaller.phoneSignIn) }
                .buttonStyle(COSTextButtonStyle())
                .disabled(model.busy)
            ServerUpdateResultLine(model: model, caller: ServerUpdateCaller.phoneSignIn)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// The window this copy of the Glasses section is drawn in, for its visibility gate.
@MainActor final class GlassesWindowHolder: ObservableObject {
    weak var window: NSWindow?

    /// On screen: its window visible, not minimized and not covered; or, before the window is known, the menu-bar panel open.
    func onScreen(panelVisible: Bool) -> Bool {
        guard let window else { return panelVisible }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    /// S4: brings the card's window to the front for a pairing request. Never in a test or render run.
    func comeForward() {
        guard ProcessInfo.processInfo.environment["COS_CONTROL_TEST_HOME"] == nil, let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Opens the installed Tailscale app (standalone or App Store build). False when neither is installed.
    static func openTailscaleApp() -> Bool {
        for id in GlassesRules.tailscaleBundles {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                return true
            }
        }
        return false
    }
}

/// Reports the hosting window into a holder (no window is ordered, made key or moved).
struct WindowProbe: NSViewRepresentable {
    let holder: GlassesWindowHolder
    func makeNSView(context: Context) -> NSView {
        let view = ProbeView()
        view.holder = holder
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) { holder.window = nsView.window }

    final class ProbeView: NSView {
        weak var holder: GlassesWindowHolder?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            holder?.window = window
        }
    }
}

/// One Glasses row: title, a status dot, what it is for, a detail line, then its own controls.
struct GlassesRowView<Controls: View>: View {
    let row: SetupRow
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.title).font(COSType.body(12.5, weight: .semibold))
                Spacer(minLength: 6)
                HStack(spacing: 5) {
                    Circle().fill(color).frame(width: 7, height: 7)
                    Text(row.status).font(COSType.body(11, weight: row.done || row.afterSetup ? .regular : .semibold)).foregroundStyle(color)
                }.fixedSize()
            }
            Text(row.unlocks).font(COSType.body(11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let detail = row.detail, !detail.isEmpty {
                Text(detail).font(COSType.body(10.5)).foregroundStyle(row.done ? COSPalette.green : COSPalette.muted)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            controls().padding(.top, 2)
        }
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var color: Color { row.done ? COSPalette.green : row.afterSetup ? COSPalette.muted : COSPalette.amber }
}

/// F4: one line that introduces the session pet, once, with Keep, Calm and Hide.
struct PetIntroLine: View {
    @ObservedObject var model: ControllerModel
    /// Settings hub: the hub's card is its card.
    @Environment(\.settingsHubHosted) private var hosted

    var body: some View {
        if model.petIntroVisible {
            VStack(alignment: .leading, spacing: 6) {
                Text("That small character by your windows is your session pet. It shows what your AI sessions are doing; click it to jump to one.")
                    .font(COSType.body(12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 14) {
                    Button("Keep") { model.answerPetIntro(.keep) }.buttonStyle(COSQuietButtonStyle())
                    Button("Calm") { model.answerPetIntro(.calm) }.buttonStyle(COSTextButtonStyle())
                        .help("Keep it, with gentler motion")
                    Button("Hide") { model.answerPetIntro(.hide) }.buttonStyle(COSTextButtonStyle())
                        .help("Turn the pet off. Turn it back on in Settings, Session pet.")
                    Spacer(minLength: 0)
                }
            }
            .padding(hosted ? 0 : 11)
            .background(hosted ? Color.clear : COSPalette.card, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(hosted ? Color.clear : COSPalette.line, lineWidth: 1))
        }
    }
}

/// The panel's "Agent CLIs" detail line, from local provider-status with the server's flags as the fallback.
struct AgentCliDetailLine: View {
    @ObservedObject var guide: ProviderGuide
    @ObservedObject var model: ControllerModel
    let allReady: Bool

    var body: some View {
        if let detail = text {
            Text(detail)
                .font(.caption2)
                .foregroundStyle(allReady ? .secondary : COSPalette.amber)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .textSelection(.enabled)
        }
    }

    private var text: String? {
        if let problem = AgentCliText.detail(
            server: [.claude: model.status.claudeCliReady, .codex: model.status.codexCliReady],
            cursorState: model.status.cursorState, local: guide.report) {
            return problem
        }
        var unknown: [String] = []
        if model.status.claudeCliReady == nil { unknown.append("Claude") }
        if model.status.codexCliReady == nil { unknown.append("Codex") }
        if !unknown.isEmpty { return "Unreported by this server: " + unknown.joined(separator: ", ") }
        var versions: [String] = []
        if let v = model.status.claudeCliVersion { versions.append("Claude \(v)") }
        if let v = model.status.codexCliVersion { versions.append("Codex \(v)") }
        if let v = model.status.cursorCliVersion { versions.append("Cursor \(v)") }
        return versions.isEmpty ? nil : versions.joined(separator: " · ")
    }
}

// MARK: - The setup guide (Miles 2026-10-08 10:52)

extension ControllerModel {
    /// What the setup guide's rows read, from the helper, the server's status and the permission guide.
    func setupFacts(provider: ProviderGuide, guide: SetupGuideState) -> SetupFacts {
        var facts = SetupFacts()
        facts.report = provider.report
        facts.providerSkipped = provider.skipped
        facts.serverRunning = status.running
        if var voice = guide.voice {
            voice.whisperReady = status.whisperReady
            voice.degraded = status.transcriptionTierDegraded
            voice.degradedReason = status.transcriptionTierReason
            voice.requestedTier = status.transcriptionRequestedTier
            voice.previewModel = status.livePreviewModel
            voice.commitModel = status.liveCommitModel
            voice.polishModel = status.hqPolishModel
            facts.voice = voice
        }
        facts.voiceTier = guide.voiceTier
        facts.voiceUnavailable = guide.voice == nil && guide.voiceReadFailed
        facts.whisperReady = status.whisperReady && !status.transcriptionTierDegraded
        facts.requestedTier = status.transcriptionRequestedTier
        facts.claudeSessionsEnabled = status.claudeSessionsEnabled
        facts.threadAttachSupported = status.threadAttachSupported
        facts.threadAttachEnabled = status.threadAttachEnabled
        facts.jevConfigured = jevStatus?.configured
        // 0.5.388 (E1): the three rows added in 0.5.387 count toward Finish setup only on a new install (Permissions shows them to all).
        facts.permissionsNeedCount = PermissionGuideRules.setupNeedCount(permissionGuide.rows, newInstall: InstallCohort.isNewInstall)
        facts.ollamaPinnedModel = status.ollamaConfiguredModel
        facts.glasses = glassesPairing.facts(serverRunning: status.running, pairingSupported: status.pairingSupported)
        facts.serverVersion = status.version
        facts.dictationProof = DictationProof.load()
        facts.dictationChecking = guide.dictationChecking
        facts.dictationCheckAttempted = guide.checkAttemptedVersion
        facts.engineTesting = guide.engineTesting
        facts.engineChosen = guide.engineChosen
        #if arch(arm64)
        facts.appleSilicon = true
        #else
        facts.appleSilicon = false
        #endif
        facts.memoryBytes = ProcessInfo.processInfo.physicalMemory
        return facts
    }
}

/// One non-provider row: status, what it unlocks, one action, Skip for now.
struct SetupRowView: View {
    @ObservedObject var model: ControllerModel
    @ObservedObject var guide: SetupGuideState
    let row: SetupRow
    /// Settings hub: the hub's type for the step's name and what it unlocks.
    @Environment(\.settingsHubHosted) private var hosted
    /// 0.5.317: Checking dictation is a wait, never a problem: no amber while it runs (SetupGuideRules.voiceWaiting).
    private var waiting: Bool { SetupGuideRules.voiceWaiting(row) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.title).font(COSType.body(hosted ? 14.5 : 12.5, weight: .semibold))
                Spacer(minLength: 6)
                HStack(spacing: 5) {
                    if (row.id == .voice && (guide.voiceRunning || guide.dictationChecking)) || (row.id == .dictationEngine && guide.engineTesting) { ProgressView().controlSize(.mini) }
                    else { Circle().fill(row.done ? COSPalette.green : row.skipped || row.afterSetup || waiting || row.calm ? COSPalette.muted : COSPalette.amber).frame(width: 7, height: 7) }
                    Text(row.id == .voice && guide.voiceRunning ? "Downloading…" : row.skipped && !row.done ? "Skipped for now" : row.status)
                        .font(COSType.body(11, weight: row.done || row.skipped || row.afterSetup || waiting || row.calm ? .regular : .semibold))
                        .foregroundStyle(row.done ? COSPalette.green : row.skipped || row.afterSetup || waiting || row.calm ? COSPalette.muted : COSPalette.amber)
                }.fixedSize()
            }
            Text(row.unlocks).font(COSType.body(hosted ? 13 : 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let detail = row.detail {
                Text(detail).font(COSType.body(10.5)).foregroundStyle(COSPalette.muted).fixedSize(horizontal: false, vertical: true)
            }
            if row.id == .voice { voiceControls }
            if row.id == .dictationEngine { engineControls }
            if !row.done && !row.afterSetup {
                HStack(spacing: 12) {
                    if let title = row.actionTitle, row.action != .none {
                        Button(title) { perform(row.action) }
                            .buttonStyle(COSPrimaryButtonStyle())
                            .disabled((row.id == .voice && (guide.voiceRunning || guide.dictationChecking)) || (row.id == .dictationEngine && guide.engineTesting))
                    }
                    if row.id == .voice && guide.voiceRunning {
                        Button("Cancel") { guide.cancelVoiceSetup() }.buttonStyle(COSTextButtonStyle())
                    } else if !row.skipped {
                        Button("Skip for now") { guide.skip(row.id) }.buttonStyle(COSTextButtonStyle())
                    } else {
                        Button("Set up now") { guide.unskip(row.id) }.buttonStyle(COSTextButtonStyle())
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Balanced or Max in plain words, the exact whisper.cpp command, live progress, and the Terminal fallback.
    @ViewBuilder private var voiceControls: some View {
        if guide.voice?.usesParakeet == true {
            // Lands on the Transcription card (the hub's Models group), not Settings' top (QA 2026-10-28 S3).
            Button("Transcription settings") { model.showTranscriptionSettings?() }.buttonStyle(COSTextButtonStyle())
        }
        if let progress = guide.voiceProgress, guide.voiceRunning {
            Text(progress).font(COSType.mono(10.5)).foregroundStyle(COSPalette.accent)
        }
        if let message = guide.voiceMessage {
            Text(message).font(COSType.body(10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if guide.voice?.usesParakeet != true, let recommendation = guide.voice?.recommendedTier {
            Text("Initial recommendation: \(VoiceTier.title(recommendation)). Based on speech processing speed; calibration on smaller Macs is still in progress.")
                .font(COSType.body(10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if row.done && !guide.voiceRunning && guide.voice?.usesParakeet != true {
            Button("Test this Mac again") { guide.startVoiceSetup() }.buttonStyle(COSTextButtonStyle())
        }
        if !row.done && !row.afterSetup, !SetupGuideRules.voiceProofPending(row), !guide.voiceRunning && guide.voice?.usesParakeet != true {
            VStack(alignment: .leading, spacing: 6) {
                COSViewSwitch("Voice", selection: $guide.voiceTier,
                              options: [COSViewOption("auto", "Automatic"), COSViewOption("balanced", "Balanced"), COSViewOption("max", "Max")], showsLabel: false)
                Text(guide.voiceTier == "auto" ? "Test this Mac and recommend a tier. An existing voice choice is always kept." : VoiceTier.explanation(guide.voiceTier)).font(COSType.body(10.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let command = guide.voice?.terminalCommand[guide.voiceTier == "auto" ? "balanced" : guide.voiceTier] {
                    Button("Or run it in Terminal") {
                        let guideRef = model.providerGuide
                        Task {
                            if !(await guideRef.runInTerminal(ProviderLogin.terminalScript(command))) {
                                guideRef.copy(command)
                                _ = guideRef.openTerminalApp()
                                guide.voiceMessage = "COS could not type into Terminal. The command is on the clipboard: paste it into Terminal."
                            }
                        }
                    }
                    .buttonStyle(COSTextButtonStyle())
                    .disabled(guide.voiceRunning)
                    .help("Runs the same setup in Terminal (COS Control's helper, the installed server's own setup), for when you want to watch it")
                }
            }
        }
    }

    @ViewBuilder private var engineControls: some View {
        if !row.afterSetup, guide.voice?.dictationSelected != nil {
            DictationEngineControls(model: model, guide: guide, store: model.transcriptionSettings)
        }
    }

    /// Every action a row can carry does something; `.none` rows show no button (QA 2026-10-08 B1: Get Ollama did not).
    private func perform(_ action: SetupAction) {
        switch action {
        case .none: break
        case .provider(let provider), .download(let provider): _ = model.providerGuide.openURL(provider.downloadURL)
        case .openOllama:
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.electron.ollama") {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            } else { _ = model.providerGuide.openURL(AIProvider.ollama.downloadURL) }
        case .voiceNeedsWhisper: Task { await guide.refreshVoice() }
        case .voiceDownload: guide.startVoiceSetup()
        case .voiceApply(let tier): model.setTranscriptionTier(tier)
        case .testDictation: guide.testDictation()
        // Automatic with Parakeet not installed: install it in the background, dictate with Whisper meanwhile.
        case .useEngine(let setting): guide.useEngine(setting, installParakeetToo: setting == "auto" && guide.voice?.parakeetInstalled != true && guide.voice?.parakeetInstallable == true)
        case .turnOnSessions: model.setClaudeSessionsEnabled(true)
        case .turnOnContinue: model.setThreadAttachEnabled(true)
        // Both land where the step points (QA 2026-10-28 S3): the key fields, and in the hub the Privacy page, which
        // always shows the list the panel opens with openInPanel.
        case .addJevKey: model.showDecisionKeySettings?()
        case .openPermissions: if hosted { model.settingsHubTarget = "hub.privacy.permissions" } else { model.permissionGuide.openInPanel() }
        // The Glasses rows draw their own buttons (GlassesSetupRows); these never reach a SetupRowView.
        case .getTailscale: _ = model.providerGuide.openURL(GlassesRules.tailscaleDownload)
        case .openTailscale: if !GlassesWindowHolder.openTailscaleApp() { _ = model.providerGuide.openURL(GlassesRules.tailscaleDownload) }
        }
    }
}

/// 0.5.317: the setup guide's engine step controls (decision 6): the Parakeet row (install with progress and Cancel, or
/// why not), the pick, and the 30 second test. The pick is a dropdown, the same control as Settings; no pill-row tabs.
struct DictationEngineControls: View {
    /// Only progress (with Cancel) and why-not: the step's button offers the install, and the result rows say Installed.
    static func drawsRow(_ state: ParakeetRowState) -> Bool {
        switch state {
        case .installing, .blocked: true
        case .offer, .installed: false
        }
    }
    /// Settings hub: the hub's root loads Transcription once, so this step does not load it again there.
    @Environment(\.settingsHubHosted) private var hosted
    @ObservedObject var model: ControllerModel
    @ObservedObject var guide: SetupGuideState
    @ObservedObject var store: TranscriptionSettingsStore
    private var resultRows: [DictationEngineAdvice.ResultRow] {
        // setupFacts joins the server's own whisperReady into the voice facts; guide.voice alone does not carry it.
        let facts = model.setupFacts(provider: model.providerGuide, guide: guide)
        let voice = facts.voice
        let advice = DictationEngineAdvice.recommend(appleSilicon: facts.appleSilicon, memoryBytes: facts.memoryBytes,
                                                     parakeetAvailable: voice?.parakeetInstalled == true || voice?.parakeetInstallable == true, test: voice?.engineTest)
        return DictationEngineAdvice.rows(test: voice?.engineTest, whisperRunning: voice?.whisperReady == true, parakeetInstalled: voice?.parakeetInstalled == true,
                                          parakeetInstalling: voice?.parakeetInstalling == true, advice: advice)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // The step's own button already offers the install; the row adds progress, Cancel or why not. In the Settings
            // hub the install has one home, Transcription and voice (TR-07), so Dictation shows only the pick and the test.
            if !hosted, let state = store.rowState(recording: model.recordingCount > 0), Self.drawsRow(state) {
                ParakeetRowView(state: state, offersCancel: store.offersCancel, compact: true,
                                install: { model.installParakeet() },
                                cancel: { Task { await store.cancelInstall(TranscriptionSettingsCard.run(model)) } },
                                checkAgain: { Task { await store.checkAgain(TranscriptionSettingsCard.run(model)); await guide.refreshVoice() } },
                                useWhisper: { guide.useEngine("whisper", installParakeetToo: false) })
            } else if !hosted, case .offer(_, let line?)? = store.rowState(recording: model.recordingCount > 0) {
                Text(line).font(COSType.body(10.5)).foregroundStyle(COSPalette.amber).fixedSize(horizontal: false, vertical: true)
            }
            COSDropdown("Dictation engine", selection: Binding(
                get: { guide.voice?.dictationSelected ?? "auto" },
                set: { id in guide.useEngine(id, installParakeetToo: false) }),
                options: ["auto", "parakeet-ultra", "whisper"].map { id in
                    let usable = id != "parakeet-ultra" || guide.voice?.parakeetInstalled == true
                    return COSDropdownOption(id, Transcription.dictationTitles[id] ?? id, note: usable ? nil : "Install first", muted: !usable, enabled: usable)
                }, labelWidth: 112)
                .font(COSType.body(12))
            // One row per engine, cells in their own columns (render review 0.5.317), then one quiet line.
            // Engine names in one fixed column; their cells wrap inside the second (the 390 pt panel cannot hold four).
            VStack(alignment: .leading, spacing: 6) {
                ForEach(resultRows, id: \.engine) { result in
                    HStack(alignment: .top, spacing: 12) {
                        Text(result.name).font(COSType.body(11.5, weight: .semibold))
                            .frame(width: 96, alignment: .leading)
                        EngineCellsLayout {
                            ForEach(result.cells, id: \.self) { cell in
                                Text(cell).font(COSType.body(11)).foregroundStyle(.secondary)
                            }
                            if result.test {
                                Button("Test") { guide.testEngines() }
                                    .buttonStyle(COSQuietButtonStyle())
                                    .controlSize(.small)
                                    .disabled(guide.engineTesting || model.recordingCount > 0)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            if guide.voice?.engineTest != nil {
                Text(DictationEngineAdvice.scopeLine).font(COSType.body(10.5)).foregroundStyle(COSPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // One Test: the Parakeet row's own button when it offers one, otherwise this.
            if !resultRows.contains(where: \.test) {
                Button(guide.voice?.engineTest == nil ? "Test on this Mac" : "Test again") { guide.testEngines() }
                    .buttonStyle(COSQuietButtonStyle())
                    .disabled(guide.engineTesting || model.recordingCount > 0)
                    .help("Dictates COS's 30-second sample with each installed engine. A quick check, not a full accuracy test.")
            }
            if let message = guide.engineMessage {
                Text(message).font(COSType.body(10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { if !hosted { await store.load(TranscriptionSettingsCard.run(model)) } }
        // An install finished here or anywhere else: the row reads the new state.
        .onChange(of: store.settings?.parakeet.done) { _, _ in Task { await guide.refreshVoice() } }
    }
}

/// The engine step's result cells: natural width, 10 pt apart, wrapping onto tight lines (render review 0.5.317).
struct EngineCellsLayout: Layout {
    var hGap: CGFloat = 10
    var vGap: CGFloat = 3
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? 280, subviews: subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (index, point) in result.points.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }
    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, points: [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0, points: [CGPoint] = []
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += row + vGap; row = 0 }
            points.append(CGPoint(x: x, y: y)); x += size.width + hGap; row = max(row, size.height); widest = max(widest, x - hGap)
        }
        return (CGSize(width: min(width, widest), height: y + row), points)
    }
}

/// The whole guide: your AI (the Connect your AI rows, with Sign in and Pass to), then local and voice, then the
/// settings that go with them. Every row can be skipped and set up later from here.
struct SetupGuideView: View {
    @ObservedObject var model: ControllerModel
    @ObservedObject var provider: ProviderGuide
    @ObservedObject var guide: SetupGuideState
    @ObservedObject var permissions: PermissionGuide
    @ObservedObject var pairing: GlassesPairingState
    /// Off in offscreen renders only.
    var pollsGlasses = true

    var body: some View {
        let rows = SetupGuideRules.rows(model.setupFacts(provider: provider, guide: guide), skipped: guide.skipped)
        VStack(alignment: .leading, spacing: 10) {
            Text("Your devices").font(COSType.body(18, weight: .semibold))
            SetupDeviceChoice(guide: guide)
            section("Your AI") {
                ForEach(Array(AIProvider.agents.enumerated()), id: \.element.id) { index, p in
                    if index > 0 { Divider() }
                    ProviderRowView(guide: provider, provider: p)
                    // Skip for now on every row that is not done and has no Skip of its own (not installed, could not check).
                    if let row = rows.first(where: { $0.id.rawValue == p.rawValue }), !row.done, provider.row(p).action != .signIn {
                        Button(row.skipped ? "Set up now" : "Skip for now") {
                            row.skipped ? provider.unskip(p) : provider.skip(p)
                        }
                        .buttonStyle(COSTextButtonStyle())
                        .padding(.bottom, 6)
                    }
                }
            }
            section("On this Mac") {
                ForEach(Array(rows.filter { [.ollama, .voice, .dictationEngine].contains($0.id) }.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Divider() }
                    SetupRowView(model: model, guide: guide, row: row)
                }
            }
            section("Settings for your AI") {
                ForEach(Array(rows.filter { [.sessions, .continueThreads, .jev, .permissions].contains($0.id) }.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Divider() }
                    SetupRowView(model: model, guide: guide, row: row)
                }
            }
            if let notice = provider.notice {
                Text(notice).font(COSType.body(11)).foregroundStyle(COSPalette.accent).fixedSize(horizontal: false, vertical: true)
            }
            if guide.devicePath == .glasses {
                section("Glasses") {
                    GlassesSetupRows(model: model, pairing: pairing, openURL: { _ = provider.openURL($0) }, polls: pollsGlasses)
                }
                Button("The COS app for your glasses") { _ = provider.openURL(GuideExtras.glassesWizardURL) }
                    .buttonStyle(COSTextButtonStyle())
                    .help("Add COS Glasses from Even Hub in the Even Realities app, then type the code above")
            }
            HStack(spacing: 14) {
                if guide.hidden {
                    Button("Show Finish setup at the top again") { guide.show() }.buttonStyle(COSTextButtonStyle())
                } else {
                    Button("Hide setup guide") { guide.hide() }.buttonStyle(COSTextButtonStyle())
                        .help("Removes the Finish setup card. The guide stays in the Dock menu, the Help menu, the panel and the pet's menu")
                }
                Spacer(minLength: 0)
            }
        }
        .providerPolling(provider)
        .task { await permissions.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await permissions.refresh() }
        }
        .task {
            guide.adoptServerTier(guide.voice?.explicitTier)
            await guide.refreshVoice()
            if model.jevStatus == nil, model.status.running { await model.loadJevStatus() }
        }
        .onChange(of: guide.voice?.explicitTier) { _, tier in guide.adoptServerTier(tier) }
    }

    @ViewBuilder private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(COSType.body(13, weight: .semibold)).padding(.bottom, 2)
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, 12)
                .background(COSPalette.card, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(COSPalette.line, lineWidth: 1))
        }
    }
}

/// "Finish setup · N of M" at the top of the panel and Activity home, until every row is done or skipped, or Hide.
struct FinishSetupCard: View {
    @ObservedObject var model: ControllerModel
    @ObservedObject var provider: ProviderGuide
    @ObservedObject var guide: SetupGuideState
    @ObservedObject var permissions: PermissionGuide
    let open: () -> Void

    var body: some View {
        // The facts load even while the card is hidden (it waits for them), so the load sits on a container that is
        // always there, not on the card.
        VStack(alignment: .leading, spacing: 0) { card }
            .task {
                if provider.report == nil { await provider.refresh() }
                if model.status.running, guide.voice == nil { await guide.refreshVoice() }
            }
    }

    @ViewBuilder private var card: some View {
        let facts = model.setupFacts(provider: provider, guide: guide)
        let rows = SetupGuideRules.rows(facts, skipped: guide.skipped)
        if SetupGuideRules.showFinishCard(rows, hidden: guide.hidden, loaded: SetupGuideRules.loaded(facts)) {
            let next = SetupGuideRules.next(rows)
            let p = SetupGuideRules.progress(rows)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(SetupGuideRules.finishTitle(rows)).font(COSType.display(13, weight: .semibold))
                    Spacer()
                    Button("Hide") { guide.hide() }.buttonStyle(COSTextButtonStyle())
                        .help("Hide the setup guide. Reopen it from the Dock menu, Help, the panel or the pet")
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(COSPalette.line)
                        Capsule().fill(COSPalette.accent).frame(width: geo.size.width * CGFloat(p.handled) / CGFloat(max(1, p.total)))
                    }
                }
                .frame(height: 4)
                if let next {
                    Text("Next: \(next.title). \(next.unlocks)").font(COSType.body(11)).foregroundStyle(.secondary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Button("Continue setup") { open() }.buttonStyle(COSPrimaryButtonStyle())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(13)
            .background(COSPalette.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(COSPalette.accent.opacity(0.55), lineWidth: 1))
        }
    }
}

/// The menu-bar icon, as macOS shows it now: Settings… clicks it only when it is really there (QA 2026-10-08 W2:
/// a full menu bar or the notch hides it, and a click on an open panel would close it).
@MainActor enum MenuBarPanelOpener {
    static func statusWindow() -> NSWindow? {
        NSApp.windows.first { String(describing: type(of: $0)).contains("StatusBarWindow") }
    }

    static func statusItemFacts() -> SettingsRoute.StatusItem? {
        guard let window = statusWindow(), firstButton(in: window.contentView) != nil else { return nil }
        let frame = window.frame
        let screen = NSScreen.screens.first { $0.frame.intersects(frame) }
        var underNotch = false
        if let screen, screen.safeAreaInsets.top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            underNotch = frame.maxX > left.maxX && frame.minX < right.minX
        }
        return SettingsRoute.StatusItem(visible: window.isVisible && window.occlusionState.contains(.visible),
                                        onScreen: screen != nil && frame.width > 0, underNotch: underNotch)
    }

    static func clickStatusItem() -> Bool {
        guard let button = firstButton(in: statusWindow()?.contentView) else { return false }
        button.performClick(nil)
        return true
    }

    private static func firstButton(in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let button = view as? NSButton { return button }
        for sub in view.subviews { if let found = firstButton(in: sub) { return found } }
        return nil
    }
}

/// A real Settings window: the menu-bar panel itself, hosted in an ordinary window and scrolled to its settings, so
/// "Show in menu bar only", the Jev key and every other setting are reachable with the menu-bar icon hidden.
@MainActor
final class SettingsWindowPresenter: ObservableObject {
    private var controller: NSWindowController?

    func show(model: ControllerModel, scroll: String = "settings", openActivity: @escaping (ActivitySection?) -> Void) {
        model.panelScrollTarget = scroll
        if controller == nil {
            let host = NSHostingController(rootView: ControlPanel(model: model, openActivity: openActivity, hostedInWindow: true))
            let window = NSWindow(contentViewController: host)
            window.title = "COS Control Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            controller = NSWindowController(window: window)
        }
        controller?.showWindow(nil)
        controller?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Settings… from the Dock menu, ⌘, and the pet: the open panel scrolls, a visible icon opens the panel, anything
/// else gets the Settings window.
@MainActor enum SettingsOpener {
    /// `scroll`: the panel section to land on ("settings", or "transcription" for a dictation card's action, 0.5.317).
    static func open(model: ControllerModel, window: SettingsWindowPresenter, scroll: String = "settings", openActivity: @escaping (ActivitySection?) -> Void) {
        // 2026-10-28: the Settings hub is Activity's Settings, and every opener lands there on the group its anchor names
        // ("settings" keeps the last category). The classic switch keeps the route below exactly, as the rollback.
        if SettingsHub.opensHub(classic: UserDefaults.standard.bool(forKey: SettingsHub.classicKey)) {
            onboardingLog.info("settings opened target=hub scroll=\(scroll, privacy: .public)")
            model.settingsHubTarget = scroll
            model.activityOpenSettings = true
            openActivity(nil)
            return
        }
        let target = SettingsRoute.decide(panelOpen: model.panelVisible, item: MenuBarPanelOpener.statusItemFacts())
        onboardingLog.info("settings opened target=\(String(describing: target), privacy: .public) scroll=\(scroll, privacy: .public)")
        switch target {
        case .scrollOpenPanel: model.panelScrollTarget = scroll
        case .clickStatusItem:
            model.panelScrollTarget = scroll
            if !MenuBarPanelOpener.clickStatusItem() { window.show(model: model, scroll: scroll, openActivity: openActivity) }
        case .window: window.show(model: model, scroll: scroll, openActivity: openActivity)
        }
    }
}

/// F3 for upgraders: one line, once, saying COS Control is in the Dock now, with Menu bar only one click away.
struct DockNoticeLine: View {
    @ObservedObject var model: ControllerModel
    @State private var seen = UserDefaults.standard.bool(forKey: DockPresence.noticeSeenKey)

    var body: some View {
        if !seen, DockPresence.showUpgradeNotice(stored: UserDefaults.standard.string(forKey: DockPresence.modeKey),
                                                  seen: seen, firstRun: model.status.needsFirstRun || !model.statusReadOnce) {
            HStack(spacing: 10) {
                Text("COS Control is in the Dock now.").font(COSType.body(11.5)).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button("Menu bar only") { model.setShowInDock(false); dismiss() }.buttonStyle(COSTextButtonStyle())
                Button("Keep in Dock") { model.setShowInDock(true); dismiss() }.buttonStyle(COSTextButtonStyle())
            }
        }
    }

    private func dismiss() {
        UserDefaults.standard.set(true, forKey: DockPresence.noticeSeenKey)
        seen = true
    }
}

extension COSAppDelegate {
    /// The Dock menu's items, in order. Built here so a check can read the titles without showing a menu.
    static let dockMenuTitles = ["Open Activity", "Setup guide…", "Settings…"]

    static func makeDockMenu(target: AnyObject) -> NSMenu {
        let menu = NSMenu()
        if recordingAvailable?() == true {
            let live = NSMenuItem(title: "View live transcript", action: #selector(COSAppDelegate.dockOpenRecording), keyEquivalent: "")
            live.target = target
            menu.addItem(live)
            menu.addItem(.separator())
        }
        let actions: [Selector] = [#selector(COSAppDelegate.dockOpenActivity), #selector(COSAppDelegate.dockSetupGuide), #selector(COSAppDelegate.dockSettings)]
        for (title, action) in zip(dockMenuTitles, actions) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = target
            menu.addItem(item)
        }
        return menu
    }
}

/// Device choice changes the guide, not the server or any existing pairing.
struct SetupDeviceChoice: View {
    @ObservedObject var guide: SetupGuideState
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(SetupDevicePath.allCases, id: \.rawValue) { path in
                Button { guide.chooseDevicePath(path) } label: {
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: guide.devicePath == path ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(guide.devicePath == path ? COSPalette.accent : COSPalette.muted)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(path.title).font(COSType.body(15, weight: .semibold))
                            Text(path.detail).font(COSType.body(13)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(COSPalette.card, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(guide.devicePath == path ? COSPalette.accent : COSPalette.line, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(path.title + ". " + path.detail)
                .accessibilityAddTraits(guide.devicePath == path ? .isSelected : [])
            }
        }
    }
}

/// Anand fix c (2026-11-12): Update Server's progress and result beside the button it was pressed from. Nothing when the update
/// ran from somewhere else.
struct ServerUpdateResultLine: View {
    @ObservedObject var model: ControllerModel
    let caller: String

    var body: some View {
        // Settings already shows an operation's progress in its top strip.
        if model.serverUpdateCaller == caller, caller != ServerUpdateCaller.settings, let progress = model.operationProgress {
            Text(progress).font(COSType.body(11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if let result = model.serverUpdateResult, result.caller == caller {
            VStack(alignment: .leading, spacing: 3) {
                Text(result.line).font(COSType.body(11.5))
                    .foregroundStyle(result.failed ? COSPalette.amber : COSPalette.green)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = result.detail {
                    Text(detail).font(COSType.body(10.5)).foregroundStyle(.secondary).textSelection(.enabled)
                        .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}
