import AppKit
import SwiftUI

/// The main window: one glass card that holds the whole flow, a single
/// button below it that changes with the phase, then what's installed.
struct ConvertView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var license = LicenseManager.shared
    @Environment(\.openWindow) private var openWindow

    @State private var dragging = false
    @State private var pasteMonitor: Any?

    private var state: ConversionState { model.conversion }
    private var needsDiskAccess: Bool { model.setup?.needsDiskAccess == true }
    private var noFirefox: Bool { model.setup.map { $0.installs.isEmpty } ?? false }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            AmbientBackground()

            // The column scrolls once the recent list outgrows the window, as
            // the Tauri window's page does; until then it stays centered.
            GeometryReader { geometry in
                ScrollView(.vertical) {
                    VStack(spacing: Theme.Space.lg) {
                        Spacer(minLength: Theme.Space.xl)
                        BrandLockup(subtitle: "Run Chrome extensions in Firefox.")
                        dropCard
                        cta
                        notes
                        if state.calm && !model.installed.isEmpty {
                            RecentConversions(model: model)
                        }
                        Spacer(minLength: Theme.Space.lg)
                    }
                    .frame(maxWidth: 440)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height - Theme.Space.xl * 2)
                    .padding(Theme.Space.xl)
                }
                .scrollIndicators(.automatic)
            }

            Button {
                SettingsWindowController.show()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.Colors.mute)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Settings")
            .accessibilityLabel("Settings")
            .padding(Theme.Space.md)
        }
        .frame(minWidth: 540, minHeight: 600)
        .onDrop(of: [.fileURL], isTargeted: $dragging.animation(.easeInOut(duration: 0.15))) { providers in
            guard state.canDrop, let first = providers.first else { return false }
            _ = first.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in model.drop(url) }
            }
            return true
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: state.phase)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: state.source)
        .onAppear {
            MainWindow.openAction = openWindow
            installPasteMonitor()
            model.reload()
        }
        .onDisappear(perform: removePasteMonitor)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.reload()
        }
        .sheet(isPresented: $model.paywall) {
            ActivationSheet(model: model, highlightFirefox: true) { model.paywall = false }
        }
    }

    // MARK: Card

    private var running: Bool { state.phase == .converting || state.phase == .finishing }

    private var dropCard: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous)
        let empty = state.source == nil && state.phase == .idle && !state.preparing
        let active = dragging && state.canDrop
        return cardContent
            .padding(Theme.Space.xl)
            .frame(maxWidth: .infinity)
            .frame(height: running ? 300 : 230)
            .liquidGlass(radius: Theme.Radius.xl)
            .overlay(shape.strokeBorder(active ? Theme.Colors.primary : Theme.Colors.hairlineStrong,
                                        style: StrokeStyle(lineWidth: active ? 2 : 1, dash: empty ? [6, 5] : [])))
            .overlay(shape.fill(Theme.Colors.primary.opacity(active ? 0.10 : 0)).blur(radius: 8).allowsHitTesting(false))
            .scaleEffect(active ? 1.02 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.75), value: active)
            .contentShape(shape)
            .onTapGesture { model.reselect() }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(state.canDrop ? .isButton : [])
            .accessibilityAction { model.reselect() }
    }

    @ViewBuilder
    private var cardContent: some View {
        if state.preparing {
            VStack(spacing: Theme.Space.md) {
                ProgressView().controlSize(.small)
                VStack(spacing: Theme.Space.xxs) {
                    Text("Getting Lavaduct ready")
                        .font(Theme.Font.headingSM())
                        .foregroundStyle(Theme.Colors.ink)
                    Text("Downloading the converter engine. This happens once.")
                        .tracked()
                        .font(Theme.Font.caption())
                        .foregroundStyle(Theme.Colors.mute)
                        .multilineTextAlignment(.center)
                }
            }
        } else {
            switch state.phase {
            case .idle:
                if let source = state.source {
                    VStack(spacing: Theme.Space.md) {
                        ExtensionTile(image: model.currentSourceIcon)
                        nameText(source.name)
                        if source.fromStore {
                            caption("Chrome Web Store")
                        }
                    }
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                } else {
                    VStack(spacing: Theme.Space.md) {
                        DropGlyph(active: dragging && state.canDrop)
                        Text(dragging && state.canDrop ? "Release to add" : "Drop extension here")
                            .font(Theme.Font.headingSM())
                            .foregroundStyle(Theme.Colors.ink)
                    }
                }
            case .converting, .finishing:
                convertingCard
            case .done:
                VStack(spacing: Theme.Space.md) {
                    ExtensionTile(image: state.result?.icon.flatMap(NSImage.init(data:)) ?? model.currentSourceIcon)
                    nameText(state.result?.name ?? state.source?.name ?? "")
                    StatusBadge(text: "Installed in Firefox", systemImage: "checkmark.circle.fill")
                    if state.result?.pending == true, let note = state.result?.arrivalNote {
                        caption(note).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .transition(.scale(scale: 0.92).combined(with: .opacity))
            case .failed:
                FailedCard(stage: state.stage, error: state.error, model: model)
            }
        }
    }

    /// Before the core's first report a run is unpacking, or downloading a store link.
    private var runningCopy: StageCopy {
        if state.phase == .finishing { return Copy.finishing }
        if let stage = state.stage { return Copy.stage(stage) }
        return state.source?.fromStore == true ? Copy.stage(.downloading) : Copy.unpacking
    }

    private var convertingCard: some View {
        let copy = runningCopy
        // The run can't be stopped once it's handing the add-on to Firefox.
        let cancelDisabled = state.phase == .finishing || state.stage == .installing || state.stage == .done
        return VStack(spacing: Theme.Space.sm) {
            ConversionOrbit(absorbed: Copy.absorbed(by: state.stage), icon: model.currentSourceIcon,
                            finishing: state.phase == .finishing, onComplete: { model.complete() })
            VStack(spacing: 2) {
                Text(copy.title)
                    .font(Theme.Font.headingSM())
                    .foregroundStyle(Theme.Colors.ink)
                    .id(copy.title)
                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                            removal: .move(edge: .top).combined(with: .opacity)))
                caption(copy.subtitle)
            }
            .accessibilityElement(children: .combine)
            GlassProgressBar(fraction: state.fraction, finishing: state.phase == .finishing)
                .frame(maxWidth: 260)
            Button("Cancel") { model.cancel() }
                .buttonStyle(.raycastGhost)
                .disabled(cancelDisabled)
        }
    }

    private func nameText(_ name: String) -> some View {
        Text(name)
            .font(Theme.Font.headingMD())
            .foregroundStyle(Theme.Colors.ink)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .tracked()
            .font(Theme.Font.caption())
            .foregroundStyle(Theme.Colors.mute)
            .multilineTextAlignment(.center)
    }

    // MARK: Button below the card

    @ViewBuilder
    private var cta: some View {
        switch state.phase {
        case .idle:
            if needsDiskAccess {
                // Without it neither a new conversion nor the add-ons kept reach Firefox.
                wide("Open Full Disk Access") { NSWorkspace.shared.open(Copy.fullDiskAccessURL) }
            } else if state.source == nil {
                Button("Choose extension") { model.pick() }
                    .buttonStyle(.raycastPrimary)
                    .disabled(state.preparing)
            } else if noFirefox {
                // Converting for Firefox needs Firefox on this Mac first.
                wide("Get Firefox") { NSWorkspace.shared.open(Copy.firefoxDownloadURL) }
            } else {
                wide(state.preparing ? "Getting ready…" : "Convert & Install") { model.start() }
                    .disabled(state.preparing)
                    .keyboardShortcut(.defaultAction)
            }
        case .done:
            VStack(spacing: Theme.Space.sm) {
                if let firefox = model.setup?.selected ?? model.setup?.installs.first?.path {
                    wide("Open Firefox") { model.openFirefox(firefox) }
                }
                Button("Convert another") { model.reset() }
                    .buttonStyle(.raycastGhost)
            }
        case .failed:
            VStack(spacing: Theme.Space.sm) {
                wide("Try again") { model.reset() }
                Button { report() } label: { Text("Report this issue").frame(maxWidth: .infinity) }
                    .buttonStyle(.raycastTertiary)
            }
        case .converting, .finishing:
            // While converting, Cancel lives inside the card.
            EmptyView()
        }
    }

    private func wide(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(.raycastPrimary)
    }

    @ViewBuilder
    private var notes: some View {
        if state.phase == .idle && needsDiskAccess {
            caption(Copy.diskAccessNote).fixedSize(horizontal: false, vertical: true)
        }
        if state.calm && !needsDiskAccess, let badge = license.current.freeBadge {
            Text(badge)
                .tracked()
                .font(Theme.Font.caption())
                .foregroundStyle(license.current.freeLeft == 0 ? Theme.Colors.primary : Theme.Colors.mute)
                .multilineTextAlignment(.center)
                .transition(.opacity)
        }
        if state.calm && !license.current.firefoxUnlimited,
           let due = Copy.dueRemoval(installed: model.installed,
                                     warning: model.warning.map { ($0.name, $0.daysLeft) }) {
            // The free plan's next removal, with the way to keep it.
            Button {
                model.warning = nil
                model.paywall = true
            } label: {
                Text("\(Copy.removalWarning(name: due.name, days: due.daysLeft)). Upgrade to keep it.")
                    .tracked()
                    .font(Theme.Font.caption())
                    .foregroundStyle(Theme.Colors.primary)
                    .multilineTextAlignment(.center)
            }
            .buttonStyle(.plain)
        }
    }

    private func report() {
        let name = state.source?.name ?? "Extension"
        let summary = state.error
        let version = model.setup.flatMap { setup in setup.installs.first { $0.path == setup.selected }?.version }
        Task {
            let context = await model.reportContext(firefoxVersion: version)
            NSWorkspace.shared.open(IssueReport.conversionFailure(name: name, summary: summary, context: context))
        }
    }

    // MARK: Paste anywhere

    /// A Chrome Web Store link pasted anywhere in the window converts it, as
    /// a drop does. Text fields keep their own paste.
    private func installPasteMonitor() {
        guard pasteMonitor == nil else { return }
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers == "v",
                  let window = event.window, window.identifier?.rawValue.hasPrefix("main") == true,
                  !(window.firstResponder is NSText),
                  let text = NSPasteboard.general.string(forType: .string) else { return event }
            return MainActor.assumeIsolated { model.paste(text) } ? nil : event
        }
    }

    private func removePasteMonitor() {
        if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
        pasteMonitor = nil
    }
}

/// A failed run: which step broke, what the core said, and Copy log.
private struct FailedCard: View {
    let stage: Stage?
    let error: String?
    let model: AppModel
    @State private var copied = false

    var body: some View {
        let lines = model.logLines()
        VStack(spacing: Theme.Space.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 30))
                .foregroundStyle(Theme.Colors.accentRed)
            Text(Copy.failedHeadline(stage))
                .font(Theme.Font.headingSM())
                .foregroundStyle(Theme.Colors.ink)
                .multilineTextAlignment(.center)
            Text(error ?? "Copy the log to see what went wrong")
                .tracked()
                .font(Theme.Font.caption())
                .foregroundStyle(Theme.Colors.mute)
                .multilineTextAlignment(.center)
                .lineLimit(6)
            if !lines.isEmpty {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy log", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(Theme.Font.caption())
                }
                .buttonStyle(.raycastGhost)
            }
        }
    }
}
