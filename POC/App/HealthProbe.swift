import Combine
import HealthKit

@MainActor final class HealthProbe: ObservableObject {
    @Published private(set) var results: [String] = []
    @Published private(set) var busy = false
    private let store = HKHealthStore()

    func run() {
        guard HKHealthStore.isHealthDataAvailable() else {
            results = ["系统健康数据不可用。"]
            return
        }
        guard let sleep = HKObjectType.categoryType(forIdentifier: .sleepAnalysis),
              let steps = HKObjectType.quantityType(forIdentifier: .stepCount),
              let energy = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned) else {
            results = ["无法取得所需数据类型。"]
            return
        }
        let workout = HKObjectType.workoutType()
        let readTypes: Set<HKObjectType> = [workout, sleep, steps, energy]
        busy = true
        results = ["等待系统授权…"]
        store.requestAuthorization(toShare: [], read: readTypes) { [weak self] success, _ in
            Task { @MainActor in
                guard let self else { return }
                guard success else {
                    self.results = ["授权请求未完成。需核对宿主签名与权限。"]
                    self.busy = false
                    return
                }
                self.results = []
                self.query(workout, label: "运动（7 天）", days: 7)
                self.query(sleep, label: "睡眠（7 天）", days: 7)
                self.query(steps, label: "步数（24 小时）", days: 1)
                self.query(energy, label: "活动能量（24 小时）", days: 1)
            }
        }
    }

    private func query(_ type: HKSampleType, label: String, days: Int) {
        let now = Date()
        let predicate = HKQuery.predicateForSamples(
            withStart: now.addingTimeInterval(Double(-days) * 86_400), end: now)
        let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: 1, sortDescriptors: nil) {
            [weak self] _, samples, error in
            let outcome: String
            if error != nil { outcome = "查询出错" }
            else if samples?.isEmpty == false { outcome = "读到样本" }
            else { outcome = "未获取数据" }
            Task { @MainActor in
                guard let self else { return }
                self.results.append(label + " · " + outcome)
                if self.results.count == 4 { self.busy = false }
            }
        }
        store.execute(query)
    }
}
