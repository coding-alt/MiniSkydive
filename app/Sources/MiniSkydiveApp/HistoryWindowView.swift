import AppKit
import MiniSkydiveKit
import SwiftUI

struct HistoryWindowView: View {
    @ObservedObject var vm: MiniSkydiveViewModel
    @State private var copiedTaskID: String?

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("任务历史")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(MSDesign.onSurface)
                    Text("共 \(vm.tasks.count) 条记录 · 含回答、失败原因与结果截图，重启后仍保留")
                        .font(.system(size: 11.5))
                        .foregroundStyle(MSDesign.onSurfaceVariant)
                }
                Spacer()
                if vm.tasks.contains(where: { !$0.isActive }) {
                    Button("清除已完成记录") {
                        vm.clearCompletedTasks()
                    }
                    .buttonStyle(MSSecondaryButtonStyle())
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(MSDesign.surfaceContainerLow)

            Rectangle()
                .fill(MSDesign.outlineVariant.opacity(0.5))
                .frame(height: 1)

            if vm.tasks.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 34, weight: .regular))
                        .foregroundStyle(MSDesign.outline)
                    Text("暂无任务历史")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(MSDesign.onSurface)
                    MSHintBanner(
                        text: "在悬浮栏里说话或输入指令，完成的任务会显示在这里。",
                        compact: true
                    )
                    .frame(maxWidth: 340)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(MSDesign.surface)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(vm.tasks) { task in
                            taskCard(task)
                        }
                    }
                    .padding(16)
                }
                .background(MSDesign.surface)
            }
        }
        .frame(minWidth: 520, minHeight: 440)
        .background(MSDesign.surface)
    }

    private func taskCard(_ task: TaskRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(task.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(MSDesign.onSurface)
                    .lineLimit(2)
                Spacer()
                if task.isActive {
                    Button("停止") { vm.dismissTask(task) }
                        .buttonStyle(MSTextButtonStyle(color: MSDesign.rose))
                } else {
                    Button("再次运行") { vm.rerunTask(task) }
                        .buttonStyle(MSTextButtonStyle(color: MSDesign.primary))
                }
                Text(stateLabel(task.state))
                    .font(.system(size: 10.5, weight: .semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(badgeColor(task.state).opacity(0.14)))
                    .foregroundStyle(badgeColor(task.state))
            }

            HStack(spacing: 6) {
                Image(systemName: "clock")
                    .font(.system(size: 10))
                Text(Self.timeFormatter.string(from: task.updatedAt))
                    .font(.system(size: 11))
                Spacer()
            }
            .foregroundStyle(MSDesign.onSurfaceVariant)

            if let reply = task.reply?.trimmingCharacters(in: .whitespacesAndNewlines), !reply.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(MSDesign.primary)
                        Text("回答")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(MSDesign.primary)
                        Spacer()
                        let copied = copiedTaskID == task.id
                        Button {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(reply, forType: .string)
                            copiedTaskID = task.id
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 1_600_000_000)
                                if copiedTaskID == task.id { copiedTaskID = nil }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(copied ? "已复制" : "复制")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .foregroundStyle(copied ? MSDesign.emerald : MSDesign.onSurfaceVariant)
                            .padding(.horizontal, 8)
                            .frame(minHeight: 22)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(copied ? MSDesign.emerald.opacity(0.16) : MSDesign.surfaceContainerHighest.opacity(0.8))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    ReplyContentView(text: reply)
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: MSDesign.cornerMedium, style: .continuous)
                        .fill(MSDesign.surfaceContainerLowest.opacity(0.9))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MSDesign.cornerMedium, style: .continuous)
                        .strokeBorder(MSDesign.primary.opacity(0.22), lineWidth: 1)
                )
            }

            if let reason = task.failureReason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MSDesign.amber)
                        .padding(.top, 1)
                    Text(reason)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(MSDesign.onSurface)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: MSDesign.cornerSmall, style: .continuous)
                        .fill(MSDesign.amber.opacity(0.10))
                )
            }

            if let snapPath = task.snapshotPath, let image = NSImage(contentsOfFile: snapPath) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "photo")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(MSDesign.onSurfaceVariant)
                        Text("结果截图")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(MSDesign.onSurfaceVariant)
                        Spacer()
                        Button("打开原图") {
                            NSWorkspace.shared.open(URL(fileURLWithPath: snapPath))
                        }
                        .buttonStyle(MSTextButtonStyle(color: MSDesign.primary))
                    }
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 220, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: MSDesign.cornerMedium, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: MSDesign.cornerMedium, style: .continuous)
                                .strokeBorder(MSDesign.outlineVariant.opacity(0.6), lineWidth: 1)
                        )
                }
            }

            if !task.notes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(task.notes.suffix(10).enumerated()), id: \.offset) { _, note in
                        HStack(alignment: .top, spacing: 6) {
                            Circle()
                                .fill(MSDesign.outlineVariant)
                                .frame(width: 4, height: 4)
                                .padding(.top, 6)
                            Text(note)
                                .font(.system(size: 12))
                                .foregroundStyle(MSDesign.onSurfaceVariant)
                                .textSelection(.enabled)
                        }
                    }
                    if task.notes.count > 10 {
                        Text("… 其余 \(task.notes.count - 10) 条步骤记录")
                            .font(.system(size: 11))
                            .foregroundStyle(MSDesign.outline)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MSDesign.cornerLarge, style: .continuous)
                .fill(MSDesign.surfaceContainerLow)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MSDesign.cornerLarge, style: .continuous)
                .strokeBorder(
                    task.isActive ? MSDesign.primary.opacity(0.45) : MSDesign.outlineVariant.opacity(0.55),
                    lineWidth: 1
                )
        )
    }

    private func stateLabel(_ state: String) -> String {
        switch state {
        case "active": return "进行中"
        case "done": return "已完成"
        case "stopped": return "未完成"
        default: return state
        }
    }

    private func badgeColor(_ state: String) -> Color {
        switch state {
        case "active": return MSDesign.primary
        case "done": return MSDesign.emerald
        default: return MSDesign.amber
        }
    }
}
