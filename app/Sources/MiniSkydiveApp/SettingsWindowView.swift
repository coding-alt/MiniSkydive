import MiniSkydiveKit
import SwiftUI

struct SettingsWindowView: View {
    @ObservedObject var vm: MiniSkydiveViewModel

    enum SectionTab: String, CaseIterable, Identifiable {
        case api = "模型设置"
        case general = "通用"
        case permissions = "权限"
        case shortcuts = "快捷键"

        var id: String { rawValue }
        var icon: (String, Color) {
            switch self {
            case .api: return ("key.horizontal.fill", MSDesign.primary)
            case .general: return ("gearshape.fill", MSDesign.secondary)
            case .permissions: return ("lock.shield.fill", MSDesign.emerald)
            case .shortcuts: return ("command", MSDesign.tertiary)
            }
        }
        var subtitle: String {
            switch self {
            case .api: return "视觉与语音"
            case .general: return "基础偏好"
            case .permissions: return "系统授权"
            case .shortcuts: return "常用操作"
            }
        }
    }

    @State private var selectedTab: SectionTab = .api
    @State private var hoveredTab: SectionTab?

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(MSDesign.outlineVariant.opacity(0.45))
                .frame(width: 1)
            Group {
                switch selectedTab {
                case .api: apiTab
                case .general: generalTab
                case .permissions: permissionsTab
                case .shortcuts: shortcutsTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .formStyle(.grouped)
            .toggleStyle(IndigoSwitchStyle())
            .scrollContentBackground(.hidden)
            .background(MSDesign.surface)
        }
        .tint(MSDesign.primary)
        .frame(width: 720, height: 540)
        .onAppear {
            vm.refreshPermissions()
            vm.refreshSavedSettings()
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("设置")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(MSDesign.onSurfaceVariant)
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 12)

            VStack(spacing: 8) {
                ForEach(SectionTab.allCases) { tab in
                    sidebarRow(tab)
                }
            }
            .padding(.horizontal, 12)

            Spacer(minLength: 0)
        }
        .frame(width: 208)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(MSDesign.surfaceContainerLow)
    }

    private func sidebarRow(_ tab: SectionTab) -> some View {
        let selected = selectedTab == tab
        let hovered = hoveredTab == tab
        return Button {
            selectedTab = tab
        } label: {
            HStack(spacing: 12) {
                Image(systemName: tab.icon.0)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(tab.icon.1)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text(tab.rawValue)
                        .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? MSDesign.primary : MSDesign.onSurface)
                    Text(tab.subtitle)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(MSDesign.onSurfaceVariant.opacity(selected ? 0.95 : 0.78))
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        selected
                            ? MSDesign.primaryContainer.opacity(0.62)
                            : (hovered ? MSDesign.surfaceContainerHigh.opacity(0.75) : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .animation(.easeOut(duration: 0.15), value: selected)
            .animation(.easeOut(duration: 0.12), value: hovered)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                hoveredTab = tab
            } else if hoveredTab == tab {
                hoveredTab = nil
            }
        }
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    // MARK: - API & Model

    private var apiTab: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("接口地址", text: $vm.llmBaseURL, prompt: Text("https://api.example.com/v1"))
                        .font(.system(.body, design: .monospaced))
                    TextField("模型名称", text: $vm.llmModel, prompt: Text("your-vision-model"))
                        .font(.system(.body, design: .monospaced))
                    HStack {
                        SecureField(
                            vm.hasSavedLLMToken ? "已保存（粘贴新密钥可替换）" : "API 密钥（sk-...）",
                            text: $vm.llmTokenInput
                        )
                        .font(.system(.body, design: .monospaced))
                        if vm.hasSavedLLMToken {
                            Button("删除密钥") { vm.applyConfig(clearLLMToken: true) }
                                .buttonStyle(MSTextButtonStyle(color: MSDesign.rose))
                        }
                    }
                } header: {
                    Text("视觉模型")
                } footer: {
                    MSHintBanner(text: "用于看懂屏幕内容并帮你操作。密钥只保存在本机。")
                }

                Section {
                    Picker("识别方式", selection: $vm.asrMode) {
                        Text("系统自带（推荐）").tag("apple")
                        Text("在线识别服务").tag("http")
                    }
                    .pickerStyle(.segmented)

                    if vm.asrMode != "apple" {
                        Picker("服务商", selection: Binding(
                            get: { vm.asrVendor },
                            set: { vm.selectASRVendor($0) }
                        )) {
                            ForEach(ASRVendorCatalog.all) { p in
                                Text(p.name).tag(p.id)
                            }
                        }
                        TextField("接口地址", text: $vm.asrEndpoint, prompt: Text("https://api.example.com/v1/audio/transcriptions"))
                            .font(.system(.body, design: .monospaced))
                            .disabled(!vm.asrPresetIsCustom)
                        if vm.asrAvailableModels.isEmpty {
                            TextField("模型名称", text: $vm.asrModel, prompt: Text("填写接口地址和 API 密钥后自动加载"))
                                .font(.system(.body, design: .monospaced))
                                .disabled(!vm.asrPresetIsCustom)
                        } else {
                            Picker("模型名称", selection: $vm.asrModel) {
                                if !vm.asrModel.isEmpty && !vm.asrAvailableModels.contains(vm.asrModel) {
                                    Text(vm.asrModel).tag(vm.asrModel)
                                }
                                ForEach(vm.asrAvailableModels, id: \.self) { m in
                                    Text(m).tag(m)
                                }
                            }
                            .font(.system(.body, design: .monospaced))
                        }
                        HStack(spacing: 8) {
                            if vm.asrModelLoading {
                                ProgressView().controlSize(.mini)
                            }
                            if let status = vm.asrModelStatus {
                                Text(status)
                                    .font(.system(size: 11))
                                    .foregroundStyle(MSDesign.onSurfaceVariant)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 4)
                            Button("重新加载模型") { vm.scheduleASRModelLoad(debounceMs: 0) }
                                .buttonStyle(MSTextButtonStyle(color: MSDesign.primary))
                                .disabled(vm.asrModelLoading)
                        }
                        HStack {
                            SecureField(
                                vm.hasSavedASRToken ? "已保存（粘贴新密钥可替换）" : "API 密钥",
                                text: $vm.asrTokenInput
                            )
                            .font(.system(.body, design: .monospaced))
                            if vm.hasSavedASRToken {
                                Button("删除密钥") { vm.applyConfig(clearASRToken: true) }
                                    .buttonStyle(MSTextButtonStyle(color: MSDesign.rose))
                            }
                        }
                    }
                } header: {
                    Text("语音识别")
                } footer: {
                    if vm.asrMode == "apple" {
                        MSHintBanner(
                            text: "使用 Mac 自带的语音识别，无需额外配置。首次使用时请允许「语音识别」权限。",
                            icon: "waveform.circle.fill",
                            tint: MSDesign.emerald
                        )
                    } else if !vm.asrPresetIsCustom {
                        MSHintBanner(
                            text: "已自动填好接口地址和模型，只需填写该服务商的 API 密钥。语音会发送到所选服务进行转写。",
                            icon: "bolt.fill",
                            tint: MSDesign.primary
                        )
                    } else {
                        MSHintBanner(text: "使用在线识别时，语音会发送到该服务进行转写。")
                    }
                }
                .task(id: vm.asrModelLoadTrigger) {
                    vm.scheduleASRModelLoad()
                }

                Section {
                    Toggle("语音播报", isOn: $vm.ttsEnabled)
                    if vm.ttsEnabled {
                        Picker("播报引擎", selection: $vm.ttsProvider) {
                            Text("Edge-TTS（默认）").tag("edge")
                            Text("系统语音").tag("system")
                        }
                        if vm.ttsProvider == "edge" {
                            Picker("中文音色", selection: $vm.ttsEdgeVoice) {
                                ForEach(SpeechAnnouncer.edgeVoices) { v in
                                    Text(v.name).tag(v.id)
                                }
                            }
                        }
                        HStack(spacing: 8) {
                            MSTTSButton(speaking: vm.ttsSpeaking) {
                                if vm.ttsSpeaking { vm.stopTTS() } else { vm.previewTTS() }
                            }
                            Text(vm.ttsSpeaking ? "正在播放试听语音…" : "点击试听当前引擎与音色")
                                .font(.system(size: 11.5))
                                .foregroundStyle(MSDesign.onSurfaceVariant)
                        }
                    }
                } header: {
                    Text("语音播报")
                } footer: {
                    if vm.ttsEnabled {
                        if vm.ttsProvider == "edge" {
                            MSHintBanner(
                                text: "默认使用 Edge-TTS 在线合成语音；网络或服务不可用时自动回退到系统语音。",
                                icon: "speaker.wave.2.fill",
                                tint: MSDesign.sky
                            )
                        } else {
                            MSHintBanner(
                                text: "使用 macOS 自带语音（say）本机朗读，无需联网。",
                                icon: "speaker.wave.2.fill",
                                tint: MSDesign.emerald
                            )
                        }
                    } else {
                        MSHintBanner(text: "关闭后只显示文字回复，不朗读。")
                    }
                }
            }

            actionFooter {
                if let banner = vm.configBanner {
                    Label(
                        banner,
                        systemImage: banner.hasPrefix("已保存") ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(banner.hasPrefix("已保存") ? MSDesign.emerald : MSDesign.rose)
                }
                Spacer(minLength: 8)
                Button(vm.isSavingConfig ? "正在保存…" : "保存") {
                    vm.applyConfig()
                }
                .buttonStyle(MSPrimaryButtonStyle())
                .disabled(vm.isSavingConfig)
            }
        }
    }

    // MARK: - General

    private var generalTab: some View {
        Form {
            Section {
                Toggle("允许 MiniSkydive 操作电脑", isOn: $vm.driveMode)
            } header: {
                Text("使用方式")
            } footer: {
                MSHintBanner(text: "关闭「允许 MiniSkydive 操作电脑」后，它只回答问题，不会帮你点击或输入。")
            }
        }
    }

    // MARK: - Permissions

    private var permissionsTab: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    permissionRow(
                        title: "屏幕录制",
                        detail: "看到当前屏幕，才能看懂界面并帮你操作。",
                        granted: vm.hasScreenPermission,
                        action: { vm.requestScreenPermission() }
                    )
                    permissionRow(
                        title: "辅助功能",
                        detail: "帮你点击、输入和滚动页面。",
                        granted: vm.hasAccessibilityPermission,
                        action: { vm.requestAccessibilityPermission() }
                    )
                    permissionRow(
                        title: "麦克风",
                        detail: "听你说话，接收语音指令。",
                        granted: vm.hasMicPermission,
                        action: { vm.requestMicPermission() }
                    )
                    permissionRow(
                        title: "语音识别",
                        detail: "把你说的话转成文字。",
                        granted: vm.hasSpeechPermission,
                        action: { vm.requestSpeechPermission() }
                    )
                } header: {
                    Text("需要开启的系统权限")
                } footer: {
                    MSHintBanner(
                        text: "授权后回到这里点「刷新授权状态」。如果没有弹出授权提示，请到「系统设置 → 隐私与安全性」中手动开启。",
                        icon: "lock.shield.fill",
                        tint: MSDesign.emerald
                    )
                }
            }

            actionFooter {
                Spacer(minLength: 8)
                Button("刷新授权状态") {
                    vm.refreshPermissions()
                }
                .buttonStyle(MSSecondaryButtonStyle())
            }
        }
    }

    /// Shared bottom-right action area placed outside the grouped Form card.
    private func actionFooter<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10, content: content)
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .background(MSDesign.surface)
    }

    private func permissionRow(title: String, detail: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(MSDesign.onSurfaceVariant)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if granted {
                Label("已授权", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MSDesign.emerald)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(MSDesign.emerald.opacity(0.12)))
            } else {
                Button("去开启", action: action)
                    .buttonStyle(MSPrimaryButtonStyle())
            }
        }
    }

    // MARK: - Shortcuts

    private var shortcutsTab: some View {
        Form {
            Section("快捷键") {
                shortcutRow("⌃Space", "暂停 / 恢复语音监听")
                shortcutRow("⌥Space", "显示 / 隐藏悬浮栏")
                shortcutRow("⌥D", "开启 / 退出屏幕绘画")
                shortcutRow("Esc", "清除涂鸦 / 停止当前任务")
                shortcutRow("Esc × 2", "立即暂停监听")
            }
        }
    }

    private func shortcutRow(_ keys: String, _ desc: String) -> some View {
        HStack(spacing: 12) {
            Text(keys)
                .font(.system(.body, design: .monospaced).weight(.semibold))
                .foregroundStyle(MSDesign.onPrimaryContainer)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(minWidth: 88, alignment: .center)
                .background(
                    RoundedRectangle(cornerRadius: MSDesign.cornerSmall, style: .continuous)
                        .fill(MSDesign.primaryContainer.opacity(0.85))
                )
            Text(desc)
                .foregroundStyle(MSDesign.onSurface)
            Spacer()
        }
    }
}
