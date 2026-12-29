import Combine
import Foundation
import HealthKit

@MainActor final class HealthProbe: ObservableObject {
    @Published private(set) var results: [String] = []
    @Published private(set) var busy = false
    private let store = HKHealthStore()
    private var remaining = 0

    func run(day: Date) {
        guard !busy, HKHealthStore.isHealthDataAvailable() else {
            if !busy { results = ["系统健康数据不可用。"] }
            return
        }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: day)
        guard start < calendar.startOfDay(for: Date()),
              let end = calendar.date(byAdding: .day, value: 1, to: start),
              let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: start),
              let previousNoon = calendar.date(byAdding: .day, value: -1, to: noon),
              let sleep = HKObjectType.categoryType(forIdentifier: .sleepAnalysis),
              let steps = HKObjectType.quantityType(forIdentifier: .stepCount),
              let energy = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned) else {
            results = ["请选择已结束的日期。"]
            return
        }
        let workout = HKObjectType.workoutType()
        let types: Set<HKObjectType> = [workout, sleep, steps, energy]
        busy = true
        results = ["等待系统授权…"]
        store.requestAuthorization(toShare: [], read: types) { [weak self] success, _ in
            Task { @MainActor in
                guard let self else { return }
                guard success else {
                    self.results = ["授权请求未完成。"]
                    self.busy = false
                    return
                }
                self.results = [
                    "运动、步数、活动能量 · " + self.window(start, end),
                    "睡眠 · " + self.window(previousNoon, noon)
                ]
                self.remaining = 4
                self.samples(workout, start: start, end: end, label: "运动") { samples in
                    let workouts = samples.compactMap { $0 as? HKWorkout }
                    let union = Self.unionSeconds(workouts, start: start, end: end)
                    let details = workouts.map { workout in
                        let duration = workout.duration / 60
                        return workout.startDate.formatted(date: .omitted, time: .shortened)
                            + "–" + workout.endDate.formatted(date: .omitted, time: .shortened)
                            + " · 记录时长 " + duration.formatted(.number.precision(.fractionLength(1))) + " 分"
                    }
                    return String(workouts.count) + " 条，窗口内经过时段去重 " + Self.durationText(union)
                        + (details.isEmpty ? "" : "\n" + details.joined(separator: "\n"))
                }
                self.samples(sleep, start: previousNoon, end: noon, label: "睡眠") { samples in
                    let values: Set<Int> = [
                        HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
                        HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                        HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
                        HKCategoryValueSleepAnalysis.asleepREM.rawValue
                    ]
                    let asleep = samples.compactMap { $0 as? HKCategorySample }.filter { values.contains($0.value) }
                    let seconds = Self.unionSeconds(asleep, start: previousNoon, end: noon)
                    return asleep.isEmpty ? "无已睡分段" : Self.durationText(seconds) + " · 已睡区间并集"
                }
                self.quantity(steps, label: "步数", unit: .count(), start: start, end: end)
                self.quantity(energy, label: "活动能量（千卡）", unit: .kilocalorie(), start: start, end: end)
            }
        }
    }

    private func window(_ start: Date, _ end: Date) -> String {
        start.formatted() + " → " + end.formatted() + " · " + TimeZone.current.identifier
    }

    private func finish(_ label: String, _ value: String) {
        results.append(label + " · " + value)
        remaining -= 1
        if remaining == 0 { busy = false }
    }

    private func samples(_ type: HKSampleType, start: Date, end: Date, label: String,
                         summary: @escaping @MainActor ([HKSample]) -> String) {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end)
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
        let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit,
                                  sortDescriptors: [sort]) { [weak self] _, samples, error in
            Task { @MainActor in
                guard let self else { return }
                if error != nil { self.finish(label, "查询出错") }
                else if let samples, !samples.isEmpty { self.finish(label, summary(samples)) }
                else { self.finish(label, "未获取数据") }
            }
        }
        store.execute(query)
    }

    private func quantity(_ type: HKQuantityType, label: String, unit: HKUnit, start: Date, end: Date) {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end)
        let query = HKStatisticsCollectionQuery(quantityType: type, quantitySamplePredicate: predicate,
            options: .cumulativeSum, anchorDate: start, intervalComponents: DateComponents(day: 1))
        query.initialResultsHandler = { [weak self] _, collection, error in
            let quantity = collection?.statistics(for: start)?.sumQuantity()
            let number = quantity?.doubleValue(for: unit)
            Task { @MainActor in
                guard let self else { return }
                if error != nil { self.finish(label, "查询出错") }
                else if let number { self.finish(label, number.formatted(.number.precision(.fractionLength(0...1)))) }
                else { self.finish(label, "未获取数据") }
            }
        }
        store.execute(query)
    }

    private static func durationText(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        return String(total / 3600) + " 小时 " + String((total % 3600) / 60)
            + " 分 " + String(total % 60) + " 秒"
    }

    private static func unionSeconds(_ samples: [HKSample], start: Date, end: Date) -> TimeInterval {
        var cursor = start
        var total: TimeInterval = 0
        for sample in samples.sorted(by: { $0.startDate < $1.startDate }) {
            let left = max(cursor, max(start, sample.startDate))
            let right = min(end, sample.endDate)
            if right > left {
                total += right.timeIntervalSince(left)
                cursor = right
            }
        }
        return total
    }
}
