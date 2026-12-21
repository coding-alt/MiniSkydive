import AppKit
import MiniSkydiveKit
import SwiftUI

// MARK: - Google Material 3 Design Tokens (Light / Dark adaptive color roles)

enum MSDesign {
    static func adaptive(_ lightHex: UInt32, _ darkHex: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { app in
            let isDark = app.bestMatch(from: [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua]) != nil
            return isDark ? NSColor(hex: darkHex, alpha: darkAlpha) : NSColor(hex: lightHex, alpha: lightAlpha)
        })
    }

    // Material 3 baseline color roles
    static let primary = adaptive(0x6750A4, 0xD0BCFF)
    static let onPrimary = adaptive(0xFFFFFF, 0x381E72)
    static let primaryContainer = adaptive(0xEADDFF, 0x4F378B)
    static let onPrimaryContainer = adaptive(0x21005D, 0xEADDFF)
    static let secondary = adaptive(0x625B71, 0xCCC2DC)
    static let onSecondary = adaptive(0xFFFFFF, 0x332D41)
    static let secondaryContainer = adaptive(0xE8DEF8, 0x4A4458)
    static let onSecondaryContainer = adaptive(0x1D192B, 0xE8DEF8)
    static let tertiary = adaptive(0x006A6A, 0x4FD8D8)
    static let tertiaryContainer = adaptive(0x9CF0EE, 0x004F4F)
    static let surface = adaptive(0xFEF7FF, 0x141218)
    static let onSurface = adaptive(0x1D1B20, 0xE6E0E9)
    static let onSurfaceVariant = adaptive(0x49454F, 0xCAC4D0)
    static let surfaceContainerLowest = adaptive(0xFFFFFF, 0x0F0D13)
    static let surfaceContainerLow = adaptive(0xF7F2FA, 0x1D1B20)
    static let surfaceContainer = adaptive(0xF3EDF7, 0x211F26)
    static let surfaceContainerHigh = adaptive(0xECE6F0, 0x2B2930)
    static let surfaceContainerHighest = adaptive(0xE6E0E9, 0x36343B)
    static let outline = adaptive(0x79747E, 0x938F99)
    static let outlineVariant = adaptive(0xCAC4D0, 0x49454F)
    static let error = adaptive(0xB3261E, 0xF2B8B5)
    static let onError = adaptive(0xFFFFFF, 0x601410)
    static let errorContainer = adaptive(0xF9DEDC, 0x8C1D18)
    static let onErrorContainer = adaptive(0x410E0B, 0xF9DEDC)

    // Semantic aliases kept for compatibility across views
    static let indigo = primary
    static let indigoHi = adaptive(0x7F67BE, 0xEADDFF)
    static let sky = adaptive(0x0061A4, 0x9ECAFF)
    static let emerald = adaptive(0x146C2E, 0x6DD58C)
    static let amber = adaptive(0x7D5700, 0xF8BD48)
    static let rose = error
    static let purple = adaptive(0x7D5260, 0xEFB8C8)

    // Material 3 shape scale
    static let cornerExtraSmall: CGFloat = 4
    static let cornerSmall: CGFloat = 8
    static let cornerMedium: CGFloat = 12
    static let cornerLarge: CGFloat = 16
    static let cornerExtraLarge: CGFloat = 28

    // Material 3 motion
    static let motionStandard = Animation.spring(response: 0.32, dampingFraction: 0.80)
    static let motionEmphasized = Animation.spring(response: 0.42, dampingFraction: 0.78)
}

/// Material 3 switch: compact 40×24 track with state-layer thumb.
struct IndigoSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.label
            Spacer(minLength: 8)
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? MSDesign.primary : MSDesign.surfaceContainerHighest)
                    .overlay(
                        Capsule().stroke(
                            configuration.isOn ? Color.clear : MSDesign.outline,
                            lineWidth: 1.5
                        )
                    )
                    .frame(width: 40, height: 24)
                Group {
                    if configuration.isOn {
                        Circle()
                            .fill(MSDesign.onPrimary)
                            .frame(width: 17, height: 17)
                            .padding(.horizontal, 3.5)
                    } else {
                        Circle()
                            .fill(MSDesign.outline)
                            .frame(width: 13, height: 13)
                            .padding(.horizontal, 5.5)
                    }
                }
                .animation(MSDesign.motionStandard, value: configuration.isOn)
            }
            .contentShape(Capsule())
            .onTapGesture { configuration.isOn.toggle() }
        }
    }
}

/// Material 3 filled button.
struct MSPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(MSDesign.onPrimary)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(
                Capsule(style: .continuous)
                    .fill(MSDesign.primary.opacity(isEnabled ? 1.0 : 0.38))
                    .overlay(
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(configuration.isPressed ? 0.16 : 0.0))
                    )
            )
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Material 3 tonal / outlined secondary button.
struct MSSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(MSDesign.onSecondaryContainer)
            .padding(.horizontal, 14)
            .padding(.vertical, 7.5)
            .background(
                Capsule(style: .continuous)
                    .fill(MSDesign.secondaryContainer.opacity(isEnabled ? 1.0 : 0.45))
                    .overlay(
                        Capsule(style: .continuous)
                            .fill(MSDesign.onSecondaryContainer.opacity(configuration.isPressed ? 0.12 : 0.0))
                    )
            )
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Material 3 text button.
struct MSTextButtonStyle: ButtonStyle {
    var color: Color = MSDesign.primary

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(color.opacity(configuration.isPressed ? 0.12 : 0.0))
            )
            .contentShape(Capsule())
    }
}

/// Rounded Material 3 elevated surface used by companion cards and drawers.
struct MSSurfaceCardModifier: ViewModifier {
    var radius: CGFloat = MSDesign.cornerExtraLarge
    var stroke: Color = MSDesign.outlineVariant.opacity(0.7)
    var fillOpacity: Double = 1.0

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(MSDesign.surfaceContainerHigh.opacity(0.38 * fillOpacity))
                    )
                    .shadow(color: Color.black.opacity(0.16), radius: 12, y: 5)
                    .shadow(color: Color.black.opacity(0.06), radius: 2, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(stroke, lineWidth: 1)
            )
    }
}

extension View {
    func msSurfaceCard(
        radius: CGFloat = MSDesign.cornerExtraLarge,
        stroke: Color = MSDesign.outlineVariant.opacity(0.7),
        fillOpacity: Double = 1.0
    ) -> some View {
        modifier(MSSurfaceCardModifier(radius: radius, stroke: stroke, fillOpacity: fillOpacity))
    }
}

// MARK: - MiniSkydive Floating Companion Bar (Material 3 tone-1 surface capsule)

struct FloatingCompanionView: View {
    @ObservedObject var vm: MiniSkydiveViewModel
    var openSettings: () -> Void
    var openHistory: () -> Void
    var onHeightChange: (CGFloat) -> Void

    @FocusState private var inputFocused: Bool
    @State private var drawer: DrawerKind = .none
    @State private var copiedBubbleID: UUID?

    enum DrawerKind { case none, ink, api, activity }

    private let barWidth: CGFloat = 560

    private var inkNames: [String: String] {
        [
            "coral": "珊瑚红", "amber": "琥珀黄", "sky": "天空蓝", "mint": "薄荷绿",
            "violet": "紫罗兰", "white": "纯白", "ink": "墨黑",
        ]
    }

    var body: some View {
        VStack(alignment: .center, spacing: 10) {
            if let note = vm.connectionNote, vm.connection != .connected {
                connectionStrip(note)
            }

            if let notice = vm.errorNotice {
                errorBanner(notice)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            if let note = vm.activityNote, !note.isEmpty {
                activityNoteChip(note)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            if let b = vm.bubble, !b.usesScreenCaption {
                liveResponseCard(b)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            switch drawer {
            case .none:
                EmptyView()
            case .ink:
                inkDrawerCard
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            case .api:
                apiDrawerCard
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            case .activity:
                activityDrawerCard
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            if let transcript = vm.voiceTranscript, !transcript.text.isEmpty {
                voiceTranscriptStrip(transcript)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            mainFloatingBar
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .frame(width: barWidth + 36)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { onHeightChange(geo.size.height) }
                    .onChange(of: geo.size.height) { _, h in onHeightChange(h) }
            }
        )
        .animation(MSDesign.motionEmphasized, value: drawer)
        .animation(MSDesign.motionEmphasized, value: vm.bubble?.id)
        .animation(MSDesign.motionEmphasized, value: vm.voiceTranscript?.text)
        .animation(MSDesign.motionEmphasized, value: vm.errorNotice?.id)
    }

    // MARK: - Phase Badge Info (localized Chinese labels)

    private var phaseDisplay: (label: String, color: Color, busy: Bool) {
        switch vm.connection {
        case .offline: return ("离线", MSDesign.onSurfaceVariant, false)
        case .connecting: return ("连接中", MSDesign.amber, false)
        case .unreachable: return ("重连中", MSDesign.rose, false)
        case .connected:
            if vm.isSpeaking {
                return ("正在聆听", MSDesign.tertiary, false)
            }
            let busy = vm.activeTask != nil || vm.phase == .working
            let word = vm.phaseLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !vm.liveEnabled && !busy {
                return ("已暂停", MSDesign.amber, false)
            }
            let lower = word.lowercased()
            if lower.contains("规划") || lower.contains("plan") || lower.contains("think") {
                return ("正在思考", MSDesign.primary, true)
            }
            if lower.contains("搜索") || lower.contains("search") || lower.contains("recall") {
                return ("正在查找", MSDesign.sky, true)
            }
            if lower.contains("工具") || lower.contains("tool") || lower.contains("bash") {
                return ("正在处理", MSDesign.amber, true)
            }
            if lower.contains("动作") || lower.contains("action") || busy {
                return ("正在操作", MSDesign.sky, true)
            }
            return vm.liveEnabled
                ? ("聆听中", MSDesign.emerald, false)
                : ("已暂停", MSDesign.amber, false)
        }
    }

    // MARK: - Main Slim 52pt Floating Bar

    private var mainFloatingBar: some View {
        let info = phaseDisplay
        let hasText = !vm.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return HStack(spacing: 10) {
            // Left: Live Voice & Vision toggle pill with animated waveform
            Button {
                if vm.liveEnabled {
                    if vm.activeTask != nil || vm.phase == .working {
                        vm.stopCurrentTask()
                    }
                    vm.setLive(false)
                } else {
                    vm.setLive(true)
                }
            } label: {
                HStack(spacing: 7) {
                    ZStack {
                        Circle()
                            .fill(vm.liveEnabled ? info.color.opacity(0.16) : MSDesign.surfaceContainerHighest)
                            .frame(width: 32, height: 32)
                        if vm.liveEnabled {
                            BarWaveform(speaking: vm.isSpeaking, level: Double(vm.micLevel), color: info.color)
                        } else {
                            Image(systemName: "mic.slash.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(MSDesign.onSurfaceVariant)
                        }
                    }
                    Text(info.label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(vm.liveEnabled ? info.color : MSDesign.onSurfaceVariant)
                        .lineLimit(1)
                        .frame(maxWidth: 116, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.trailing, 4)
                }
                .padding(.leading, 4)
                .padding(.trailing, 8)
                .frame(height: 36)
                .background(
                    Capsule(style: .continuous)
                        .fill(vm.liveEnabled ? info.color.opacity(0.12) : MSDesign.surfaceContainerHighest.opacity(0.8))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(vm.liveEnabled ? info.color.opacity(0.55) : MSDesign.outlineVariant, lineWidth: 1)
                )
                .clipShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .help(vm.liveEnabled ? "点击暂停语音监听（⌃Space）" : "点击开启语音监听（⌃Space）")

            // Center: Direct inline prompt input
            TextField(info.busy ? "问 MiniSkydive…" : "问 MiniSkydive，或直接说话…", text: $vm.draftText)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5, weight: .regular))
                .foregroundStyle(MSDesign.onSurface)
                .focused($inputFocused)
                .onSubmit {
                    if hasText { vm.submitDraft() }
                }

            // Primary action: Stop (when running) OR Send (when text entered)
            if info.busy && !hasText {
                Button { vm.stopCurrentTask() } label: {
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 1.5).fill(MSDesign.onError).frame(width: 7, height: 7)
                        Text("停止").font(.system(size: 12, weight: .semibold)).foregroundStyle(MSDesign.onError)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(Capsule(style: .continuous).fill(MSDesign.errorContainer.opacity(0.9)))
                }
                .buttonStyle(.plain)
                .help("停止当前操作（Esc）")
            } else if hasText {
                Button { vm.submitDraft() } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(MSDesign.onPrimary)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(MSDesign.primary))
                }
                .buttonStyle(.plain)
                .help("发送（Enter）")
            }

            // Subtle divider
            Rectangle()
                .fill(MSDesign.outlineVariant.opacity(0.7))
                .frame(width: 1, height: 22)

            // Right: Compact drawer toggles
            HStack(spacing: 2) {
                barIconButton(
                    "paintbrush.pointed.fill",
                    active: drawer == .ink || vm.overlay.model.drawModeActive || vm.overlay.model.hasActiveInk,
                    help: "屏幕绘画与字幕（⌥D）"
                ) {
                    drawer = (drawer == .ink) ? .none : .ink
                }
                barIconButton("key.horizontal.fill", active: drawer == .api, help: "模型与密钥设置") {
                    drawer = (drawer == .api) ? .none : .api
                    if drawer == .api {
                        vm.refreshSavedSettings()
                    }
                }
                barIconButton("list.bullet.rectangle", active: drawer == .activity, help: "当前与最近任务") {
                    drawer = (drawer == .activity) ? .none : .activity
                }
                barIconButton("gearshape.fill", active: false, help: "设置", action: openSettings)
            }
        }
        .padding(.horizontal, 10)
        .frame(width: barWidth, height: 52)
        .background(
            Capsule(style: .continuous)
                .fill(.regularMaterial)
                .overlay(
                    Capsule(style: .continuous)
                        .fill(MSDesign.surfaceContainerHigh.opacity(0.42))
                )
                .shadow(color: Color.black.opacity(0.18), radius: 12, y: 5)
                .shadow(color: Color.black.opacity(0.06), radius: 2, y: 1)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    (vm.isSpeaking || inputFocused) ? MSDesign.primary : MSDesign.outlineVariant.opacity(0.85),
                    lineWidth: (vm.isSpeaking || inputFocused) ? 1.8 : 1
                )
        )
    }

    private func barIconButton(_ icon: String, active: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(active ? MSDesign.primary : MSDesign.onSurfaceVariant)
                .frame(width: 32, height: 32)
                .background(
                    Circle().fill(active ? MSDesign.primaryContainer.opacity(0.85) : Color.clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - Connection Alert

    private func connectionStrip(_ note: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.exclamationmark")
                .foregroundStyle(MSDesign.amber)
            Text(note)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(MSDesign.onSurface)
                .lineLimit(2)
            Spacer()
            Button("重新连接") {
                vm.bootAndConnect()
            }
            .buttonStyle(MSSecondaryButtonStyle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: barWidth)
        .msSurfaceCard(radius: MSDesign.cornerLarge, stroke: MSDesign.amber.opacity(0.6))
    }

    // MARK: - Error notice / live transcript / answer card

    /// Dismissible error banner. Sits alongside the answer card and never replaces it.
    private func errorBanner(_ notice: ErrorNotice) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(MSDesign.error)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text("【\(notice.title)】")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(MSDesign.error)
                Text(notice.message)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(MSDesign.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            if notice.needsSystemSettings {
                Button("打开系统设置") { vm.openSystemSettingsForError() }
                    .buttonStyle(MSTextButtonStyle(color: MSDesign.primary))
            }
            Button { vm.dismissErrorNotice() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(MSDesign.onErrorContainer)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(MSDesign.error.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .help("关闭提示")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: barWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MSDesign.cornerLarge, style: .continuous)
                .fill(MSDesign.errorContainer.opacity(0.92))
        )
        .overlay(
            RoundedRectangle(cornerRadius: MSDesign.cornerLarge, style: .continuous)
                .strokeBorder(MSDesign.error.opacity(0.45), lineWidth: 1)
        )
    }

    /// Compact live-speech strip shown just above the bar while the user is talking.
    private func voiceTranscriptStrip(_ b: LiveBubble) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "waveform")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(MSDesign.tertiary)
            Text(b.text)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(MSDesign.onSurface)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            if !b.isFinal {
                Text("聆听中…")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(MSDesign.onSurfaceVariant)
            }
            Button { vm.clearVoiceTranscript() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(MSDesign.onSurfaceVariant)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(MSDesign.surfaceContainerHighest.opacity(0.75)))
            }
            .buttonStyle(.plain)
            .help("关闭语音文字")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(width: barWidth, alignment: .leading)
        .background(
            Capsule(style: .continuous)
                .fill(MSDesign.surfaceContainerHigh.opacity(0.92))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(MSDesign.tertiary.opacity(0.35), lineWidth: 1)
        )
    }

    /// Compact transient operation status shown above the bar (never overwrites the answer card).
    private func activityNoteChip(_ note: String) -> some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.62)
                .frame(width: 12, height: 12)
            Text(note)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(MSDesign.onSurfaceVariant)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(width: barWidth, alignment: .leading)
        .background(
            Capsule(style: .continuous)
                .fill(MSDesign.surfaceContainerHigh.opacity(0.92))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(MSDesign.outlineVariant.opacity(0.7), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func replyBody(_ b: LiveBubble) -> some View {
        if b.isTranscript {
            Text(b.text)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(MSDesign.onSurfaceVariant)
                .lineSpacing(4.5)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        } else {
            ReplyContentView(text: b.text)
        }
    }

    /// Readable, persistent answer card (Material 3 elevated surface).
    /// Uses normal body typography (not the giant subtitle platter), supports long text
    /// with an internal scroll area, copy, and an explicit close button.
    private func liveResponseCard(_ b: LiveBubble) -> some View {
        let accent = b.isTranscript ? MSDesign.tertiary : MSDesign.primary
        let blockCount = b.isTranscript ? 0 : ReplyFormatter.parse(b.text).count
        let isLong = b.isTranscript
            ? (b.text.count > 260)
            : (b.text.count > 320 || blockCount > 8)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: b.isTranscript ? "waveform" : "sparkles")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(accent)
                Text(b.isTranscript ? "实时语音" : "MiniSkydive")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(accent)
                if b.isTranscript && !b.isFinal {
                    Text("聆听中…")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(MSDesign.onSurfaceVariant)
                }
                Spacer()
                if !b.isTranscript, !b.text.isEmpty {
                    if !vm.answerHistory.isEmpty {
                        Button { vm.showPreviousAnswer() } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "chevron.backward")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("上一条")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .foregroundStyle(MSDesign.onSurfaceVariant)
                            .padding(.horizontal, 8)
                            .frame(minWidth: 24, minHeight: 24)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(MSDesign.surfaceContainerHighest.opacity(0.75))
                            )
                        }
                        .buttonStyle(.plain)
                        .help("查看上一条回答（保留当前回答）")
                    }
                    let copied = copiedBubbleID == b.id
                    Button {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(b.text, forType: .string)
                        withAnimation(.easeInOut(duration: 0.15)) {
                            copiedBubbleID = b.id
                        }
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_600_000_000)
                            if copiedBubbleID == b.id {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    copiedBubbleID = nil
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10, weight: .semibold))
                            if copied {
                                Text("已复制")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .lineLimit(1)
                            }
                        }
                        .foregroundStyle(copied ? MSDesign.emerald : MSDesign.onSurfaceVariant)
                        .padding(.horizontal, copied ? 8 : 0)
                        .frame(minWidth: 24, minHeight: 24)
                        .background(
                            Capsule(style: .continuous)
                                .fill(copied ? MSDesign.emerald.opacity(0.16) : MSDesign.surfaceContainerHighest.opacity(0.75))
                        )
                    }
                    .buttonStyle(.plain)
                    .help(copied ? "已复制" : "复制内容")
                    .accessibilityLabel(copied ? "已复制" : "复制内容")
                }
                Button { vm.dismissBubble() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(MSDesign.onSurfaceVariant)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(MSDesign.surfaceContainerHighest.opacity(0.75)))
                }
                .buttonStyle(.plain)
                .help("关闭")
            }

            if isLong {
                ScrollView(.vertical) {
                    replyBody(b)
                        .padding(.trailing, 4)
                }
                .frame(maxHeight: 320)
            } else {
                replyBody(b)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(width: barWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            RoundedRectangle(cornerRadius: MSDesign.cornerExtraLarge, style: .continuous)
                .fill(MSDesign.surfaceContainerLow)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MSDesign.cornerExtraLarge, style: .continuous)
                .strokeBorder(accent.opacity(0.30), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 14, y: 6)
        .shadow(color: Color.black.opacity(0.05), radius: 2, y: 1)
    }

    // MARK: - Screen Ink & Captions Drawer

    private var inkDrawerCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Toggle("屏幕绘画（⌥D）", isOn: Binding(
                    get: { vm.overlay.model.drawModeActive },
                    set: { vm.overlay.setDrawMode($0) }
                ))
                .frame(width: 186)
                Spacer(minLength: 0)
                Picker("工具", selection: Binding(
                    get: { vm.overlay.model.inkTool },
                    set: { vm.overlay.setDrawMode(vm.overlay.model.drawModeActive, tool: $0) }
                )) {
                    Text("画笔").tag(InkToolKind.pen)
                    Text("记号笔").tag(InkToolKind.marker)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 124)
                HStack(spacing: 2) {
                    ForEach(InkPalette.names, id: \.self) { name in
                        inkSwatch(name)
                    }
                }
            }
            Divider().overlay(MSDesign.outlineVariant.opacity(0.6))
            HStack(spacing: 10) {
                Spacer()
                Button { vm.overlay.clearInk() } label: {
                    Label("清除涂鸦", systemImage: "eraser")
                }
                .buttonStyle(MSSecondaryButtonStyle())
                .help("清除涂鸦和字幕（Esc）")
            }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(MSDesign.onSurface)
        .toggleStyle(IndigoSwitchStyle())
        .padding(14)
        .frame(width: barWidth)
        .msSurfaceCard(radius: MSDesign.cornerExtraLarge, stroke: MSDesign.outlineVariant.opacity(0.8))
    }

    private func inkSwatch(_ name: String) -> some View {
        let selected = vm.overlay.model.inkColor == name
        return Button {
            vm.overlay.setDrawMode(vm.overlay.model.drawModeActive, color: name)
        } label: {
            Circle()
                .fill(InkPalette.swiftUIColor(name))
                .overlay(Circle().stroke(MSDesign.outline.opacity(0.5), lineWidth: 1))
                .frame(width: 18, height: 18)
                .padding(3)
                .overlay(
                    Circle().stroke(selected ? MSDesign.primary : Color.clear, lineWidth: 2)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(inkNames[name] ?? name)
    }

    // MARK: - API & Model Quick Drawer

    private var apiDrawerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("模型设置")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(MSDesign.primary)
                Spacer()
                if let banner = vm.configBanner {
                    Text(banner)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(banner.hasPrefix("已保存") ? MSDesign.emerald : MSDesign.rose)
                }
                Button { drawer = .none } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(MSDesign.onSurfaceVariant)
                }
                .buttonStyle(.plain)
                .padding(.leading, 4)
            }

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    Text("接口地址").font(.system(size: 11, weight: .medium)).foregroundStyle(MSDesign.onSurfaceVariant)
                    TextField("https://api.example.com/v1", text: $vm.llmBaseURL)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                }
                GridRow {
                    Text("模型名称").font(.system(size: 11, weight: .medium)).foregroundStyle(MSDesign.onSurfaceVariant)
                    TextField("your-vision-model", text: $vm.llmModel)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                }
                GridRow {
                    Text("API 密钥").font(.system(size: 11, weight: .medium)).foregroundStyle(MSDesign.onSurfaceVariant)
                    HStack(spacing: 6) {
                        SecureField(vm.hasSavedLLMToken ? "已保存（粘贴可替换）" : "sk-...", text: $vm.llmTokenInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                        if vm.hasSavedLLMToken {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(MSDesign.emerald)
                            Button("删除密钥") { vm.applyConfig(clearLLMToken: true) }
                                .font(.system(size: 11))
                                .foregroundStyle(MSDesign.onSurfaceVariant)
                                .buttonStyle(.plain)
                        }
                    }
                }
            }

            Divider().overlay(MSDesign.outlineVariant.opacity(0.6))

            HStack {
                Text("语音识别")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(MSDesign.onSurfaceVariant)
                Spacer()
                Picker("", selection: $vm.asrMode) {
                    Text("系统自带").tag("apple")
                    Text("在线服务").tag("http")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 196)
            }

            if vm.asrMode == "apple" {
                MSHintBanner(
                    text: "使用 Mac 自带识别，无需密钥",
                    icon: "waveform.circle.fill",
                    tint: MSDesign.emerald,
                    compact: true
                )
            } else {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                    GridRow {
                        Text("服务商").font(.system(size: 11, weight: .medium)).foregroundStyle(MSDesign.onSurfaceVariant)
                        Picker("", selection: Binding(
                            get: { vm.asrVendor },
                            set: { vm.selectASRVendor($0) }
                        )) {
                            ForEach(ASRVendorCatalog.all) { p in
                                Text(p.name).tag(p.id)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                    }
                    GridRow {
                        Text("接口地址").font(.system(size: 11, weight: .medium)).foregroundStyle(MSDesign.onSurfaceVariant)
                        TextField("https://api.example.com/v1/audio/transcriptions", text: $vm.asrEndpoint)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                            .disabled(!vm.asrPresetIsCustom)
                    }
                    GridRow {
                        Text("模型名称").font(.system(size: 11, weight: .medium)).foregroundStyle(MSDesign.onSurfaceVariant)
                        if vm.asrAvailableModels.isEmpty {
                            TextField("自动加载", text: $vm.asrModel)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5, design: .monospaced))
                                .disabled(!vm.asrPresetIsCustom)
                        } else {
                            Picker("", selection: $vm.asrModel) {
                                if !vm.asrModel.isEmpty && !vm.asrAvailableModels.contains(vm.asrModel) {
                                    Text(vm.asrModel).tag(vm.asrModel)
                                }
                                ForEach(vm.asrAvailableModels, id: \.self) { m in
                                    Text(m).tag(m)
                                }
                            }
                            .labelsHidden()
                            .controlSize(.small)
                        }
                    }
                    GridRow {
                        Text("API 密钥").font(.system(size: 11, weight: .medium)).foregroundStyle(MSDesign.onSurfaceVariant)
                        HStack(spacing: 6) {
                            SecureField(vm.hasSavedASRToken ? "已保存（粘贴可替换）" : "sk-...", text: $vm.asrTokenInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5, design: .monospaced))
                            if vm.hasSavedASRToken {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(MSDesign.emerald)
                                Button("删除密钥") { vm.applyConfig(clearASRToken: true) }
                                    .font(.system(size: 11))
                                    .foregroundStyle(MSDesign.onSurfaceVariant)
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                }
                HStack(spacing: 6) {
                    if vm.asrModelLoading {
                        ProgressView().controlSize(.mini)
                    }
                    if let status = vm.asrModelStatus {
                        Text(status)
                            .font(.system(size: 10.5))
                            .foregroundStyle(MSDesign.onSurfaceVariant)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    Button("重新加载模型") { vm.scheduleASRModelLoad(debounceMs: 0) }
                        .font(.system(size: 10.5))
                        .foregroundStyle(MSDesign.primary)
                        .buttonStyle(.plain)
                        .disabled(vm.asrModelLoading)
                }
                MSHintBanner(
                    text: vm.asrPresetIsCustom ? "填写接口地址和 API 密钥后会自动加载模型。语音会发送到该服务进行转写。" : "已自动填入地址和推荐模型，填写 API 密钥后自动加载可选模型。",
                    compact: true
                )
            }

            Divider().overlay(MSDesign.outlineVariant.opacity(0.6))

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("语音播报")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(MSDesign.onSurface)
                    Text("朗读助手的文字回复")
                        .font(.system(size: 10.5))
                        .foregroundStyle(MSDesign.onSurfaceVariant)
                }
                Spacer()
                if vm.ttsEnabled {
                    MSTTSButton(speaking: vm.ttsSpeaking) {
                        if vm.ttsSpeaking { vm.stopTTS() } else { vm.previewTTS() }
                    }
                }
                Toggle("", isOn: $vm.ttsEnabled)
                    .labelsHidden()
                    .toggleStyle(IndigoSwitchStyle())
            }

            if vm.ttsEnabled {
                HStack {
                    Text("播报引擎")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MSDesign.onSurfaceVariant)
                    Spacer()
                    Picker("", selection: $vm.ttsProvider) {
                        Text("Edge-TTS").tag("edge")
                        Text("系统语音").tag("system")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 196)
                }
                if vm.ttsProvider == "edge" {
                    HStack {
                        Text("中文音色")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(MSDesign.onSurfaceVariant)
                        Spacer()
                        Picker("", selection: $vm.ttsEdgeVoice) {
                            ForEach(SpeechAnnouncer.edgeVoices) { v in
                                Text(v.name).tag(v.id)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 196)
                    }
                    MSHintBanner(
                        text: "默认使用 Edge-TTS 在线合成；网络或服务失败时自动回退到系统语音。",
                        icon: "speaker.wave.2.fill",
                        tint: MSDesign.sky,
                        compact: true
                    )
                } else {
                    MSHintBanner(
                        text: "使用 macOS 自带语音（say）本机朗读，无需联网。",
                        icon: "speaker.wave.2.fill",
                        tint: MSDesign.emerald,
                        compact: true
                    )
                }
            }

            HStack {
                Button("更多设置…") { drawer = .none; openSettings() }
                    .buttonStyle(MSTextButtonStyle(color: MSDesign.primary))
                Spacer()
                Button(vm.isSavingConfig ? "正在保存…" : "保存") {
                    vm.applyConfig()
                }
                .buttonStyle(MSPrimaryButtonStyle())
                .disabled(vm.isSavingConfig)
            }
        }
        .padding(14)
        .frame(width: barWidth)
        .msSurfaceCard(radius: MSDesign.cornerExtraLarge, stroke: MSDesign.outlineVariant.opacity(0.8))
        .task(id: vm.asrModelLoadTrigger) {
            vm.scheduleASRModelLoad()
        }
    }

    // MARK: - Activity & Recent Runs Drawer

    private var activityDrawerCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(vm.activeTask != nil ? "当前任务" : "最近运行")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(MSDesign.primary)
                Spacer()
                Button("全部记录") { drawer = .none; openHistory() }
                    .buttonStyle(MSTextButtonStyle(color: MSDesign.primary))
                Button { drawer = .none } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(MSDesign.onSurfaceVariant)
                }
                .buttonStyle(.plain)
                .padding(.leading, 2)
            }

            if let active = vm.activeTask {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.mini)
                        Text(active.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(MSDesign.onSurface)
                            .lineLimit(1)
                        Spacer()
                        Button("停止") { vm.stopCurrentTask() }
                            .buttonStyle(MSTextButtonStyle(color: MSDesign.rose))
                    }
                    ForEach(Array(active.notes.suffix(4).enumerated()), id: \.offset) { _, note in
                        HStack(spacing: 6) {
                            Circle().fill(MSDesign.tertiary).frame(width: 5, height: 5)
                            Text(note)
                                .font(.system(size: 11.5))
                                .foregroundStyle(MSDesign.onSurfaceVariant)
                                .lineLimit(1)
                        }
                    }
                }
            } else if vm.tasks.isEmpty {
                MSHintBanner(
                    text: "还没有记录，在下方说话或输入试试。",
                    icon: "clock.arrow.circlepath",
                    compact: true
                )
            } else {
                ForEach(vm.tasks.prefix(4)) { t in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(t.isActive ? MSDesign.tertiary : (t.state == "done" ? MSDesign.emerald : MSDesign.rose))
                            .frame(width: 6, height: 6)
                        Text(t.title)
                            .font(.system(size: 12))
                            .foregroundStyle(MSDesign.onSurface)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button {
                            vm.rerunTask(t)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10))
                                .foregroundStyle(MSDesign.onSurfaceVariant)
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                        .help("再次运行")
                        Text(relativeAge(t.updatedAt))
                            .font(.system(size: 10.5))
                            .foregroundStyle(MSDesign.onSurfaceVariant)
                    }
                }
            }

            MSHintBanner(
                text: "⌃Space 语音 · ⌥Space 显示/隐藏 · 连按 Esc 暂停",
                icon: "keyboard",
                tint: MSDesign.onSurfaceVariant,
                compact: true
            )
            .padding(.top, 2)
        }
        .padding(14)
        .frame(width: barWidth)
        .msSurfaceCard(radius: MSDesign.cornerExtraLarge, stroke: MSDesign.outlineVariant.opacity(0.8))
    }

    private func relativeAge(_ date: Date) -> String {
        let s = Date().timeIntervalSince(date)
        if s < 60 { return "刚刚" }
        if s < 3600 { return "\(max(1, Int(s / 60))) 分钟前" }
        if s < 86400 { return "\(Int(s / 3600)) 小时前" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return f.string(from: date)
    }
}

/// Compact 4-bar animated sine-wave + mic-boosted waveform inside the MiniSkydive Floating Bar.
private struct BarWaveform: View {
    let speaking: Bool
    let level: Double
    let color: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.08)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.2) {
                ForEach(0..<4, id: \.self) { i in
                    let w: [Double] = [0.55, 1.0, 0.82, 0.50]
                    let wave = 0.28 + 0.24 * abs(sin(t * (speaking ? 10.0 : 3.2) + Double(i) * 1.1))
                    let boost = min(1.0, level * 1.7 + (speaking ? 0.42 : 0.0))
                    let h = max(4, min(16, (wave + boost * 0.72) * w[i] * 16))
                    Capsule().fill(color).frame(width: 2.4, height: h)
                }
            }
        }
    }
}
