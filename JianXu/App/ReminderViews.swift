import SwiftUI

struct ReminderSettings: View {
    @Binding var preferences: TrainingPreferences

    var body: some View {
        Toggle("历史自适应提醒", isOn: Binding(
            get: { preferences.adaptive == true },
            set: { preferences.adaptive = $0 }
        ))
        Toggle("仅确认操作", isOn: Binding(
            get: { preferences.confirmationsOnly == true },
            set: { preferences.confirmationsOnly = $0 }
        ))
        if preferences.adaptive == true {
            Text("每轮用近期停下时间调整一次自查。关闭练习提醒或仅确认操作时停用。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct ReminderPreparation: View {
    @Binding var condition: PracticeCondition
    let history: [TrainingTimeline]
    let preferences: TrainingPreferences
    let enabled: Bool
    let demo: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("本次条件")
                Spacer()
                Picker("本次条件", selection: $condition) {
                    ForEach(PracticeCondition.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }.labelsHidden()
            }
            if preferences.adaptive == true {
                if demo && condition == .unknown {
                    Text("演示时选「无润滑、无其他辅助刺激」，开启语音即可试用。")
                }
                if preferences.confirmationsOnly == true || preferences.reminderSeconds <= 0 {
                    Text("练习提醒已关闭，历史提醒停用。")
                } else if !condition.comparable {
                    Text("当前训练条件使用普通提醒")
                } else {
                    let plan = ReminderPlan(history: history, before: Date(), condition: condition,
                                            preferences: preferences)
                    Text(summary(plan))
                    DisclosureGroup("查看计算依据") {
                        Text("最近 5 场中，同条件同轮至少 3 次有效停下。提前 15%（10～30 秒），距普通提醒不超过 10 秒时合并。")
                        ForEach(plan.references.indices, id: \.self) { index in
                            Text(plan.references[index].description(round: index + 1))
                        }
                    }
                }
                if !enabled { Text("语音关闭时不播报。").foregroundStyle(.secondary) }
                Text("训练条件有变化时，可在暂停页标记。").foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
    }

    private func summary(_ plan: ReminderPlan) -> String {
        let eligible = plan.references.filter { $0.scheduled != nil }.count
        if eligible == 0 {
            return plan.references.contains { $0.count >= 3 }
                ? "参考时间过短，使用普通提醒" : "正在积累历史样本"
        }
        if plan.references.contains(where: { $0.count < 3 }) { return "部分轮次历史样本不足" }
        return eligible == plan.references.count ? "历史参考已启用" : "部分轮次参考时间过短"
    }
}

struct ReminderReport: View {
    let training: TrainingTimeline

    var body: some View {
        if let plan = training.reminderPlan {
            DisclosureGroup("本次条件与提醒") {
                Text(training.condition?.rawValue ?? "条件未知")
                if let index = training.changedFromRound {
                    Text("第 \(index + 1) 轮起条件变化")
                }
                ForEach(training.rounds.indices, id: \.self) { index in
                    if plan.references.indices.contains(index) {
                        Text(plan.references[index].description(round: index + 1))
                        let item = training.rounds[index]
                        if let seconds = item.focusStartedAt {
                            Text("实际开始播放 · \(TrainingScreen.duration(seconds))")
                        } else if let focus = item.focus {
                            Text(focus.rawValue)
                        }
                    } else if !plan.references.isEmpty {
                        Text("第 \(index + 1) 轮 · 0 条样本")
                    }
                }
            }
            .font(.subheadline)
        }
    }
}

private extension RoundReference {
    @MainActor func description(round: Int) -> String {
        var text = "第 \(round) 轮 · \(count) 条样本"
        if let median { text += " · 中位数 " + TrainingScreen.duration(median) }
        if let scheduled, let target {
            if target != scheduled { text += " · 计算 " + TrainingScreen.duration(Double(target)) }
            text += " · 计划 " + TrainingScreen.duration(Double(scheduled))
        } else {
            text += count < 3 ? " · 样本不足" : " · 参考时间过短"
        }
        return text
    }
}
