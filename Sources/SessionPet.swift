import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// Always-on-top pet for live Claude / Cursor / Codex sessions.
///
/// Independent of Activity: closing that window must not hide the pet. The
/// panel is nonactivating so a poll cannot steal focus from the running agent.
@MainActor
final class SessionPetPresenter: NSObject, ObservableObject, NSWindowDelegate {
    private var panel: NSPanel?
    /// The pet's frame while it is on screen in the ACTIVE space (0.5.312: a pet left in another space or full-screen
    /// app is not where the person is looking, so dictation shows its pill on the focused screen instead).
    var visibleFrame: NSRect? { panel?.isVisible == true && panel?.isOnActiveSpace == true ? panel?.frame : nil }
    private weak var model: ControllerModel?
    private var showActivity: ((ActivitySection?) -> Void)?
    private var pollTask: Task<Void, Never>?
    private var observers: [AnyCancellable] = []
    private var outsideClickMonitor: Any?
    private var bound = false
    /// The bottom-left the user parked the pet at. Every frame is rebuilt
    /// from this, so a clamp that slides an expanded panel down to stay on
    /// screen can never become the new resting place.
    private var restingAnchor: CGPoint?
    /// windowDidMove fires for our own setFrame too; only a real drag may
    /// move the anchor.
    private var applyingFrame = false

    func bindIfNeeded(model: ControllerModel, showActivity: @escaping (ActivitySection?) -> Void) {
        if bound { return }
        bound = true
        self.model = model
        self.showActivity = showActivity
        observers.append(model.$petSessions.sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(model.$petEnabled.sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(model.$petCustomSprite.sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(model.$petSpriteKit.sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        // 0.5.329: the sprite switches state when that state's casts have decoded.
        observers.append(model.$petShownPose.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(model.$petRenderScales.sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(model.$petCompleting.sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(model.$petSize.sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(model.$petCharacterPercent.sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(model.$petAnimationSpeedPercent.sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        // The $petExpanded sink used to pass only its own value, which tore the
        // monitor down when the finished-chip opened (it sets petExpanded false).
        observers.append(model.$petExpanded.sink { [weak self] _ in
            Task { @MainActor in self?.syncLists() }
        })
        observers.append(model.$petCompletions.sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(model.$petCompletionsExpanded.sink { [weak self] _ in
            Task { @MainActor in self?.syncLists() }
        })
        observers.append(model.$petNotice.sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(model.$petTerminalHint.sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        // 0.5.234: the composer card. Opening takes the keyboard; closing gives
        // it back to whichever app had it (the terminal the agent runs in).
        observers.append(model.$petComposeTarget.map { $0?.id }.removeDuplicates().sink { [weak self] id in
            Task { @MainActor in self?.composerTargetChanged(open: id != nil) }
        })
        observers.append(model.$petSendPhase.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(model.$petSentText.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(model.$petComposeHint.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(model.$petQueuedTurns.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(model.$petQueueNote.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(model.$petExpandedTurnID.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(model.$petEditingTurn.map { $0?.clientTurnId }.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        // The field grows to four lines; every line it gains re-fits the panel
        // so the card unfolds upward like a list, never off the bottom edge.
        observers.append(model.$petComposeDraft.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        // 0.5.309: dictation's card, its DICTATED pill and its views ride the pet; each one changes the panel's height.
        // The listening pill does not: it swaps into the ledger's fixed slot.
        let dictation = model.dictation
        observers.append(dictation.$card.map { $0?.id }.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(dictation.$recent.map(\.count).removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(dictation.$listRoute.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.dictationRouteChanged() }
        })
        observers.append(dictation.$fixNote.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(MeetingDetectorStore.shared.$card.map { $0?.id }.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(model.dictionary.$recent.map(\.count).removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        observers.append(model.dictionary.$loaded.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.syncPanel() }
        })
        pollTask = Task { [weak self] in
            await self?.model?.loadPetSessions()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                // 0.5.337 (performance audit note): no session reads while the screen is locked or the displays sleep.
                guard let model = self?.model else { return }
                if model.screenLocked || model.displayAsleep { continue }
                await model.loadPetSessions()
            }
        }
        syncPanel()
    }

    func openInControl(_ session: ClaudeSession) {
        model?.openPetSessionInControl(session)
        showActivity?(.sessions)
    }

    /// The pet is a NONACTIVATING panel: it may become key without activating
    /// COS Control, which is exactly what typing into it needs — the agent's
    /// terminal stays the active app. On close the panel drops out and back so
    /// key status returns to that app's own window; `orderFrontRegardless`
    /// never takes key, so the pet is back on top with the keyboard elsewhere.
    private func composerTargetChanged(open: Bool) {
        syncLists()
        guard let panel else { return }
        if open {
            panel.makeKeyAndOrderFront(nil)
        } else if panel.isKeyWindow {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
    }

    /// Fix a word's field takes the keyboard on the pet the way the composer does, and gives it back when it closes.
    private func dictationRouteChanged() {
        syncLists()
        guard let panel, let model else { return }
        if model.dictation.listRoute?.isFix == true, model.dictation.surface == .pet {
            panel.makeKeyAndOrderFront(nil)
        } else if panel.isKeyWindow, model.petComposeTarget == nil {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
    }

    private func syncPanel() {
        guard let model else { return }
        // An enabled pet is a persistent companion, not only a live-session
        // indicator. With no sessions, PetSpritePose.resolve selects `.idle`.
        let show = model.petEnabled
        // 0.5.328: decode the casts of the pose about to show and release the last pose's; a hidden pet holds none.
        model.ensurePetRotation(for: show ? model.petSpritePose : .idle)
        if !show {
            model.petEncounterPlayback.pause()
            panel?.orderOut(nil)
            // Assigning false when it is already false still fires @Published
            // and this sink, which would spin syncPanel on the main actor.
            if model.petExpanded { model.petExpanded = false }
            return
        }
        let panel = existingPanel()
        if let host = panel.contentViewController as? NSHostingController<SessionPetRoot> {
            let characterScale = fittedCharacterScale(for: panel, model: model)
            let viewportSize = model.petSpriteKit.viewportSize(
                current: model.petDisplayPose,
                pixels: model.petSize.pixels,
                scale: characterScale,
                poseScales: model.petRenderScales
            )
            host.rootView = SessionPetRoot(
                model: model,
                presenter: self,
                characterScale: characterScale,
                viewportSize: viewportSize
            )
            let width = max(
                model.petSize.length(260),
                viewportSize.width + model.petSize.length(36)
            )
            let anchor = restingAnchor ?? CGPoint(x: panel.frame.minX, y: panel.frame.minY)
            restingAnchor = anchor
            let screens = NSScreen.screens.map(\.visibleFrame)
            let fitting = host.sizeThatFits(in: NSSize(width: width, height: 900))
            let size = NSSize(width: width, height: max(fitting.height, model.petSize.length(120)))
            applyingFrame = true
            panel.setFrame(
                PetPanelFrame.positioned(size: size, anchor: anchor, screens: screens),
                display: true
            )
            applyingFrame = false
        }
        panel.orderFrontRegardless()
    }

    private func fittedCharacterScale(for panel: NSPanel, model: ControllerModel) -> CGFloat {
        let screens = NSScreen.screens
        let visible = screens.first(where: { $0.visibleFrame.intersects(panel.frame) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? screens.first?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return model.petSpriteKit.fittedViewportScale(
            model.petCharacterFactor,
            pixels: model.petSize.pixels,
            available: visible.size,
            reservedChrome: CGSize(
                width: model.petSize.length(36),
                height: model.petSize.length(180)
            ),
            poseScales: model.petRenderScales
        )
    }

    private func existingPanel() -> NSPanel {
        if let panel { return panel }
        guard let model else {
            return NSPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        }
        let viewportSize = model.petSpriteKit.viewportSize(
            current: model.petDisplayPose,
            pixels: model.petSize.pixels,
            scale: model.petCharacterFactor,
            poseScales: model.petRenderScales
        )
        let root = SessionPetRoot(
            model: model,
            presenter: self,
            characterScale: model.petCharacterFactor,
            viewportSize: viewportSize
        )
        let host = NSHostingController(rootView: root)
        host.view.wantsLayer = true
        host.view.layer?.backgroundColor = NSColor.clear.cgColor
        let panel = PetPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 240),
                             styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered,
                             defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        // 0.5.352: PetPanel.sendEvent moves the pet itself (PetDragTracker). Left on, a macOS that still honours
        // background drags would move the panel twice for one drag.
        panel.isMovableByWindowBackground = false
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.setFrameAutosaveName("COSSessionPet")
        panel.contentViewController = host
        let screens = NSScreen.screens.map(\.visibleFrame)
        var frame = panel.frame
        if frame.origin == .zero, let screen = NSScreen.main?.visibleFrame {
            frame.origin = NSPoint(x: screen.maxX - 280, y: screen.minY + 28)
        }
        let placed = PetPanelFrame.clamped(frame, screens: screens)
        panel.setFrame(placed, display: false)
        restingAnchor = CGPoint(x: placed.minX, y: placed.minY)
        self.panel = panel
        model.setPetDisplayScale(panel.backingScaleFactor)
        return panel
    }

    /// NSHostingController sizes this window from its SwiftUI content, and an
    /// AppKit content-size resize is anchored at the TOP-LEFT — so opening a
    /// list grew the panel DOWNWARD and pushed a bottom-parked figure off the
    /// display. Measured 2026-09-01: collapsed top=1371 bottom=1620, expanded
    /// top=1371 bottom=1788, the top held and the bottom fell 168pt.
    ///
    /// Disabling the controller's sizing was the wrong lever — it also stopped
    /// the hosting VIEW tracking the window, so every list laid out against a
    /// stale width and spilled out of its card. Let the controller size the
    /// window exactly as it always has, and put the ORIGIN back afterwards:
    /// the parked bottom edge is restored, and the menu grows upward from it.
    /// 0.5.337 (performance audit W4): covered or on another space, the pet's animation pauses.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let panel else { return }
        model?.setPetOccluded(!panel.occlusionState.contains(.visible))
    }

    func windowDidResize(_ notification: Notification) {
        guard !applyingFrame, let panel, let anchor = restingAnchor else {
            // Whether this handler runs at all with the guard DOWN is the one
            // thing three attempts at this bug could never observe, because the
            // path reported nothing and every verdict came from a screenshot.
            PetLog.panel("resize ignored applying=\(applyingFrame) anchor=\(restingAnchor.map { "\($0.y)" } ?? "nil")")
            return
        }
        let screens = NSScreen.screens.map(\.visibleFrame)
        let corrected = PetPanelFrame.positioned(
            size: panel.frame.size, anchor: anchor, screens: screens
        )
        guard corrected != panel.frame else {
            PetLog.panel("resize no-op parked=\(anchor.y) frame=\(panel.frame.minY)")
            return
        }
        PetLog.panel("re-anchor parked=\(anchor.y) was=\(panel.frame.minY) now=\(corrected.minY)")
        applyingFrame = true
        defer { applyingFrame = false }
        panel.setFrame(corrected, display: true)
    }

    /// A drag re-parks the pet. Our own setFrame also posts this, so the
    /// applyingFrame guard is what keeps a clamped slide out of the anchor.
    // 0.5.328 (Version 15): retina strips play on a 2x screen, 1x strips on a 1x screen; moving the pet between
    // them re-picks. Both notifications can fire for one move; the model reloads only when the set changes.
    func windowDidChangeBackingProperties(_ notification: Notification) {
        if let panel { model?.setPetDisplayScale(panel.backingScaleFactor) }
    }

    func windowDidChangeScreen(_ notification: Notification) {
        if let panel { model?.setPetDisplayScale(panel.backingScaleFactor) }
    }

    func windowDidMove(_ notification: Notification) {
        guard !applyingFrame, let panel else { return }
        restingAnchor = CGPoint(x: panel.frame.minX, y: panel.frame.minY)
    }

    /// 0.5.352: false once right after the pet was dragged, so the drag's release is not also a click on the figure.
    func consumeSpriteTap() -> Bool { (panel as? PetPanel)?.consumeTap() ?? true }

    private func syncLists() {
        syncOutsideClickMonitor((model?.petExpanded ?? false) || (model?.petCompletionsExpanded ?? false)
                                || model?.petComposeTarget != nil || model?.dictation.listRoute != nil)
        syncPanel()
    }

    private func syncOutsideClickMonitor(_ expanded: Bool) {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
        guard expanded else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.model?.petExpanded = false
                self?.model?.petCompletionsExpanded = false
                self?.model?.dictation.closeListOnOutsideClick()
                // An empty, idle card closes like a list; a draft or a send in
                // flight survives a click into the terminal.
                if self?.model?.petComposerYieldsToOutsideClick() == true {
                    self?.model?.closePetComposer()
                }
            }
        }
    }
}

/// Test seam (0.5.234): the pet's column for the offscreen render harness —
/// the SAME view the panel hosts, on a model the harness drives. Nothing in
/// the app calls this.
@MainActor
enum SessionPetCanary {
    static func column(model: ControllerModel, presenter: SessionPetPresenter) -> AnyView {
        let viewport = model.petSpriteKit.viewportSize(
            current: model.petDisplayPose,
            pixels: model.petSize.pixels,
            scale: model.petCharacterFactor,
            poseScales: model.petRenderScales
        )
        return AnyView(SessionPetRoot(
            model: model, presenter: presenter,
            characterScale: model.petCharacterFactor, viewportSize: viewport
        ))
    }
}

/// A borderless panel answers `canBecomeKey` false, so a text field in it could
/// never take a keystroke. This one may become key — and, being nonactivating,
/// does so without bringing COS Control forward. It never becomes main.
final class PetPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    private var drag = PetDragTracker()

    /// 0.5.352: dragging the pet, from the figure or its bare background. A press inside a PetNoDragZone (pills,
    /// lists, cards, buttons) or a control-click (the context menu) never drags. Moving the frame posts
    /// windowDidMove outside applyingFrame, so the presenter re-parks restingAnchor, and the frame autosave keeps
    /// the spot across launches as before.
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            drag.mouseDown(mouse: NSEvent.mouseLocation, origin: frame.origin,
                           mayDrag: !event.modifierFlags.contains(.control) && !pressIsInNoDragZone(event))
        case .leftMouseDragged:
            if case .move(let origin) = drag.mouseDragged(mouse: NSEvent.mouseLocation) {
                setFrameOrigin(origin)
                return
            }
        case .leftMouseUp:
            if drag.mouseUp() {
                // Drop inside the screen it landed on; windowDidMove re-parks restingAnchor at the clamped spot.
                setFrameOrigin(PetDragTracker.dropOrigin(frame: frame, screen: screen?.visibleFrame))
                // The panel followed the pointer, so the release lands where the press did and SwiftUI would read
                // the drag as a tap. It still needs a release to end the press: send one far outside the window.
                if let release = NSEvent.mouseEvent(
                    with: .leftMouseUp, location: NSPoint(x: -10_000, y: -10_000),
                    modifierFlags: event.modifierFlags, timestamp: event.timestamp, windowNumber: windowNumber,
                    context: nil, eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: 0
                ) {
                    super.sendEvent(release)
                }
                return
            }
        default:
            break
        }
        super.sendEvent(event)
    }

    /// False exactly once after a drag, so a tap SwiftUI reports for the drag's release does not open anything.
    func consumeTap() -> Bool { drag.consumeTap() }

    private func pressIsInNoDragZone(_ event: NSEvent) -> Bool {
        guard let content = contentView else { return false }
        func hit(_ view: NSView) -> Bool {
            for child in view.subviews where !child.isHidden {
                if let zone = child as? PetNoDragZone.Zone, zone.active,
                   zone.convert(zone.bounds, to: nil).contains(event.locationInWindow) {
                    return true
                }
                if hit(child) { return true }
            }
            return false
        }
        return hit(content)
    }
}

/// 0.5.352: marks a pet surface a drag may not start from. Behind a pill, list, card or button; invisible to hit
/// testing, so clicks still reach the control above it. `active` false keeps it in place while its surface is
/// hidden (the pills fade out but stay laid out).
struct PetNoDragZone: NSViewRepresentable {
    var active = true

    final class Zone: NSView {
        var active = true
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Zone {
        let zone = Zone()
        zone.active = active
        return zone
    }

    func updateNSView(_ zone: Zone, context: Context) { zone.active = active }
}

private struct SessionPetRoot: View {
    @ObservedObject var model: ControllerModel
    var presenter: SessionPetPresenter
    /// 0.5.309: dictation's pill, card and Recent dictations live on the pet (mock 01-06).
    @ObservedObject var dictation: MacDictationStore = MacDictationStore.shared
    /// 0.5.313: the meeting card (Record / Stop and save) in the same slot as dictation's card.
    @ObservedObject var meetings: MeetingDetectorStore = MeetingDetectorStore.shared
    var characterScale: CGFloat
    var viewportSize: CGSize
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    /// macOS Reduce Motion, or the pet's own No motion (0.5.238). Every
    /// animation in the pet reads this one value, so the two cannot disagree.
    private var reduceMotion: Bool {
        PetMotion.reducesMotion(system: systemReduceMotion, choice: model.petMotion)
    }

    private var sessions: [ClaudeSession] { model.petSessions }
    private var focus: ClaudeSession? { model.petFocusSession }
    private var size: PetSize { model.petSize }
    private var pose: PetSpritePose { model.petDisplayPose }

    /// Reveal = hover intent OR a pinned list. A pin survives mouse-out, so a
    /// click-opened list never collapses under the cursor.
    /// Which row the pointer is on. Direction D reveals a row's three paths
    /// and starts its ticker on hover, and the pointer can only be on one row,
    /// so exactly one line ever moves.
    @State private var hoveredRowID: String?
    @FocusState private var composerFocused: Bool
    private var pinnedList: Bool { model.petExpanded || model.petCompletionsExpanded }
    private var revealActive: Bool { model.petHoverRevealed || pinnedList }
    /// A fully quiet pet — nothing alive, nothing finished, nothing hidden by
    /// a dismissal — has no pill with a job, so hover would only trade the
    /// IDLE capsule for dead buttons. Dismissal stamps count as a job: the
    /// live list is the ONLY home of the restore control, and a pet whose one
    /// running session was dropped must stay recoverable from its own UI.
    private var revealArmed: Bool {
        !(sessions.isEmpty && model.petCompletions.isEmpty
          && model.petDismissals.stamps.isEmpty && dictation.recent.isEmpty)
    }
    /// The ONE truth for the ledger crossfade: every pill opacity, hit test,
    /// and animation keys on this so an armed-state flip mid-hover still
    /// animates instead of snapping.
    private var showPills: Bool { revealActive && revealArmed }

    var body: some View {
        // Row order is load-bearing (0.5.142 ledger design): the panel keeps
        // its BOTTOM-LEFT origin on every resize, so content unfolds UPWARD.
        // Sprite and ledger ride the panel's bottom edge and a pill-pinned
        // list grows above them, so opening a list never pushes the figure
        // DOWNWARD. Where the expanded panel would overrun the screen top the
        // clamp slides the whole panel down to fit — measured at -75pt from a
        // y=300 park, -375pt from y=600 — and closing puts it back exactly.
        // That slide is the only thing that moves the figure, and it never
        // accumulates (see PetPanelFrame.positioned).
        // The live list also opens when only dismissal stamps remain: the
        // restore row inside it is the sole route back for a dropped session.
        VStack(spacing: size.length(8)) {
            if model.petExpanded, !sessions.isEmpty || !model.petDismissals.stamps.isEmpty {
                sessionList
                    .background(PetNoDragZone())
                    .modifier(PetReveal(reduceMotion: reduceMotion))
            }
            if model.petCompletionsExpanded, !model.petCompletions.isEmpty {
                completionsList
                    .background(PetNoDragZone())
                    .modifier(PetReveal(reduceMotion: reduceMotion))
            }
            // No hover bubble or action buttons (Miles, 2026-08-30, on-device):
            // the pills open whatever is active, so a title card and a second
            // set of openers were pure redundancy. Hover changes NOTHING in
            // layout now — the bar cross-fades into the pills in its own slot,
            // and only a pill CLICK adds the list above the figure.
            // Clearing eight finished rows one X at a time is the whole reason
            // this exists (Miles, 2026-09-01). It sits between the card and the
            // figure so it reads as belonging to the list above it, and only
            // while that list is open — it is never a control floating over the
            // pet on its own.
            if model.petCompletionsExpanded, !model.petCompletions.isEmpty {
                Button {
                    model.clearAllPetCompletions()
                } label: {
                    HStack(spacing: size.length(5)) {
                        Image(systemName: "xmark")
                            .font(.system(size: size.typeSize(8), weight: .bold))
                        Text("Close all \(model.petCompletions.count)")
                            .font(COSType.mono(size.typeSize(9), weight: .bold))
                            .kerning(0.5)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, size.length(10))
                    .padding(.vertical, size.length(5))
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().stroke(COSPalette.espressoLine, lineWidth: 1))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Clear the finished list. The sessions themselves are untouched.")
                .background(PetNoDragZone())
                .accessibilityLabel("Close all \(model.petCompletions.count) finished sessions")
                .modifier(PetReveal(reduceMotion: reduceMotion))
            }
            // 0.5.309: Recent dictations, one dictation, or Fix a word (mock 05, 06), in the lists' slot above the figure.
            if let route = dictation.listRoute, dictation.surface == .pet || !route.isFix {
                dictationList(route)
                    .background(PetNoDragZone())
                    .modifier(PetReveal(reduceMotion: reduceMotion))
            }
            // No text box (mock 04): the card pops over the figure. With the pet hidden it rises from the Dock pill.
            if dictation.surface == .pet, let card = dictation.card {
                DictationCardView(store: dictation, card: card, size: size, reduceMotion: reduceMotion)
                    .background(PetNoDragZone())
                    .modifier(PetReveal(reduceMotion: reduceMotion))
            }
            if meetings.surface == .pet, let card = meetings.card {
                MeetingCardView(store: meetings, card: card, size: size)
                    .background(PetNoDragZone())
                    .modifier(PetReveal(reduceMotion: reduceMotion))
            }
            // 0.5.234: the composer card. It takes the list's slot — one target,
            // named on the card — so a message costs one card above the figure,
            // never a card and a list.
            if let target = model.petComposeTarget {
                composerCard(target)
                    .background(PetNoDragZone())
                    .modifier(PetReveal(reduceMotion: reduceMotion))
            }
            if let hint = model.petTerminalHint, !hint.isEmpty {
                petFloatingText(hint, style: .secondary, lines: 2)
            }
            if let notice = model.petNotice, !notice.isEmpty {
                petFloatingText(notice, style: .primary, lines: 4)
            }
            // Sprite ABOVE the ledger (Miles, 2026-08-30): the bar reads as a
            // nameplate under the figure's feet. Both rows sit at the panel's
            // fixed bottom edge, so neither moves when reveals unfold above.
            // No focus dot: it floated at the figure's feet repeating what
            // the ledger's colored segments already say (Miles, 2026-08-30).
            SessionPetSprite(
                working: pose.animates,
                reduceMotion: reduceMotion,
                customImage: model.petCustomSprite,
                frames: model.petSpriteKit.frames(for: pose),
                pose: pose,
                frameInterval: model.petFrameInterval(for: pose),
                size: CGFloat(size.pixels),
                characterScale: characterScale * model.petRenderScale(for: pose),
                animationSpeed: model.petAnimationSpeedFactor,
                restClips: model.petRestClips(for: pose),
                rotation: model.petSpriteKit.rotations[pose],
                encounterPlayback: model.petEncounterPlayback,
                paused: PetPause.paused(occluded: model.petOccluded, locked: model.screenLocked, displayAsleep: model.displayAsleep)
            )
            .contentShape(Rectangle())
            // Declared before the single tap so SwiftUI resolves the double
            // FIRST — otherwise the opening click of a double-tap would jump
            // to the platform and the menu would open behind the raised app.
            .onTapGesture(count: 2) { toggleSessionMenu() }
            .onTapGesture { handleSpriteClick() }
            .contextMenu { spriteMenu }
            .accessibilityAddTraits(.isButton)
            .help(spriteHelp)
            .frame(width: viewportSize.width, height: viewportSize.height, alignment: .bottom)
            ledgerSlot
        }
        .padding(size.length(10))
        // Direction D (0.5.171): the sprite no longer decides how wide the
        // reading surface is. At 248 a finished row left the title 68pt, which
        // is ten characters of DM Sans 11 — measured, and exactly the "You
        // match…" Miles screenshotted.
        .frame(width: max(
            size.length(392),
            viewportSize.width + size.length(36)
        ))
        // NOT .onHover: SwiftUI's tracking area is tied to app activation, and
        // the pet lives on a nonactivating panel of an app that is almost
        // never active. The sensor registers .activeAlways itself.
        .background(HoverSensor { model.setPetHover($0) })
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleSpriteDrop(providers)
        }
    }

    // MARK: - Ledger (0.5.142)

    /// FIXED-height slot above the sprite. At rest the segmented bar and its
    /// caption; on hover the state pills CROSS-FADE into the same space.
    /// Nothing above the sprite may ever change size — that was the jumpy
    /// hover the prototype was rebuilt to kill.
    private var ledgerSlot: some View {
        let ledger = model.petLedger
        // 0.5.309 (Miles picked A, 2026-10-15): while dictating, the listening pill takes this same fixed slot, and the
        // bar and pills come back the moment it hides. Nothing above the sprite changes size either way.
        let listening = dictation.surface == .pet && dictation.pill.replacesLedger
        return ZStack {
            ledgerBar(ledger)
                .opacity(showPills || listening ? 0 : 1)
            pillsRow(ledger)
                .opacity(showPills && !listening ? 1 : 0)
                .allowsHitTesting(showPills && !listening)
            if listening {
                DictationListeningPill(pill: dictation.pill, meter: dictation.meter, floating: false,
                                       size: size, reduceMotion: reduceMotion,
                                       onFix: dictation.fixOfferID == nil ? nil : { dictation.quickFix() },
                                       onView: dictation.pillViewID == nil ? nil : { dictation.viewEditFromPill() },
                                       onUndo: dictation.pillUndoID == nil ? nil : { dictation.undoLearnedFromPill() },
                                       onUndoPolish: dictation.pillUndoPolishID == nil ? nil : { dictation.undoPolishFromPill() })
                    .transition(.opacity)
            }
        }
        .frame(height: size.length(42))
        .frame(maxWidth: .infinity)
        // 0.5.352: the resting bar is the pet's own background and drags it; the pills and the listening pill are buttons.
        .background(PetNoDragZone(active: showPills || listening))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.26), value: showPills)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: listening)
    }

    private func ledgerBar(_ ledger: PetLedger) -> some View {
        let barWidth = size.length(150)
        let total = max(ledger.running + ledger.waiting + ledger.done, 1)
        return VStack(spacing: size.length(4)) {
            HStack(spacing: ledger.segments.count > 1 ? size.length(1) : 0) {
                ForEach(ledger.segments, id: \.kind) { segment in
                    Rectangle()
                        .fill(segmentColor(segment.kind))
                        .frame(width: barWidth * CGFloat(segment.count) / CGFloat(total))
                        .modifier(LedgerBreathing(
                            active: segment.kind == .running && !reduceMotion
                        ))
                }
            }
            .frame(width: barWidth, height: size.length(7), alignment: .leading)
            // The segments used to composite down through the bar's thin
            // material onto the desktop, so the SAME token rendered two
            // different colours: measured from Miles's screen 2026-09-01, the
            // DONE segment came out #b39a67 while the DONE pill's dot — the
            // dot that names it — was #c4aa75, and RUNNING dulled to #688658.
            // The pills sit on a solid capsule; give the bar the same opaque
            // floor underneath the track so a palette colour means one colour
            // wherever it appears.
            .background(Capsule().fill(COSPalette.espressoLine.opacity(0.35)))
            .background(Capsule().fill(COSPalette.espressoCard))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(COSPalette.espressoLine, lineWidth: 1))
            Text(ledger.caption)
                .font(COSType.mono(size.typeSize(8), weight: .bold))
                .kerning(0.8)
                .foregroundStyle(ledger.isQuiet ? Color.secondary : COSPalette.plateInk)
        }
        // The pet floats over ARBITRARY wallpaper, and mono caps on a busy
        // pattern were unreadable (Miles, on-device, orange checkerboard). A
        // blur material pulls the ledger onto its own surface; the stroke
        // keeps an edge when Reduce Transparency turns the blur into a flat
        // fill. Same treatment as the pills' solid capsules, one layer softer.
        .padding(.horizontal, size.length(14))
        // Optically balanced, not numerically: with equal 6pt padding the
        // capsule measured ~20px of air above the bar against ~14px under the
        // caption on Miles's screenshot (caps have no descenders, so the text
        // box carries invisible bottom slack). Two points move top to bottom.
        .padding(.top, size.length(4))
        .padding(.bottom, size.length(6))
        .background(.thinMaterial, in: Capsule())
        .overlay(Capsule().stroke(COSPalette.espressoLine, lineWidth: 1))
    }

    private func pillsRow(_ ledger: PetLedger) -> some View {
        HStack(spacing: size.length(6)) {
            // 0.5.314 (Miles 2026-10-16): while anything records (this Mac or the glasses), REC leads the row and opens the
            // live meeting through the same showRecordingTranscript the menu bar's Open live meeting uses. "REC" matches
            // the Dock badge and keeps five pills inside the 260pt pet.
            if model.recordingCount > 0 {
                ledgerPill(
                    dot: COSPalette.live, label: "REC", count: model.recordingCount > 1 ? model.recordingCount : nil,
                    enabled: model.liveTranscriptEnabled, open: model.liveTranscriptRouteActive, index: 0
                ) {
                    model.showRecordingTranscript()
                }
            }
            ledgerPill(
                dot: COSPalette.green, label: "RUNNING", count: ledger.running,
                enabled: !sessions.isEmpty || !model.petDismissals.stamps.isEmpty,
                open: model.petExpanded, index: 0
            ) {
                model.petExpanded.toggle()
                if model.petExpanded { model.petCompletionsExpanded = false; dictation.closeList() }
                model.petLastOpenList = .running
            }
            // 0.5.316 (Miles 15:55): only while something finished is listed or its list is open (showsDonePill).
            if ledger.showsDonePill(listOpen: model.petCompletionsExpanded) {
                ledgerPill(
                    dot: COSPalette.espressoGold, label: "DONE", count: ledger.done,
                    enabled: ledger.done > 0 || model.petCompletionsExpanded, open: model.petCompletionsExpanded, index: 1
                ) {
                    model.petCompletionsExpanded.toggle()
                    if model.petCompletionsExpanded { model.petExpanded = false; dictation.closeList() }
                    model.petLastOpenList = .done
                }
            }
            // 0.5.316: only while a session waits (PetLedger.showsWaitingPill). Nothing keys off a pill's position: each
            // is its own button, `index` only staggers the reveal, and the row is centred in the fixed-width slot.
            if ledger.showsWaitingPill {
                ledgerPill(
                    dot: COSPalette.amber, label: "WAITING", count: ledger.waiting,
                    enabled: ledger.waiting > 0, open: false, index: 2
                ) {
                    // One waiting session jumps; several open the list so the
                    // choice is yours instead of arbitrary.
                    if let only = ClaudeSession.petWaitingJumpTarget(sessions) {
                        model.petFocusID = only.id
                        model.openSessionInPlatform(only)
                    } else {
                        model.petExpanded = true
                        model.petCompletionsExpanded = false
                    }
                }
            }
            // 0.5.309 (mock 05): a fourth pill, only once something has been dictated. 0.5.312 (Miles 21:40): it names
            // the history and never counts it; a count "can become just arbitrarily large".
            if !dictation.recent.isEmpty {
                ledgerPill(
                    dot: COSPalette.espressoGold, label: DictationHistory.pillLabel, count: nil,
                    enabled: true, open: dictation.listRoute != nil, index: 3
                ) {
                    model.petExpanded = false
                    model.petCompletionsExpanded = false
                    dictation.toggleRecent()
                }
            }
        }
    }

    private func ledgerPill(
        dot: Color, label: String, count: Int?, enabled: Bool, open: Bool,
        index: Int, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: size.length(4)) {
                Circle()
                    .fill(enabled ? dot : Color.secondary.opacity(0.4))
                    .frame(width: size.length(6), height: size.length(6))
                Text(count.map { "\(label) \($0)" } ?? label)
                    .font(COSType.mono(size.typeSize(8), weight: .bold))
                    .kerning(0.5)
            }
            .foregroundStyle(open ? COSPalette.cream : COSPalette.plateInk)
            .padding(.horizontal, size.length(8))
            .padding(.vertical, size.length(5))
            .background(Capsule().fill(open ? COSPalette.ink : COSPalette.espressoCard))
            .overlay(Capsule().stroke(open ? Color.clear : COSPalette.espressoLine, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        // The prototype's 4px settle with a per-pill stagger — deliberately a
        // gentle ease-out, not a spring; the overshoot read as jumpy.
        .offset(y: reduceMotion || showPills ? 0 : size.length(4))
        .animation(
            reduceMotion ? nil : .easeOut(duration: 0.3).delay(Double(index) * 0.04),
            value: showPills
        )
        .help(pillHelp(label))
    }

    private func pillHelp(_ label: String) -> String {
        switch label {
        case "REC": "Open the live meeting"
        case "RUNNING": "Live sessions"
        case "DONE": "Finished sessions"
        case DictationHistory.pillLabel: "Your latest dictations: copy one, or fix a word COS got wrong. All of them are in COS Activity."
        default: "Open the session waiting on you"
        }
    }

    private func segmentColor(_ kind: PetLedger.SegmentKind) -> Color {
        switch kind {
        case .waiting: COSPalette.amber
        case .running: COSPalette.green
        case .done: COSPalette.espressoGold
        }
    }

    private var sessionList: some View {
        // Mission rows (0.5.155, Miles-approved design B): one list, three
        // weights. Running rows are heavy and alive — rail, two-line title,
        // the mono LIVE line, workspace. Waiting gets its own amber section.
        // Idle recedes to dim one-liners. Section membership comes from the
        // executable ClaudeSession.petSections, never re-derived here.
        let grouped = ClaudeSession.petSections(sessions)
        let content = VStack(alignment: .leading, spacing: 0) {
            if !grouped.running.isEmpty {
                petSectionHeader("RUNNING", count: grouped.running.count, tint: COSPalette.green)
                ForEach(Array(grouped.running.enumerated()), id: \.element.id) { index, session in
                    if index > 0 { Divider() }
                    missionRow(session, tint: COSPalette.green)
                }
            }
            if !grouped.waiting.isEmpty {
                petSectionHeader("WAITING ON YOU", count: grouped.waiting.count, tint: COSPalette.amber)
                ForEach(Array(grouped.waiting.enumerated()), id: \.element.id) { index, session in
                    if index > 0 { Divider() }
                    missionRow(session, tint: COSPalette.amber)
                }
            }
            if !grouped.idle.isEmpty {
                petSectionHeader("IDLE", count: grouped.idle.count, tint: Color.secondary)
                ForEach(Array(grouped.idle.enumerated()), id: \.element.id) { index, session in
                    if index > 0 { Divider() }
                    idleRow(session)
                }
            }
            // Dropping a row must be undoable from the app itself. Without this
            // the only way back was `defaults delete`, and the dismissal
            // survives relaunch, so a mis-click was permanent.
            if !model.petDismissals.stamps.isEmpty {
                Divider()
                Button {
                    model.restorePetDismissals()
                } label: {
                    HStack(spacing: size.length(6)) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: size.typeSize(9), weight: .bold))
                        Text("Show \(model.petDismissals.stamps.count) dropped")
                            .font(COSType.body(size.typeSize(10)))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.vertical, size.length(6))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Put dropped sessions back in the list. Nothing was ever stopped.")
            }
        }
        return Group {
            if sessions.count > 3 {
                ScrollView {
                    content
                }
                .scrollIndicators(.hidden)
                .frame(height: size.length(240))
            } else {
                content
            }
        }
        .padding(.leading, size.length(10))
        // Trailing is tighter than leading ON PURPOSE: the rows' trailing slot
        // carries its own 4pt, so ink lands 6pt off the card edge — tucked,
        // which is what Miles asked for twice, but never touching the stroke
        // and never outside the ScrollView's clip.
        .padding(.trailing, size.length(2))
        .padding(.vertical, size.length(4))
        .background(
            .regularMaterial,
            in: RoundedRectangle(cornerRadius: size.length(12), style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: size.length(12), style: .continuous)
                .stroke(COSPalette.espressoLine, lineWidth: 1)
        )
    }

    private func petSectionHeader(_ label: String, count: Int, tint: Color) -> some View {
        HStack(spacing: size.length(5)) {
            Circle()
                .fill(tint)
                .frame(width: size.length(6), height: size.length(6))
            Text("\(label) \(count)")
                .font(COSType.mono(size.typeSize(8), weight: .bold))
                .kerning(0.5)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.top, size.length(7))
        .padding(.bottom, size.length(3))
    }

    /// The slot's second line. It exists to answer "which one is this", so when
    /// the workspace cannot — because another row on screen shares this name AND
    /// this workspace — it gives way to the time instead. Live rows show when
    /// they were opened; finished rows show when they finished, which is the
    /// figure Miles asked for (2026-09-01). Rows with a unique name are
    /// untouched, and so are rows that merely share a name across different
    /// workspaces: there the workspace is already doing the job.
    private func slotSecondLine(for session: ClaudeSession) -> String {
        // 0.5.229: a scheduled job says what it is; its folder ("scripts") says nothing.
        if session.isScheduledJob { return "Scheduled job" }
        guard indistinguishableSessionIDs.contains(session.id),
              let opened = session.createdDate else { return session.workspace }
        return PetRowIdentity.clockLabel(opened)
    }

    private func slotSecondLine(for row: PetCompletion) -> String {
        guard indistinguishableCompletionIDs.contains(row.id) else { return row.workspace }
        return PetRowIdentity.clockLabel(row.finishedAt)
    }

    private var indistinguishableSessionIDs: Set<String> {
        PetRowIdentity.indistinguishable(
            sessions.map { (id: $0.id, name: $0.title, workspace: $0.workspace) }
        )
    }

    private var indistinguishableCompletionIDs: Set<String> {
        PetRowIdentity.indistinguishable(
            model.petCompletions.map { (id: $0.id, name: $0.name, workspace: $0.workspace) }
        )
    }

    /// A live session as a Direction D row. A LIVE row leads with its NAME —
    /// the same name the Sessions tab shows — because the point of the running
    /// list is spotting which session is which at a glance. It used to lead
    /// with the live summary, and for any resumed session that summary is the
    /// boilerplate "This session is being continued from a previous…", so
    /// several running rows read identically while their real names sat demoted
    /// underneath (Miles, 2026-09-01). What it is DOING moves to the second
    /// line. Finished rows keep leading with their outcome: there, what it did
    /// is the useful thing, and that is the 0.5.171 design.
    /// Actions are SIBLINGS of the row button, never nested in its label — a
    /// nested Button never receives the click on macOS.
    private func missionRow(_ session: ClaudeSession, tint: Color) -> some View {
        petRowD(
            id: session.id,
            outcome: session.title,
            title: session.petLiveLine,
            mark: session.petProviderMark,
            markTint: providerTint(session.provider),
            tint: tint,
            age: session.compactAgeLabel() ?? "",
            workspace: slotSecondLine(for: session),
            breathing: session.isPetWorking,
            dim: false,
            primary: {
                model.petFocusID = session.id
                // 0.5.250: a Work New session still running on the COS server opens in Control, as a scheduled job does.
                if session.heldByServer {
                    // 0.5.229: a scheduled job has no platform window; it opens in Control.
                    presenter.openInControl(session)
                } else {
                    model.openSessionInPlatform(session)
                }
            },
            actions: PetRowActions(
                openInPlatform: session.heldByServer ? nil : {
                    model.petFocusID = session.id
                    model.openSessionInPlatform(session)
                },
                openInControl: { presenter.openInControl(session) },
                send: model.canMessagePetSession(session) ? { model.openPetComposer(for: session) } : nil,
                clear: model.canDismissPetSession(session)
                    ? { model.dismissPetSession(session) } : nil,
                clearLabel: "Drop from the list",
                clearHelp: "Drop from the pet list. The session keeps running."
            )
        )
    }

    /// An idle-alive session: the same row, dimmed. The fleet's periphery
    /// should read as periphery, but it must not read as a DIFFERENT shape —
    /// which includes leading with the NAME, exactly like a running row.
    private func idleRow(_ session: ClaudeSession) -> some View {
        petRowD(
            id: session.id,
            outcome: session.title,
            title: session.petIdleLine,
            mark: session.petProviderMark,
            markTint: providerTint(session.provider).opacity(0.75),
            tint: Color.secondary,
            age: session.compactAgeLabel() ?? "",
            workspace: slotSecondLine(for: session),
            breathing: false,
            dim: true,
            primary: {
                model.petFocusID = session.id
                // 0.5.250: a Work New session still running on the COS server opens in Control, as a scheduled job does.
                if session.heldByServer {
                    presenter.openInControl(session)
                } else {
                    model.openSessionInPlatform(session)
                }
            },
            actions: PetRowActions(
                openInPlatform: session.heldByServer ? nil : {
                    model.petFocusID = session.id
                    model.openSessionInPlatform(session)
                },
                openInControl: { presenter.openInControl(session) },
                send: model.canMessagePetSession(session) ? { model.openPetComposer(for: session) } : nil,
                clear: model.canDismissPetSession(session)
                    ? { model.dismissPetSession(session) } : nil,
                clearLabel: "Drop from the list",
                clearHelp: "Drop from the pet list. The session keeps running."
            )
        )
    }

    /// The three paths off a row. Optional so a row that cannot be dropped
    /// simply does not offer it, rather than offering a dead control.
    private struct PetRowActions {
        var openInPlatform: (() -> Void)?
        var openInControl: (() -> Void)?
        /// 0.5.234: message the session from the pet. Nil on a row that cannot
        /// take one (a scheduled job, a provider the server does not bind, a
        /// finished row), so the slot never shows a dead control.
        var send: (() -> Void)?
        var clear: (() -> Void)?
        var clearLabel: String = "Clear this entry"
        var clearHelp: String = "Clear this finished entry"
    }

    /// ONE row shape for every list (Direction D, Miles 2026-09-01). Line one
    /// is what the session did or is doing, in the body face at 12pt, inside a
    /// ticker window that scrolls ONLY while this row is hovered. Line two is
    /// identity: the platform glyph and the title. The trailing slot is a
    /// FIXED 57pt frame with two occupants that cross-fade, so hover changes
    /// no layout — the same contract ledgerSlot holds one layer up, and the
    /// reason the first hover prototype was rebuilt.
    private func petRowD(
        id: String,
        outcome: String,
        title: String,
        mark: PetProvider.Mark,
        markTint: Color,
        tint: Color,
        age: String,
        workspace: String,
        breathing: Bool,
        dim: Bool,
        primary: @escaping () -> Void,
        actions: PetRowActions
    ) -> some View {
        let hovered = hoveredRowID == id
        return HStack(spacing: 0) {
            Button(action: primary) {
                VStack(alignment: .leading, spacing: size.length(2)) {
                    HStack(spacing: size.length(6)) {
                        if breathing {
                            Circle()
                                .fill(tint)
                                .frame(width: size.length(5), height: size.length(5))
                                .modifier(LedgerBreathing(active: !reduceMotion))
                        }
                        TickerLine(
                            text: outcome,
                            fontSize: size.typeSize(12),
                            tint: dim ? Color.secondary : Color.primary,
                            reduceMotion: reduceMotion,
                            face: .body,
                            weight: .semibold,
                            active: hovered
                        )
                    }
                    HStack(spacing: size.length(5)) {
                        providerGlyph(mark, tint: markTint)
                        Text(title)
                            .font(COSType.body(size.typeSize(9)))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }
                .padding(.vertical, size.length(7))
                .padding(.leading, size.length(11))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open in platform")
            petRowSlot(age: age, workspace: workspace, tint: tint,
                       hovered: hovered, actions: actions)
        }
        // The rail is an OVERLAY, never an HStack child: a bare Shape in the
        // row accepts any offered height, and under the panel's sizeThatFits
        // probe one running row absorbed ~800px of blank card (2026-08-31).
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: size.length(2))
                .fill(tint)
                .frame(width: size.length(3))
                .padding(.vertical, size.length(6))
        }
        // NO trailing overhang. Both lists put their rows inside a ScrollView
        // once they pass three items, and a ScrollView CLIPS to its bounds, so
        // in the scrolling branch (>3 rows) every negative trailing inset here was cutting the trailing
        // slot instead of moving it: measured 2026-09-01 on 0.5.173, the age
        // rendered "7" for "7m" and the workspace "mu-chief-staf" for
        // "mu-chief-staff", with no ellipsis, because the last 4pt lay outside
        // the clip. On hover the row's 4pt plus the glyph row's own 4pt put 8pt
        // outside and sliced the trailing action. The tucked look comes from
        // the CONTAINER's trailing inset instead, where nothing is clipped.
        // NOT .onHover: SwiftUI's tracking area is tied to app activation and
        // the pet is a nonactivating panel, so it would effectively never fire.
        .background(HoverSensor { inside in
            if inside { hoveredRowID = id } else if hoveredRowID == id { hoveredRowID = nil }
        })
        // The slot's three paths are pointer-only. They must also exist where
        // a pointer is not the input.
        .contextMenu {
            if let open = actions.openInPlatform {
                Button("Open in platform", action: open)
            }
            if let control = actions.openInControl {
                Button("Open the session view", action: control)
            }
            if let send = actions.send {
                Button("Message this session", action: send)
            }
            if let clear = actions.clear {
                Button(actions.clearLabel, action: clear)
            }
        }
    }

    /// The trailing slot: one FIXED frame, two occupants. At rest the age over
    /// the workspace; under the pointer the three paths. Only opacity crosses.
    private func petRowSlot(
        age: String, workspace: String, tint: Color,
        hovered: Bool, actions: PetRowActions
    ) -> some View {
        ZStack(alignment: .trailing) {
            VStack(alignment: .trailing, spacing: size.length(2)) {
                Text(age)
                    .font(COSType.mono(size.typeSize(8), weight: .bold))
                    .foregroundStyle(tint)
                Text(workspace.lowercased())
                    .font(COSType.body(size.typeSize(8)))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            // Matches rowAction's 4pt hit padding so the resting text and the
            // hover glyphs share one trailing edge. Insetting the text is safe;
            // outsetting the glyphs was not, because the clip is on this side.
            .padding(.trailing, size.length(4))
            .frame(maxWidth: .infinity, alignment: .trailing)
            .opacity(hovered ? 0 : 1)

            HStack(spacing: 0) {
                if let open = actions.openInPlatform {
                    rowAction("arrow.up.forward.app", help: "Open in platform", action: open)
                }
                if let control = actions.openInControl {
                    rowAction("text.alignleft",
                              help: "Open the session view in COS Control", action: control)
                }
                if let send = actions.send {
                    rowAction("paperplane", help: "Message this session", action: send)
                }
                if let clear = actions.clear {
                    rowAction("xmark", help: actions.clearHelp, action: clear)
                }
            }
            // rowAction carries 4pt of hit padding, so its glyph ink already
            // sits 4pt inside this row's trailing edge. The age and workspace
            // are inset by the SAME 4pt above, so both occupants line up on one
            // edge WITHOUT anything crossing the ScrollView's clip boundary.
            .opacity(hovered ? 1 : 0)
            .allowsHitTesting(hovered)
        }
        // 74, not 57: four glyphs at 17pt each (9pt ink + 4pt hit padding a
        // side) plus the shared 4pt edge. Still FIXED — a row without a send
        // path shows three glyphs in the same frame, so hover moves nothing.
        .frame(width: size.length(74), alignment: .trailing)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: hovered)
    }

    /// One platform mark for every row type, so a provider can never look
    /// different in one list than in another. Direction D puts it on the
    /// identity line beside the title, where the 54pt wordmark block it
    /// replaced was spending width the title needed.
    private func providerGlyph(_ mark: PetProvider.Mark, tint: Color) -> some View {
        Group {
            switch mark {
            case .asset(let name):
                // The real logo, bundled and tinted like every other template
                // mark in the app, so it reads in light and dark alike.
                Image(nsImage: COSBrand.svg(name))
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size.typeSize(11), height: size.typeSize(11))
            case .symbol(let name):
                Image(systemName: name)
                    .font(.system(size: size.typeSize(10), weight: .bold))
            }
        }
        .foregroundStyle(tint)
        .frame(width: size.typeSize(12), alignment: .leading)
    }

    /// One shared control for a row's three paths, so they cannot drift in
    /// size, tint or hit area.
    private func rowAction(
        _ symbol: String, help: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size.typeSize(9), weight: .bold))
                .foregroundStyle(.secondary)
                .padding(size.length(4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        // These are icon-only controls. `.help` is a POINTER affordance; it is
        // not exposed to VoiceOver, so without this the three row actions read
        // as unlabelled buttons. Reuses the same string, so the label can never
        // drift from the tooltip.
        .accessibilityLabel(help)
    }

    /// Finished sessions. Lives on the ~310pt pet, so the list is capped and
    /// scrolls in a fixed frame — an unbounded ForEach outside a scroll frame
    /// is the Add-a-voice 34-row failure again.
    private var completionsList: some View {
        // FIXED height when overflowing, mirroring sessionList above. The first
        // build capped the ScrollView with a maximum-height frame — but the
        // panel sizes itself with sizeThatFits, under which a ScrollView's
        // ideal height collapses, so six chips rendered as an empty white
        // capsule with every row unreachable (Miles, 2026-08-30).
        let content = VStack(alignment: .leading, spacing: 0) {
                ForEach(model.petCompletions) { row in
                    petRowD(
                        id: row.id,
                        // The row now says what the session DID. Before 0.5.171
                        // every finished row printed the literal "Finished", so
                        // two forked sessions read as the same three tokens.
                        // Finished rows lead with the NAME too, matching the live
                        // rows and the Sessions tab. 0.5.171 moved the outcome up
                        // here because every row printed the literal "Finished";
                        // leading with the name solves that just as well, because
                        // names differ, while summaries do NOT — a resumed session
                        // carries the same "This session is being continued from a
                        // previous..." boilerplate as every other resumed session,
                        // so the outcome line reproduced the very collision it was
                        // meant to fix (Miles, 2026-09-01). What it did stays, one
                        // line down, where it still reads.
                        outcome: row.name.isEmpty
                            ? (row.summary.isEmpty ? "Finished" : row.summary)
                            : row.name,
                        // 0.5.229: a scheduled job keeps one row that counts its runs today.
                        title: row.isScheduledJob ? row.runsLabel() : (row.summary.isEmpty ? "Finished" : row.summary),
                        mark: PetProvider.mark(row.provider),
                        markTint: providerTint(row.provider),
                        tint: COSPalette.espressoGold,
                        age: PetCompletion.compactAge(row.finishedAt),
                        workspace: slotSecondLine(for: row),
                        breathing: false,
                        dim: row.seen,
                        primary: {
                            if let session = ClaudeSession.fromCompletion(row) {
                                presenter.openInControl(session)
                            }
                        },
                        actions: PetRowActions(
                            openInPlatform: row.isScheduledJob ? nil : {
                                if let session = ClaudeSession.fromCompletion(row) {
                                    model.openSessionInPlatform(session)
                                }
                            },
                            openInControl: {
                                if let session = ClaudeSession.fromCompletion(row) {
                                    presenter.openInControl(session)
                                }
                            },
                            clear: { model.clearPetCompletion(row) },
                            clearLabel: "Clear this entry",
                            clearHelp: "Clear this finished entry"
                        )
                    )
                    if row.id != model.petCompletions.last?.id {
                        Divider()
                    }
                }
            }
        return Group {
            if model.petCompletions.count > 3 {
                ScrollView {
                    content
                }
                // The overlay indicator painted on the same right edge the
                // row's controls live on, and the 10pt inset that dodged it
                // is exactly the dead space Miles kept pointing at.
                .scrollIndicators(.hidden)
                .frame(height: size.length(160))
            } else {
                content
            }
        }
        .padding(.leading, size.length(10))
        // Trailing is tighter than leading ON PURPOSE: the rows' trailing slot
        // carries its own 4pt, so ink lands 6pt off the card edge — tucked,
        // which is what Miles asked for twice, but never touching the stroke
        // and never outside the ScrollView's clip.
        .padding(.trailing, size.length(2))
        .padding(.vertical, size.length(4))
        .background(
            .regularMaterial,
            in: RoundedRectangle(cornerRadius: size.length(12), style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: size.length(12), style: .continuous)
                .stroke(COSPalette.espressoLine, lineWidth: 1)
        )
    }

    /// One surface language for text floating over wallpaper: the ledger's
    /// blur material on the lists' 12pt rounded rect. The old Capsule grew
    /// fat semicircular flanks around multi-line notices.
    private func petFloatingText(_ text: String, style: HierarchicalShapeStyle, lines: Int) -> some View {
        Text(text)
            .font(COSType.body(size.typeSize(10)))
            .foregroundStyle(style)
            .lineLimit(lines)
            .padding(.horizontal, size.length(12))
            .padding(.vertical, size.length(6))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: size.length(12), style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: size.length(12), style: .continuous)
                    .stroke(COSPalette.espressoLine, lineWidth: 1)
            )
    }

    private var spriteHelp: String {
        let base = focus.map { "\(pose.title) · \($0.petStateCaption) · \($0.providerLabel)" } ?? pose.title
        return // Gate on "is there a list to show", the same predicate toggleSessionMenu
        // uses. Gating on a session count left the gesture unadvertised at
        // RUNNING 1 — the case the count guard was removed for.
        (!sessions.isEmpty || !model.petCompletions.isEmpty || !model.petDismissals.stamps.isEmpty)
            ? base + " · double-click for the session list · right-click to hide or calm it"
            : base + " · right-click to hide or calm it"
    }

    /// Right-click on the figure (Miles, 2026-09-19, after Codex's pet offers
    /// "Hide pet"): hide it, or turn its motion down. Only the figure carries
    /// this menu; the rows keep their own. Hide is the Session pet switch in
    /// Control's menu-bar panel, which is where the pet comes back.
    @ViewBuilder private var spriteMenu: some View {
        ForEach(PetMotion.allCases) { motion in
            Toggle(motion.title, isOn: Binding(
                get: { model.petMotion == motion },
                set: { if $0 { model.setPetMotion(motion) } }
            ))
        }
        Divider()
        Button("Hide pet") { model.setPetEnabled(false) }
        Divider()
        // Onboarding P1: the panel's settings and the setup guide, reachable from the pet too.
        Button("Settings…") { model.showSettings?() }
        Button("Setup guide…") { model.showSetupGuide?() }
    }

    private func handleSpriteClick() {
        guard presenter.consumeSpriteTap() else { return }
        if let focus { model.openSessionInPlatform(focus) }
    }

    /// Double-click the figure to open and close the menu. This is the ONLY
    /// gesture that does both, so it must not care which list is showing:
    /// - anything open -> remember which, then close
    /// - nothing open  -> reopen the remembered one
    ///
    /// It used to guard on `sessions.count > 1`, which made the gesture a
    /// silent no-op for the very common one-running-session case (Miles,
    /// 2026-09-01, at RUNNING 1), and it only ever toggled the RUNNING list,
    /// so a double-click while DONE was open appeared to do nothing at all.
    /// Gate on "is there anything to show" instead of a session count.
    private func toggleSessionMenu() {
        guard presenter.consumeSpriteTap() else { return }
        if dictation.listRoute != nil, !model.petExpanded, !model.petCompletionsExpanded {
            dictation.closeList()
            return
        }
        if model.petExpanded || model.petCompletionsExpanded {
            model.petLastOpenList = model.petCompletionsExpanded ? .done : .running
            model.petExpanded = false
            model.petCompletionsExpanded = false
            return
        }
        // Reopen where they left off, but never onto an empty card: fall
        // through to the other list rather than opening nothing.
        let hasRunning = !sessions.isEmpty || !model.petDismissals.stamps.isEmpty
        let hasDone = !model.petCompletions.isEmpty
        switch model.petLastOpenList {
        case .done:
            if hasDone { model.petCompletionsExpanded = true }
            else if hasRunning { model.petExpanded = true }
        case .running:
            if hasRunning { model.petExpanded = true }
            else if hasDone { model.petCompletionsExpanded = true }
        }
    }

    private func handleSpriteDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL? = {
                if let url = item as? URL { return url }
                if let data = item as? Data {
                    return URL(dataRepresentation: data, relativeTo: nil)
                }
                return nil
            }()
            guard let url else { return }
            Task { @MainActor in
                model.installPetSprite(from: url)
            }
        }
        return true
    }

    private func providerTint(_ provider: String) -> Color {
        switch provider {
        case "codex": Color(red: 0.10, green: 0.55, blue: 0.48)
        case "cursor": Color(red: 0.42, green: 0.38, blue: 0.86)
        default: Color(red: 0.78, green: 0.45, blue: 0.22)
        }
    }

    // MARK: - Composer (0.5.234)

    /// A message into ONE session, from the pet. The card names its target on
    /// the first line, the field and the round send button sit on the second,
    /// and one line under them says where the message is. Send moves the text
    /// out of the field into a chip (it left), the button turns into a ring
    /// (in flight) and then a check (the session has it); the card's edge goes
    /// gold on acceptance and the card closes itself. A refusal keeps the card,
    /// prints the server's copy verbatim and puts the text back in the field.
    private func composerCard(_ target: ClaudeSession) -> some View {
        let phase = model.petSendPhase
        let accepted = phase.accepted
        return VStack(alignment: .leading, spacing: size.length(6)) {
            HStack(spacing: size.length(6)) {
                Text("TO")
                    .font(COSType.mono(size.typeSize(8), weight: .bold))
                    .kerning(0.8)
                    .foregroundStyle(.secondary)
                providerGlyph(target.petProviderMark, tint: providerTint(target.provider))
                Text(target.title)
                    .font(COSType.body(size.typeSize(10), weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                Button { model.closePetComposer() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: size.typeSize(9), weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(size.length(4))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close. A message in flight still lands.")
                .accessibilityLabel("Close the message card")
            }
            if let sent = model.petSentText {
                HStack {
                    Spacer(minLength: size.length(40))
                    Text(verbatim: sent)
                        .font(COSType.body(size.typeSize(10)))
                        .lineLimit(3)
                        .padding(.horizontal, size.length(9))
                        .padding(.vertical, size.length(5))
                        .background(
                            (accepted ? COSPalette.espressoGold.opacity(0.18) : COSPalette.espressoRaised),
                            in: RoundedRectangle(cornerRadius: size.length(9), style: .continuous)
                        )
                }
                .transition(reduceMotion ? .opacity
                    : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
            }
            HStack(alignment: .bottom, spacing: size.length(6)) {
                TextField(model.petEditingTurn == nil ? composerPlaceholder(target) : "Edit the queued message…",
                          text: $model.petComposeDraft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(COSType.body(size.typeSize(11)))
                    .lineLimit(1...6)
                    .focused($composerFocused)
                    .onSubmit { model.sendPetMessage() }
                    .onExitCommand { model.escapePetComposer() }
                    .disabled(phase.isSending || phase.isBlocked)
                    .padding(.horizontal, size.length(10))
                    .padding(.vertical, size.length(6))
                    .background(COSPalette.espressoCard, in: RoundedRectangle(cornerRadius: size.length(10), style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: size.length(10), style: .continuous)
                            .stroke(model.petEditingTurn != nil ? COSPalette.amber
                                    : composerFocused ? COSPalette.espressoGold.opacity(0.7) : COSPalette.espressoLine, lineWidth: 1)
                    )
                    .help(model.petEditingTurn == nil
                          ? "Return sends. Option-Return starts a new line. Escape closes."
                          : "Return replaces the queued message. Escape keeps it as it was.")
                sendButton(phase)
            }
            if let line = phase.statusLine {
                Text(verbatim: line)
                    .font(COSType.body(size.typeSize(9)))
                    .foregroundStyle(composerStatusTint(phase))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let hint = model.petComposeHint {
                Text(verbatim: hint)
                    .font(COSType.body(size.typeSize(9)))
                    .foregroundStyle(.tertiary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = model.petQueueNote {
                Text(verbatim: note)
                    .font(COSType.body(size.typeSize(9)))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            queuedRows(target)
            if case .failed = phase {
                // The pane has Fork, Retry and Continue anyway; the pet does not
                // grow them. One quiet path to where they live.
                Button("Open the session view") { presenter.openInControl(target) }
                    .buttonStyle(.plain)
                    .font(COSType.body(size.typeSize(9), weight: .semibold))
                    .foregroundStyle(COSPalette.espressoAccent)
            }
        }
        .padding(.horizontal, size.length(10))
        .padding(.vertical, size.length(8))
        .background(
            .regularMaterial,
            in: RoundedRectangle(cornerRadius: size.length(12), style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: size.length(12), style: .continuous)
                .stroke(accepted ? COSPalette.espressoGold : COSPalette.espressoLine, lineWidth: accepted ? 1.5 : 1)
        )
        .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: model.petSentText)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: accepted)
        .onAppear {
            // The panel became key a moment ago; the field exists once this
            // card has laid out, so the focus ask waits a beat.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { composerFocused = true }
        }
        .onDisappear { composerFocused = false }
    }

    private func composerPlaceholder(_ target: ClaudeSession) -> String {
        switch target.provider {
        case "codex": "Message this Codex session…"
        case "cursor": "Message this Cursor session…"
        default: "Message this Claude session…"
        }
    }

    private func composerStatusTint(_ phase: PetSendPhase) -> Color {
        switch phase {
        case .landed, .queued: COSPalette.green
        case .failed, .blocked: COSPalette.amber
        case .idle, .sending: Color.secondary
        }
    }

    /// What is parked behind the target (0.5.235): waiting and delivering rows,
    /// in queue order, at most three on the card, each with its place, its text
    /// (the full text when this Mac queued it, the server's preview otherwise)
    /// and an × that cancels a waiting one. A delivering row cannot be recalled
    /// and shows no ×. Past three the pane has the rest.
    @ViewBuilder
    private func queuedRows(_ target: ClaudeSession) -> some View {
        let rows = QueuedSessionTurn.cardRows(model.petQueuedTurns)
        let waiting = model.petQueuedTurns.filter(\.isWaiting).count
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: size.length(3)) {
                HStack(spacing: size.length(5)) {
                    Circle().fill(COSPalette.amber).frame(width: size.length(5), height: size.length(5))
                    Text("QUEUED \(waiting)")
                        .font(COSType.mono(size.typeSize(8), weight: .bold))
                        .kerning(0.5)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                ForEach(rows) { turn in
                    let expanded = model.petExpandedTurnID == turn.clientTurnId
                    let editing = model.petEditingTurn?.clientTurnId == turn.clientTurnId
                    VStack(alignment: .leading, spacing: size.length(4)) {
                        HStack(alignment: .firstTextBaseline, spacing: size.length(6)) {
                            Text(editing ? "Editing" : turn.stateLine)
                                .font(COSType.mono(size.typeSize(8), weight: .bold))
                                .foregroundStyle(editing ? COSPalette.amber : turn.isDelivering ? COSPalette.green : COSPalette.espressoAccent)
                                .frame(width: size.length(58), alignment: .leading)
                            // The text is the disclosure: one line folded, the whole
                            // message open. A Button, so it reads as one and VoiceOver
                            // can say so; the × stays a sibling.
                            Button { model.togglePetExpandedTurn(turn) } label: {
                                Text(verbatim: model.queuedTurnText(turn))
                                    .font(COSType.body(size.typeSize(10)))
                                    .lineLimit(expanded ? 12 : 1)
                                    .truncationMode(.tail)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: expanded)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(expanded ? "Fold" : "Show the whole message")
                            .accessibilityLabel(expanded ? "Fold queued message" : "Show the whole queued message")
                            if turn.cancellable {
                                Button { model.cancelPetQueuedTurn(turn) } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: size.typeSize(8), weight: .bold))
                                        .foregroundStyle(.secondary)
                                        .padding(size.length(3))
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("Cancel this queued message. It will not be sent.")
                                .accessibilityLabel("Cancel queued message")
                            }
                        }
                        if expanded {
                            HStack(spacing: size.length(10)) {
                                if !model.queuedTurnHasFullText(turn) {
                                    Text("First 80 characters; queued from the glasses or phone.")
                                        .font(COSType.body(size.typeSize(8)))
                                        .foregroundStyle(.tertiary)
                                }
                                Spacer(minLength: 0)
                                if turn.cancellable {
                                    Button("Edit") { model.beginEditingPetTurn(turn) }
                                        .buttonStyle(.plain)
                                        .font(COSType.body(size.typeSize(9), weight: .semibold))
                                        .foregroundStyle(COSPalette.espressoAccent)
                                        .help("Put this message in the field. Return replaces it in the queue.")
                                }
                            }
                            .padding(.leading, size.length(64))
                        }
                    }
                }
                if waiting > rows.filter(\.isWaiting).count {
                    Button("\(waiting - rows.filter(\.isWaiting).count) more in the session view") { presenter.openInControl(target) }
                        .buttonStyle(.plain)
                        .font(COSType.body(size.typeSize(9), weight: .semibold))
                        .foregroundStyle(COSPalette.espressoAccent)
                }
            }
            .padding(.top, size.length(2))
        }
    }

    /// The round control: a paperplane that can be pressed, a ring while the
    /// turn is in flight, a check once the session has it. Same footprint in
    /// every state so the field never shifts under the pointer. The ring and
    /// the check are NOT buttons: a disabled Button is dimmed by the system,
    /// and the one moment the control must read at full strength is the check.
    private func sendButton(_ phase: PetSendPhase) -> some View {
        let diameter = size.length(26)
        return ZStack {
            if phase.isSending {
                sendRing
            } else if phase.accepted {
                sendCheck
            } else {
                sendPlane(blocked: phase.isBlocked)
            }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityLabel(phase.accepted ? "Sent" : (phase.isSending ? "Sending" : "Send message"))
        .help(phase.accepted ? "The session has it." : (phase.isSending ? "Sending…" : "Send (Return)"))
        .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.72), value: phase)
    }

    private var sendRing: some View {
        ZStack {
            Circle().fill(COSPalette.espressoCard)
            Circle().stroke(COSPalette.espressoLine, lineWidth: 1)
            COSSpinner(size: COSProgressStyle.spinnerSize(.small), ink: COSPalette.espressoAccent, track: COSPalette.espressoLine)
                .accessibilityElement().accessibilityLabel("In progress").accessibilityAddTraits(.updatesFrequently)
                .scaleEffect(0.65)  // 0.5.403: COSProgressStyle's default spinner follows the look; the pet's keeps 0.5.401's
        }
        .transition(.opacity)
    }

    private var sendCheck: some View {
        ZStack {
            Circle().fill(COSPalette.green)
            Image(systemName: "checkmark")
                .font(.system(size: size.typeSize(11), weight: .bold))
                .foregroundStyle(COSPalette.cream)
        }
        .transition(reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity))
    }

    private func sendPlane(blocked: Bool) -> some View {
        let draft = model.petComposeDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let ready = !draft.isEmpty && !blocked
        let fill: Color = ready ? COSPalette.espressoGold : COSPalette.espressoCard
        let edge: Color = ready ? Color.clear : COSPalette.espressoLine
        let ink: Color = ready ? COSPalette.ink : Color.secondary
        return Button { model.sendPetMessage() } label: {
            ZStack {
                Circle().fill(fill)
                Circle().stroke(edge, lineWidth: 1)
                Image(systemName: "paperplane.fill")
                    .font(.system(size: size.typeSize(10), weight: .bold))
                    .foregroundStyle(ink)
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!ready)
        .transition(.opacity)
    }
}

/// The LIVE line's news ticker. A fixed window, hidden overflow, and the
/// text sliding through it — only when it actually overflows. Two copies
/// separated by a gap make the wrap seamless; the width comes from the
/// monospaced advance in PetTicker, so no layout pass is needed to decide.
private struct TickerLine: View {
    let text: String
    let fontSize: CGFloat
    let tint: Color
    var reduceMotion: Bool
    /// The measurement face. The 0.6em fast path is a fact about JetBrains
    /// Mono ONLY; asking it about a proportional face would answer "it fits"
    /// for text that overflows, and the window would clip it with neither
    /// motion nor an ellipsis.
    var face: PetTicker.Face = .mono
    var weight: Font.Weight = .bold
    /// Hover gate (0.5.171). Four stacked rows scrolling at once is noise, and
    /// the pointer is on one row, so exactly one line moves. The 1.4s hold
    /// covers a pointer sweeping down the list without stopping.
    var active: Bool = true
    @State private var rolling = false

    var body: some View {
        GeometryReader { geo in
            let travel = PetTicker.width(text, fontSize: fontSize, face: face) + PetTicker.gap
            let scrolls = !reduceMotion && active
                && PetTicker.scrolls(text, fontSize: fontSize,
                                     container: geo.size.width, face: face)
            Group {
                if scrolls {
                    HStack(spacing: PetTicker.gap) {
                        tickerText
                        // The second copy exists ONLY to cover the wrap;
                        // without it the line blanks out between loops.
                        tickerText
                    }
                    .fixedSize()
                    .offset(x: rolling ? -travel : 0)
                } else {
                    // NOT fixedSize: that forces full width, so lineLimit
                    // never truncates and a too-long line is cut mid-glyph
                    // with no ellipsis — the permanent state of every running
                    // row under Reduce Motion (QA, 2026-08-31).
                    tickerText.truncationMode(.tail)
                }
            }
            .frame(width: geo.size.width, alignment: .leading)
            .clipped()
            // Keyed on the text AND the geometry that decides whether it
            // scrolls: keying on text alone left the ticker frozen when the
            // row narrowed under it (the drop x appears at ten minutes).
            .task(id: "\(text)|\(scrolls)|\(fontSize)") {
                rolling = false
                guard scrolls else { return }
                try? await Task.sleep(for: .seconds(PetTicker.startHold))
                guard !Task.isCancelled else { return }
                withAnimation(
                    .linear(duration: PetTicker.loopDuration(text, fontSize: fontSize, face: face))
                        .repeatForever(autoreverses: false)
                ) {
                    rolling = true
                }
            }
        }
        .frame(height: fontSize * 1.7)
    }

    private var tickerText: some View {
        Text(text)
            .font(face == .mono ? COSType.mono(fontSize, weight: weight)
                                : COSType.body(fontSize, weight: weight))
            .foregroundStyle(tint)
            .lineLimit(1)
    }
}

/// Fade-in with a 4pt rise for content that just entered the layout. Appear
/// only, by design: pinned lists close on a click (pill or outside), and an
/// instant close under a deliberate click reads as response, not as motion
/// worth animating.
private struct PetReveal: ViewModifier {
    var reduceMotion: Bool
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: reduceMotion || shown ? 0 : 4)
            .onAppear {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) { shown = true }
            }
            .onDisappear { shown = false }
    }
}

/// Subtle life on the running segment: a slow opacity breathe, well inside the
/// "just a little bit" band (the 11px-oscillation correction applies to any
/// at-rest motion). Never runs under reduced motion or on non-running kinds.
private struct LedgerBreathing: ViewModifier {
    var active: Bool
    @State private var dim = false

    func body(content: Content) -> some View {
        content
            .opacity(active && dim ? 0.62 : 1)
            .onAppear { sync() }
            // Starting only on appear left a recycled segment that BECAME
            // running permanently still (QA, 2026-08-31).
            .onChange(of: active) { _, _ in sync() }
    }

    private func sync() {
        guard active else {
            dim = false
            return
        }
        withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
            dim = true
        }
    }
}

/// AppKit tracking area with `.activeAlways`. SwiftUI's `.onHover` arms only
/// while the app is active, and the pet is a nonactivating panel of a menu-bar
/// app — its hover would effectively never fire. `hitTest` returns nil so the
/// sensor can never swallow a click meant for the sprite or a pill.
/// Internal since 0.5.309: the dictation card pauses its fold-away on hover with the same activation-free sensor.
struct HoverSensor: NSViewRepresentable {
    var onChange: (Bool) -> Void

    func makeNSView(context: Context) -> HoverSensorView {
        HoverSensorView(onChange: onChange)
    }

    func updateNSView(_ view: HoverSensorView, context: Context) {
        view.onChange = onChange
    }
}

final class HoverSensorView: NSView {
    var onChange: (Bool) -> Void

    init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func mouseEntered(with event: NSEvent) { onChange(true) }
    override func mouseExited(with event: NSEvent) { onChange(false) }
}

// MARK: - Dictation on the pet (0.5.309)

extension SessionPetRoot {
    /// Recent dictations in the pet's own list (mock 05): newest first, where each one went, Copy on every row, and the
    /// RUNNING section under it as in the mock. A row opens the full text; Fix a word teaches the dictionary (mock 06).
    func dictationList(_ route: DictationListRoute) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            switch route {
            case .recent:
                // The latest 10, then a way to all of them (0.5.312). No count: the history can be long.
                HStack(spacing: size.length(5)) {
                    Circle().fill(COSPalette.espressoGold).frame(width: size.length(6), height: size.length(6))
                    Text("LATEST DICTATIONS").font(COSType.mono(size.typeSize(8), weight: .bold)).kerning(0.5).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.top, size.length(7))
                .padding(.bottom, size.length(3))
                // FIXED height when overflowing: a ScrollView's ideal height collapses under the panel's sizeThatFits.
                if dictation.petRecent.count > 3 {
                    ScrollView { dictationRows }
                        .scrollIndicators(.hidden)
                        .frame(height: size.length(176))
                } else {
                    dictationRows
                }
                Divider()
                // 0.5.318 Suggest only: the corrections waiting for review, one row, into Activity → Dictation.
                if !dictation.suggestions.suggestions.isEmpty {
                    Button {
                        dictation.closeList()
                        model.openDictationInActivity()
                    } label: {
                        HStack {
                            let n = dictation.suggestions.suggestions.count
                            Text(n == 1 ? "1 suggested correction" : "\(n) suggested corrections")
                                .font(COSType.body(size.typeSize(11), weight: .semibold))
                                .foregroundStyle(COSPalette.amber)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.system(size: size.typeSize(8), weight: .bold)).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, size.length(7))
                        .padding(.trailing, size.length(8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Review what COS noticed you fix, in COS Activity → Dictation")
                    Divider()
                }
                Button {
                    dictation.closeList()
                    model.openDictationHistoryInActivity()
                } label: {
                    HStack {
                        Text("All dictations").font(COSType.body(size.typeSize(11), weight: .semibold))
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.system(size: size.typeSize(8), weight: .bold)).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, size.length(7))
                    .padding(.trailing, size.length(8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open Dictation history in COS Activity: search, copy, fix a word or delete")
                // 0.5.311 (Miles 2026-10-15): the dictation list shows dictations only; sessions have their own pills.
            case .detail(let id):
                dictationHeader("DICTATION", record: dictation.record(id))
                if let record = dictation.record(id) {
                    DictationRecordDetail(store: dictation, record: record, size: size)
                }
            case .fix(let id):
                dictationHeader("FIX A WORD", record: nil)
                if let record = dictation.record(id) {
                    DictationFixEditor(store: dictation, dictionary: model.dictionary, record: record, size: size,
                                       onOpenDictionary: { model.openDictionaryInActivity() },
                                       onReview: { dictation.closeList(); model.openDictationInActivity() })
                        .padding(.trailing, size.length(8))
                        .padding(.bottom, size.length(6))
                }
            }
        }
        .padding(.leading, size.length(10))
        .padding(.trailing, size.length(2))
        .padding(.vertical, size.length(4))
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: size.length(12), style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size.length(12), style: .continuous).stroke(COSPalette.espressoLine, lineWidth: 1))
    }

    private var dictationRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(dictation.petRecent) { record in
                if record.id != dictation.petRecent.first?.id { Divider() }
                DictationRecordRow(record: record, size: size,
                                   onOpen: { dictation.openDetail(record.id) },
                                   onCopy: { dictation.copy(record.text) },
                                   onDelete: { dictation.deleteRecord(record.id) })
            }
        }
    }

    /// A section header with a way back: to the list from one dictation, to the dictation from Fix a word.
    private func dictationHeader(_ label: String, record: DictationRecord?) -> some View {
        HStack(spacing: size.length(5)) {
            Button {
                if case .fix? = dictation.listRoute { dictation.cancelFix() } else { dictation.backToRecent() }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: size.typeSize(8), weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(size.length(2))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Back")
            .accessibilityLabel("Back")
            Circle().fill(COSPalette.espressoGold).frame(width: size.length(6), height: size.length(6))
            Text(record.map { label + " · " + DictionaryLabels.when($0.createdAt, now: Date()).uppercased() } ?? label)
                .font(COSType.mono(size.typeSize(8), weight: .bold))
                .kerning(0.5)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            // 0.5.342 Your edit, confirmed: the dictation was edited where COS typed it.
            if let edit = record?.edit { DictationEditedTag(app: edit.app, size: size) }
        }
        .padding(.top, size.length(7))
        .padding(.bottom, size.length(3))
    }
}
