import AppKit
import CoreServices
import ServiceManagement
import SwiftUI

/// Whether LyricFloat may send Apple Events to Spotify, as macOS reports it.
enum SpotifyAccess: Equatable {
    case missing        // Spotify isn't installed
    case closed         // installed but not running, so macOS can't be asked yet
    case notAsked
    case granted
    case denied
    case unknown

    /// Maps `AEDeterminePermissionToAutomateTarget`'s answer for a running Spotify.
    static func from(status: OSStatus) -> SpotifyAccess {
        switch status {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied              // -1743
        case OSStatus(errAEEventWouldRequireUserConsent): return .notAsked // -1744
        case OSStatus(procNotFound): return .closed                        // -600
        default: return .unknown
        }
    }

    /// Asks macOS about Apple Events to Spotify. With `ask`, shows the consent prompt if it was
    /// never answered, and blocks until the user does, so call it off the main thread.
    static func check(ask: Bool) -> OSStatus {
        let target = NSAppleEventDescriptor(bundleIdentifier: Spotify.bundleID)
        return withExtendedLifetime(target) {
            guard let desc = target.aeDesc else { return OSStatus(procNotFound) }
            return AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
        }
    }
}

/// The first-launch welcome: six short steps (any of which can be skipped) that connect Spotify, then hand over to the floater.
@MainActor
final class OnboardingModel: ObservableObject {
    enum Step: Int, CaseIterable { case welcome, spotify, menuBar, hide, beats, done }

    @Published var step: Step = .welcome
    @Published var access: SpotifyAccess = .unknown
    @Published var asking = false
    @Published var openAtLogin = SMAppService.mainApp.status == .enabled
    let player: PlayerModel
    var onFinish: () -> Void = {}
    private var timer: Timer?

    init(player: PlayerModel) {
        self.player = player
        // Dev aid for screenshots: LYRICFLOAT_ONBOARDING_STEP=spotify|menubar|hide|beats|done opens on that step.
        let names: [String: Step] = ["welcome": .welcome, "spotify": .spotify, "menubar": .menuBar, "hide": .hide, "beats": .beats, "done": .done]
        if let s = ProcessInfo.processInfo.environment["LYRICFLOAT_ONBOARDING_STEP"].flatMap({ names[$0] }) { step = s }
    }

    /// Whether someone launching this version has used LyricFloat before (and so needs no welcome).
    static func isNeeded(_ defaults: UserDefaults = .standard) -> Bool {
        if ProcessInfo.processInfo.environment["LYRICFLOAT_ONBOARDING"] == "1" { return true }
        if defaults.bool(forKey: "onboarded") { return false }
        let earlierUser = ["visible", "size", "origin", "style", "textSize"].contains { defaults.object(forKey: $0) != nil }
        return !earlierUser
    }

    var spotifyURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Spotify.bundleID) }

    func startWatching() {
        refresh()
        timer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stopWatching() { timer?.invalidate(); timer = nil }

    func refresh() {
        openAtLogin = SMAppService.mainApp.status == .enabled
        guard !asking else { return }
        let next: SpotifyAccess
        if spotifyURL == nil { next = .missing }
        else if !Spotify.isRunning { next = .closed }
        else { next = SpotifyAccess.from(status: SpotifyAccess.check(ask: false)) }
        if next != access { withAnimation(.smooth(duration: 0.35)) { access = next } }
    }

    func go(_ s: Step) { withAnimation(.smooth(duration: 0.45)) { step = s } }
    func forward() { if let s = Step(rawValue: step.rawValue + 1) { go(s) } else { onFinish() } }
    func back() { if let s = Step(rawValue: step.rawValue - 1) { go(s) } }

    func openSpotify() {
        guard let url = spotifyURL else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
    }

    func getSpotify() { NSWorkspace.shared.open(URL(string: "https://www.spotify.com/download/mac/")!) }

    func openAutomationSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
    }

    func requestAccess() {
        asking = true
        DispatchQueue.global(qos: .userInitiated).async {
            let status = SpotifyAccess.check(ask: true)
            DispatchQueue.main.async {
                self.asking = false
                withAnimation(.smooth(duration: 0.35)) { self.access = SpotifyAccess.from(status: status) }
                NSApp.activate()
            }
        }
    }

    func setBeats(_ on: Bool) { player.beats = on; forward() }

    func setOpenAtLogin(_ on: Bool) {
        let service = SMAppService.mainApp
        do { if on { try service.register() } else { try service.unregister() } } catch {}
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        openAtLogin = service.status == .enabled
    }
}

// MARK: - Look

/// The website's colours: night ground, warm paper ink, greys. The app icon brings the only colour.
private enum Palette {
    static let ground = Color(red: 0.043, green: 0.043, blue: 0.059)
    static let ink = Color(red: 0.925, green: 0.906, blue: 0.875)
    static let soft = Color(red: 0.616, green: 0.592, blue: 0.561)
    static let dim = Color(red: 0.42, green: 0.40, blue: 0.38)
    static let ok = Color(red: 0.19, green: 0.82, blue: 0.35)
    static let buttonText = Color(red: 0.08, green: 0.07, blue: 0.09)
}

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        ZStack {
            background
            VStack(spacing: 0) {
                ZStack {
                    switch model.step {
                    case .welcome: WelcomeStep(model: model).transition(stepTransition)
                    case .spotify: SpotifyStep(model: model).transition(stepTransition)
                    case .menuBar: MenuBarStep(model: model).transition(stepTransition)
                    case .hide: HideStep(model: model).transition(stepTransition)
                    case .beats: BeatsStep(model: model).transition(stepTransition)
                    case .done: DoneStep(model: model).transition(stepTransition)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                footer
            }
        }
        .frame(width: 560, height: 540)
        .preferredColorScheme(.dark)
        .onAppear { model.startWatching() }
        .onDisappear { model.stopWatching() }
    }

    private var stepTransition: AnyTransition {
        .asymmetric(insertion: .opacity.combined(with: .offset(y: 14)),
                    removal: .opacity.combined(with: .offset(y: -10)))
    }

    private var background: some View {
        ZStack {
            Palette.ground
            RadialGradient(colors: [Palette.ink.opacity(0.07), .clear],
                           center: UnitPoint(x: 0.5, y: -0.05), startRadius: 0, endRadius: 380)
        }
        .ignoresSafeArea()
    }

    private var footer: some View {
        HStack {
            Button("Back") { model.back() }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.soft)
                .opacity(model.step == .welcome || model.step == .done ? 0 : 1)
                .disabled(model.step == .welcome || model.step == .done)
                .frame(width: 90, alignment: .leading)
            Spacer()
            HStack(spacing: 8) {
                ForEach(OnboardingModel.Step.allCases, id: \.self) { s in
                    Capsule()
                        .fill(s == model.step ? Palette.ink : Palette.ink.opacity(s.rawValue < model.step.rawValue ? 0.45 : 0.18))
                        .frame(width: s == model.step ? 18 : 6, height: 6)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Step \(model.step.rawValue + 1) of \(OnboardingModel.Step.allCases.count)")
            Spacer()
            // Skips the rest of the guide: the lyrics come up, and the guide stays in the menu.
            Button("Skip Setup") { model.onFinish() }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.soft)
                .opacity(model.step == .done ? 0 : 1)
                .disabled(model.step == .done)
                .help("Open it again any time with Welcome Guide… in the menu bar menu.")
                .frame(width: 90, alignment: .trailing)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 28)
        .padding(.bottom, 22)
        .padding(.top, 8)
    }
}

/// Large, centred title and body, used by every step.
private struct StepText: View {
    let title: String
    let message: String
    var note: String? = nil

    var body: some View {
        VStack(spacing: 10) {
            Text(title)
                .font(.system(size: 26, weight: .regular))
                .tracking(-0.4)
                .foregroundStyle(Palette.ink)
            Text(message)
                .font(.system(size: 14))
                .foregroundStyle(Palette.soft)
                .lineSpacing(3)
            if let note {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.dim)
                    .lineSpacing(2)
                    .padding(.top, 2)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 400)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The main button of a step: warm paper on the night ground, like the website's Download button.
private struct PrimaryButton: View {
    let title: String
    var busy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Text(title).opacity(busy ? 0 : 1)
                if busy { ProgressView().controlSize(.small) }
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Palette.buttonText)
            .frame(width: 240, height: 38)
            .background(Palette.ink, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .keyboardShortcut(.defaultAction)
        .disabled(busy)
    }
}

private struct SecondaryButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(Palette.soft)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
    }
}

private struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .brightness(configuration.isPressed ? -0.06 : 0)
            .animation(.smooth(duration: 0.15), value: configuration.isPressed)
    }
}

private struct AppIcon: View {
    var size: CGFloat
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.5), radius: size * 0.2, y: size * 0.1)
    }
}

// MARK: - Steps

private struct WelcomeStep: View {
    @ObservedObject var model: OnboardingModel
    @State private var shown = false

    var body: some View {
        VStack(spacing: 26) {
            AppIcon(size: 112)
                .scaleEffect(shown ? 1 : 0.86)
                .opacity(shown ? 1 : 0)
            StepText(title: "Welcome to LyricFloat",
                     message: "Synced Spotify lyrics, word by word, in a small window that floats over everything.")
            PrimaryButton(title: "Get Started") { model.forward() }
                .padding(.top, 4)
        }
        .padding(.horizontal, 40)
        .onAppear { withAnimation(.spring(duration: 0.7, bounce: 0.25).delay(0.1)) { shown = true } }
    }
}

private struct SpotifyStep: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(spacing: 26) {
            connection
            StepText(title: title, message: message, note: hint)
            VStack(spacing: 6) {
                actions
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 40)
    }

    /// LyricFloat and Spotify side by side, joined by a line that lights up once they're connected.
    private var connection: some View {
        HStack(spacing: 14) {
            AppIcon(size: 72)
            ZStack {
                Capsule().fill(Palette.ink.opacity(0.12)).frame(width: 74, height: 2)
                Capsule().fill(Palette.ok).frame(width: model.access == .granted ? 74 : 0, height: 2)
                    .frame(width: 74, alignment: .leading)
                ZStack {
                    Circle().fill(model.access == .granted ? Palette.ok : Color(white: 0.16))
                    Circle().strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
                    Image(systemName: model.access == .granted ? "checkmark" : model.access == .denied ? "xmark" : "ellipsis")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(model.access == .granted ? .black : Palette.soft)
                        .contentTransition(.symbolEffect(.replace))
                }
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)   // the title below says whether it's connected
            }
            spotifyIcon
        }
        .animation(.smooth(duration: 0.5), value: model.access)
    }

    @ViewBuilder private var spotifyIcon: some View {
        if let url = model.spotifyURL {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable().interpolation(.high)
                .frame(width: 72, height: 72)
                .opacity(model.access == .closed ? 0.55 : 1)
                .saturation(model.access == .closed ? 0.3 : 1)
        } else {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Palette.ink.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .frame(width: 62, height: 62)
                .overlay(Image(systemName: "questionmark").foregroundStyle(Palette.soft))
                .frame(width: 72, height: 72)
        }
    }

    private var title: String {
        switch model.access {
        case .granted: return "Connected to Spotify"
        case .missing: return "LyricFloat needs Spotify"
        case .denied: return "Spotify access is off"
        default: return "Connect to Spotify"
        }
    }

    private var message: String {
        switch model.access {
        case .missing: return "It works with the Spotify desktop app for Mac. Install it, then come back here."
        case .closed: return "Open the Spotify app first, so macOS can ask whether LyricFloat may see it."
        case .granted: return "LyricFloat can see what’s playing, and its play, pause and skip buttons work."
        case .denied: return "Turn on Spotify under LyricFloat in Privacy & Security › Automation, then come back."
        default: return "macOS will ask once. Click Allow, so LyricFloat can see what’s playing and where you are in the song."
        }
    }

    private var hint: String? {
        switch model.access {
        case .granted, .missing, .denied: return nil
        default: return "No Spotify login or account is involved."
        }
    }

    @ViewBuilder private var actions: some View {
        switch model.access {
        case .missing:
            PrimaryButton(title: "Get Spotify") { model.getSpotify() }
            SecondaryButton(title: "Skip for now") { model.forward() }
        case .closed:
            PrimaryButton(title: "Open Spotify") { model.openSpotify() }
            SecondaryButton(title: "Skip for now") { model.forward() }
        case .granted:
            PrimaryButton(title: "Continue") { model.forward() }
        case .denied:
            PrimaryButton(title: "Open System Settings") { model.openAutomationSettings() }
            SecondaryButton(title: "Skip for now") { model.forward() }
        default:
            PrimaryButton(title: "Allow Access", busy: model.asking) { model.requestAccess() }
            SecondaryButton(title: "Skip for now") { model.forward() }
        }
    }
}

private struct MenuBarStep: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(spacing: 24) {
            MenuBarPicture()
                .frame(width: 400, height: 150)
            StepText(title: "Find it in the menu bar",
                     message: "LyricFloat lives at the top right of your screen, not in the Dock. Click its icon to show or hide the lyrics and change how they look.")
            PrimaryButton(title: "Continue") { model.forward() }
                .padding(.top, 4)
        }
        .padding(.horizontal, 40)
    }
}

/// The top of a screen: the menu bar with LyricFloat's icon picked out and its menu open below it.
private struct MenuBarPicture: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            UnevenRoundedRectangle(topLeadingRadius: 12, topTrailingRadius: 12, style: .continuous)
                .fill(Color(white: 0.12))
            // the menu bar
            HStack(spacing: 12) {
                Image(systemName: "apple.logo").font(.system(size: 11))
                Text("Spotify").fontWeight(.semibold)
                Text("File")
                Text("Edit")
                Spacer()
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
                Image(nsImage: BubbleMark.menuBarImage())
                    .renderingMode(.template)
                    .resizable()
                    .frame(width: 15, height: 15)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .foregroundStyle(.white)
                Text("9:41")
            }
            .font(.system(size: 11))
            .foregroundStyle(Palette.ink.opacity(0.85))
            .padding(.horizontal, 12)
            .frame(height: 24)
            .background(.white.opacity(0.06))
            // its menu, under the icon
            VStack(alignment: .leading, spacing: 0) {
                MenuRow(title: "Hide Lyrics", key: "⌥⌘L")
                MenuRow(title: "Click-Through")
                Divider().overlay(.white.opacity(0.1)).padding(.vertical, 3)
                MenuRow(title: "Appearance", more: true)
                MenuRow(title: "Window", more: true)
                MenuRow(title: "Lyrics Timing", more: true)
            }
            .padding(5)
            .frame(width: 168)
            .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
            .offset(x: 224, y: 27)
        }
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 12, topTrailingRadius: 12, style: .continuous))
        .overlay(alignment: .bottom) {
            LinearGradient(colors: [.clear, Palette.ground], startPoint: .top, endPoint: .bottom).frame(height: 36)
        }
        .accessibilityElement()
        .accessibilityLabel("The menu bar at the top of the screen, with LyricFloat’s icon and its menu open")
    }

    private struct MenuRow: View {
        let title: String
        var key: String? = nil
        var more = false
        var body: some View {
            HStack {
                Text(title)
                Spacer()
                if let key { Text(key).foregroundStyle(Palette.soft) }
                if more { Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(Palette.soft) }
            }
            .font(.system(size: 11))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 8)
            .frame(height: 20)
        }
    }
}

private struct HideStep: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(spacing: 24) {
            HidePicture()
                .frame(width: 440, height: 132)
            StepText(title: "Hide it, or make it small",
                     message: "Click × on the lyrics or press ⌥⌘L to tuck them away. Press ⌥⌘L again, or use the menu bar icon, to bring them back.",
                     note: "Drag a corner to shrink it all the way down to a one-line strip.")
            PrimaryButton(title: "Continue") { model.forward() }
                .padding(.top, 4)
        }
        .padding(.horizontal, 40)
    }
}

/// The lyrics bar with its controls showing and × picked out, the shortcut beside it, and the
/// one-line strip it shrinks to.
private struct HidePicture: View {
    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 14) {
                bar
                KeyCap(text: "⌥⌘L")
            }
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: 10)).foregroundStyle(Palette.dim)
                strip
            }
        }
        .accessibilityElement()
        .accessibilityLabel("The lyrics window with its close button picked out, the ⌥⌘L shortcut, and the one-line strip it can shrink to")
    }

    private var art: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(LinearGradient(colors: [Color(red: 0.55, green: 0.2, blue: 0.45), Color(red: 0.18, green: 0.05, blue: 0.16)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    private var bar: some View {
        HStack(spacing: 10) {
            art.frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text("I will meet you again").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                Text("Meet You Again · PHILLBUCK").font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
            }
            .lineLimit(1)
            Spacer(minLength: 6)
            HStack(spacing: 9) {
                Image(systemName: "backward.fill")
                Image(systemName: "pause.fill")
                Image(systemName: "forward.fill")
            }
            .font(.system(size: 9))
            .foregroundStyle(.white.opacity(0.8))
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(.white.opacity(0.22)))
                .overlay(Circle().strokeBorder(Palette.ink.opacity(0.9), lineWidth: 1.5).padding(-4))
        }
        .padding(.leading, 9).padding(.trailing, 12)
        .frame(width: 350, height: 52)
        .background(Color(red: 0.2, green: 0.05, blue: 0.13), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
    }

    private var strip: some View {
        Text("I will meet you again")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(width: 170, height: 26, alignment: .leading)
            .background(Color(red: 0.2, green: 0.05, blue: 0.13), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
    }
}

private struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
    }
}

private struct BeatsStep: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(spacing: 26) {
            Bars()
                .frame(width: 220, height: 84)
            StepText(title: "Beat bars",
                     message: "In the intro and instrumental breaks, bars kick along with the music while you wait for the words.",
                     note: "macOS asks for System Audio Recording the first time they play. The audio is analysed on your Mac and never recorded or sent anywhere.")
            VStack(spacing: 6) {
                PrimaryButton(title: "Turn On Beat Bars") { model.setBeats(true) }
                SecondaryButton(title: "Not now") { model.setBeats(false) }
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 40)
    }
}

/// A loop of white bars, bouncing like the floater's beat visualizer.
private struct Bars: View {
    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let kick = pow(max(0, cos(t * 2 * .pi * 2.05)), 12)   // about 123 BPM
            Canvas { g, size in
                let n = 22, gap: CGFloat = 4
                let w = (size.width - gap * CGFloat(n - 1)) / CGFloat(n)
                for i in 0..<n {
                    let x = Double(i) / Double(n - 1)
                    let wave = 0.42 + 0.20 * sin(t * 2.6 + Double(i) * 0.55) + 0.10 * sin(t * 4.1 - Double(i) * 0.9)
                    let low = max(0, 1 - x * 2.2) * kick * 0.55
                    let h = max(0.18, min(1, wave + low)) * size.height
                    let r = CGRect(x: CGFloat(i) * (w + gap), y: (size.height - h) / 2, width: w, height: h)
                    g.fill(Path(roundedRect: r, cornerRadius: w / 2), with: .color(Palette.ink.opacity(0.35 + 0.6 * h / size.height)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct DoneStep: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(spacing: 22) {
            StepText(title: "You’re all set",
                     message: "Play something in Spotify and the lyrics show up right away.")
            VStack(spacing: 0) {
                Tip(symbol: "cursorarrow.click.2", text: "Right-click the lyrics for their look, size and timing.")
                Divider().overlay(Palette.ink.opacity(0.06))
                HStack(spacing: 14) {
                    Image(systemName: "power").frame(width: 22).foregroundStyle(Palette.soft).accessibilityHidden(true)
                    Text("Open at Login").foregroundStyle(Palette.ink)
                    Spacer()
                    Toggle("", isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                }
                .font(.system(size: 13))
                .padding(.horizontal, 16).padding(.vertical, 11)
            }
            .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
            .frame(width: 400)
            PrimaryButton(title: "Show Lyrics") { model.onFinish() }
                .padding(.top, 2)
        }
        .padding(.horizontal, 40)
    }
}

private struct Tip: View {
    let symbol: String
    let text: String
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(Palette.soft).accessibilityHidden(true)
            Text(text).foregroundStyle(Palette.ink.opacity(0.9))
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 16).padding(.vertical, 11)
    }
}

// MARK: - Window

/// A small, normal window with the title bar hidden; closing it counts as finishing.
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    let model: OnboardingModel
    private let onClose: () -> Void

    init(player: PlayerModel, onClose: @escaping () -> Void) {
        model = OnboardingModel(player: player)
        self.onClose = onClose
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 540),
                          styleMask: [.titled, .closable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Welcome to LyricFloat"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(red: 0.043, green: 0.043, blue: 0.059, alpha: 1)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: OnboardingView(model: model))
        window.center()
        model.onFinish = { [weak self] in self?.window.close() }
    }

    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model.stopWatching()
        UserDefaults.standard.set(true, forKey: "onboarded")
        onClose()
    }
}
