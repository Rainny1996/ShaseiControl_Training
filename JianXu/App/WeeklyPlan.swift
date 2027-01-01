import Foundation

struct WeeklyPlan: Codable, Equatable, Sendable {
    var sessions = 3
    var minutes = 15
    var preferredDays: Set<Int> = []
}
