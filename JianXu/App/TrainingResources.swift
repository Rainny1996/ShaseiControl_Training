import Foundation
import UIKit

struct WeeklyPlan: Codable, Equatable, Sendable {
    var sessions = 3
    var minutes = 15
    var preferredDays: Set<Int> = []
}

struct KnowledgeResource: Identifiable, Sendable {
    let id: String
    let title: String
    let source: String
    let url: String
    let summary: String
}

enum TrainingKnowledge {
    static let resources = [
        KnowledgeResource(id: "who-sexual-health", title: "性健康与同意", source: "世界卫生组织（WHO）", url: "https://www.who.int/health-topics/sexual-health", summary: "练习应建立在自愿、可随时停止和尊重边界的基础上。"),
        KnowledgeResource(id: "apa-stress", title: "压力与身心练习", source: "美国心理学会（APA）", url: "https://www.apa.org/topics/stress/body", summary: "觉察呼吸和身体感受可以帮助识别压力，但不能替代医疗或心理治疗。")
    ]
}

enum TrainingExport {
    static func csv(entries: [LibrarySnapshot.Entry]) -> Data {
        var rows = ["date,type,duration_seconds,event_count"]
        let formatter = ISO8601DateFormatter()
        for entry in entries.sorted(by: { $0.date < $1.date }) {
            let type = entry.training == nil ? "private" : "training"
            rows.append("\(formatter.string(from: entry.date)),\(type),\(Int((entry.training?.effectiveSeconds ?? 0).rounded())),\(entry.events.count)")
        }
        return Data((rows.joined(separator: "\n") + "\n").utf8)
    }

    static func pdf(entries: [LibrarySnapshot.Entry]) -> Data {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842))
        return renderer.pdfData { context in
            context.beginPage()
            "间序 · 脱敏报告".draw(at: CGPoint(x: 36, y: 36), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 20)])
            var y: CGFloat = 78
            let formatter = ISO8601DateFormatter()
            for entry in entries.sorted(by: { $0.date < $1.date }) {
                if y > 800 { context.beginPage(); y = 36 }
                let line = "\(formatter.string(from: entry.date))  \(entry.training == nil ? "私人活动" : "训练")  \(Int((entry.training?.effectiveSeconds ?? 0).rounded()))秒  事件\(entry.events.count)"
                line.draw(at: CGPoint(x: 36, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: 11)])
                y += 20
            }
            if entries.isEmpty { "暂无记录".draw(at: CGPoint(x: 36, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: 11)]) }
        }
    }
}
