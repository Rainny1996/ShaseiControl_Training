import SwiftUI
import HealthKit

struct HealthFields: View {
    @Binding var snapshot: HealthContext
    let demo: Bool
    @State private var busy = false
    @State private var message = ""

    var body: some View {
        DisclosureGroup("健康背景（选填）") {
            if !demo {
                Button("从健康读取本次背景") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            let result = try await HealthReader().read()
                            for key in HealthContext.fields.prefix(10) where !snapshot.manual.contains(key) {
                                snapshot.values[key] = result.values[key]
                            }
                            snapshot.captured = result.captured
                            message = result.values.isEmpty ? "未获取数据，可手填或跳过。" : "睡眠按本地中午分夜，请核对分段睡眠。"
                        } catch { message = "读取未完成，可手填或跳过。" }
                    }
                }.disabled(busy)
            }
            if busy { ProgressView() }
            if !message.isEmpty { Text(message).font(.footnote) }
            if let date = snapshot.captured { Text(date.formatted()).font(.footnote) }
            ForEach(HealthContext.fields, id: \.self) { key in
                VStack(alignment: .leading) {
                    Text(key + (snapshot.manual.contains(key) ? " · 手填" : "")).font(.caption)
                    TextField("未填写", text: Binding(get: { snapshot.values[key] ?? "" }, set: { value in
                        snapshot.values[key] = value.isEmpty ? nil : value
                        snapshot.manual.insert(key)
                    })).textFieldStyle(.roundedBorder)
                }
            }
            Button("清空本次背景") { snapshot = HealthContext(); message = "" }.disabled(busy)
        }
    }
}

private struct HealthReader {
    let store = HKHealthStore()
    let calendar = Calendar.current

    func read() async throws -> HealthContext {
        guard HKHealthStore.isHealthDataAvailable(),
              let sleep = HKObjectType.categoryType(forIdentifier: .sleepAnalysis),
              let steps = HKObjectType.quantityType(forIdentifier: .stepCount),
              let energy = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned) else {
            throw CocoaError(.featureUnsupported)
        }
        let workout = HKObjectType.workoutType()
        try await store.requestAuthorization(toShare: [], read: [workout, sleep, steps, energy])
        let now = Date()
        let yesterday = now.addingTimeInterval(-86400)
        let week = now.addingTimeInterval(-604800)
        var result = HealthContext(captured: now)
        let keys = HealthContext.fields
        func number(_ value: Double) -> String { String(format: "%.2f", value) }
        let workouts = await samples(workout, from: week, until: now).compactMap { $0 as? HKWorkout }
            .filter { $0.endDate <= now }
        if let latest = workouts.max(by: { $0.endDate < $1.endDate }) {
            if workouts.contains(where: { $0.endDate > yesterday }) {
                result.values[keys[0]] = number(union(workouts, from: yesterday, until: now) / 60)
            }
            result.values[keys[1]] = number(union(workouts, from: week, until: now) / 60)
            let names: [HKWorkoutActivityType: String] = [.running: "跑步", .walking: "步行", .cycling: "骑行",
                .swimming: "游泳", .traditionalStrengthTraining: "力量训练", .yoga: "瑜伽"]
            result.values[keys[2]] = names[latest.workoutActivityType] ?? "运动类型 \(latest.workoutActivityType.rawValue)"
            result.values[keys[3]] = number(latest.duration / 60)
            result.values[keys[4]] = number(now.timeIntervalSince(latest.endDate) / 3600)
        }
        if let count = await quantity(steps, unit: .count(), from: yesterday, until: now) {
            result.values[keys[5]] = String(Int(count.rounded()))
        }
        if let kcal = await quantity(energy, unit: .kilocalorie(), from: yesterday, until: now) {
            result.values[keys[6]] = number(kcal)
        }
        let asleep = await samples(sleep, from: now.addingTimeInterval(-8 * 86400), until: now)
            .compactMap { $0 as? HKCategorySample }.filter {
                [HKCategoryValueSleepAnalysis.asleepUnspecified, .asleepCore, .asleepDeep, .asleepREM]
                    .map(\.rawValue).contains($0.value)
            }
        guard var noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) else { return result }
        if noon > now { noon = calendar.date(byAdding: .day, value: -1, to: noon) ?? noon }
        var nights: [Double] = []
        for offset in 0...7 {
            guard let start = calendar.date(byAdding: .day, value: -offset, to: noon),
                  let end = calendar.date(byAdding: .day, value: 1, to: start) else { continue }
            let seconds = union(asleep, from: start, until: min(end, now))
            if seconds > 0 { nights.append(seconds / 3600) }
            if nights.count == 7 || (offset == 6 && nights.first != nil && union(asleep, from: noon, until: now) > 0) { break }
        }
        if let last = nights.first {
            result.values[keys[7]] = number(last)
            result.values[keys[8]] = number(nights.reduce(0, +) / Double(nights.count))
            result.values[keys[9]] = String(nights.count)
        }
        return result
    }

    private func samples(_ type: HKSampleType, from: Date, until: Date) async -> [HKSample] {
        await withCheckedContinuation { continuation in
            let predicate = HKQuery.predicateForSamples(withStart: from, end: until)
            store.execute(HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit,
                                        sortDescriptors: nil) { _, rows, _ in continuation.resume(returning: rows ?? []) })
        }
    }

    private func quantity(_ type: HKQuantityType, unit: HKUnit, from: Date, until: Date) async -> Double? {
        await withCheckedContinuation { continuation in
            let predicate = HKQuery.predicateForSamples(withStart: from, end: until)
            store.execute(HKStatisticsQuery(quantityType: type, quantitySamplePredicate: predicate,
                                             options: .cumulativeSum) { _, statistics, _ in
                continuation.resume(returning: statistics?.sumQuantity()?.doubleValue(for: unit))
            })
        }
    }

    private func union(_ samples: [HKSample], from: Date, until: Date) -> Double {
        var cursor = from
        var seconds = 0.0
        for sample in samples.sorted(by: { $0.startDate < $1.startDate }) {
            let start = max(cursor, sample.startDate)
            let end = min(until, sample.endDate)
            if end > start { seconds += end.timeIntervalSince(start); cursor = end }
        }
        return seconds
    }
}
