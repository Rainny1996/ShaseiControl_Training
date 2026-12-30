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
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(plan.references.indices, id: \.self) { index in
                                ReminderRound(number: index + 1, reference: plan.references[index], result: nil)
                            }
                            Text("近 5 场取同条件、同轮次的停下时间，至少 3 次。提前 15%（10～30 秒），相差 10 秒内合并。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        .padding(.top, 8)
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
                VStack(alignment: .leading, spacing: 12) {
                    Text(training.condition?.rawValue ?? "条件未知")
                        .foregroundStyle(.secondary)
                    if let index = training.changedFromRound {
                        Label("第 \(index + 1) 轮起条件变化", systemImage: "arrow.triangle.branch")
                    }
                    if !plan.references.isEmpty {
                        ForEach(training.rounds.indices, id: \.self) { index in
                            let reference = plan.references.indices.contains(index) ? plan.references[index] : nil
                            ReminderRound(number: index + 1, reference: reference, result: training.rounds[index])
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
            }
            .font(.subheadline)
        }
    }
}

private struct ReminderRound: View {
    let number: Int
    let reference: RoundReference?
    let result: TrainingTimeline.Round?

    private var heading: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("第 \(number) 轮").font(.headline)
            Text("\(reference?.count ?? 0) 次样本").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var status: some View {
        Group {
            if let focus = result?.focus {
                Label(focus.rawValue, systemImage: focus == .started ? "checkmark.circle.fill" : "minus.circle")
                    .foregroundStyle(focus == .started ? Color.teal : Color.secondary)
            } else if (reference?.count ?? 0) < 3 {
                Label("样本不足", systemImage: "info.circle")
            } else if reference?.scheduled == nil {
                Label("参考时间过短", systemImage: "clock")
            }
        }
        .font(.caption.weight(.medium))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    heading.fixedSize()
                    Spacer()
                    status.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    heading
                    status
                }
            }
            if let reference, let median = reference.median {
                let planned = reference.scheduled.map { Double($0) }
                let middle = result == nil ? reference.target.map { Double($0) } : planned
                let middleLabel = result == nil ? "计算" : "计划"
                let third = result == nil ? planned : result?.focusStartedAt
                let thirdLabel = result == nil ? "计划" : "实际播放"
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        metric("中位数", median)
                        metric(middleLabel, middle)
                        metric(thirdLabel, third)
                    }
                    VStack(spacing: 6) {
                        line("中位数", median)
                        line(middleLabel, middle)
                        line(thirdLabel, third)
                    }
                }
            }
            if result != nil, let target = reference?.target, target != reference?.scheduled {
                LabeledContent("合并前", value: TrainingScreen.duration(Double(target)))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }

    private func value(_ seconds: Double?) -> some View {
        Text(seconds.map { TrainingScreen.duration($0) } ?? "—")
            .font(.headline.monospacedDigit())
            .fixedSize(horizontal: true, vertical: false)
    }

    private func metric(_ label: String, _ seconds: Double?) -> some View {
        VStack(spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            value(seconds)
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: .infinity)
    }

    private func line(_ label: String, _ seconds: Double?) -> some View {
        LabeledContent(label) { value(seconds) }
    }
}
