import MiniSkydiveKit
import SwiftUI

struct HistoryWindowView: View {
    @ObservedObject var vm: MiniSkydiveViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("任务历史")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(MSDesign.onSurface)
                    Text("共 \(vm.tasks.count) 条记录")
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
                    LazyVStack(spacing: 10) {
                        ForEach(vm.tasks) { task in
                            taskCard(task)
                        }
                    }
                    .padding(16)
                }
                .background(MSDesign.surface)
            }
        }
        .frame(minWidth: 500, minHeight: 420)
        .background(MSDesign.surface)
    }

    private func taskCard(_ task: TaskRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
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

            if !task.notes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(task.notes.enumerated()), id: \.offset) { _, note in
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
        case "stopped": return "已停止"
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
