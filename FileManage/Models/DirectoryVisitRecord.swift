import Foundation

/// 记录单个目录的访问频次与最近访问时间，用于 Command Palette 的 Frecency 排序。
struct DirectoryVisitRecord: Codable, Hashable, Identifiable, Sendable {
    var path: String
    var visitCount: Int
    var lastVisitedAt: Date

    var id: String { path }

    var url: URL {
        URL(fileURLWithPath: path, isDirectory: true)
    }

    init(path: String, visitCount: Int = 1, lastVisitedAt: Date = .now) {
        self.path = URL(fileURLWithPath: path).standardizedFileURL.path
        self.visitCount = max(1, visitCount)
        self.lastVisitedAt = lastVisitedAt
    }

    /// 根据距今时长返回时间衰减系数：
    /// < 1 小时 -> 4.0；< 24 小时 -> 2.5；< 7 天 -> 1.5；< 30 天 -> 1.0；>= 30 天 -> 0.5。
    static func recencyMultiplier(age: TimeInterval) -> Double {
        let clampedAge = max(0, age)
        let oneHour: TimeInterval = 3_600
        let oneDay: TimeInterval = 86_400
        let sevenDays: TimeInterval = 7 * oneDay
        let thirtyDays: TimeInterval = 30 * oneDay

        if clampedAge < oneHour {
            return 4.0
        } else if clampedAge < oneDay {
            return 2.5
        } else if clampedAge < sevenDays {
            return 1.5
        } else if clampedAge < thirtyDays {
            return 1.0
        } else {
            return 0.5
        }
    }

    /// Frecency 综合分值：visitCount * recencyMultiplier(age)。
    func frecencyScore(at now: Date = .now) -> Double {
        let age = max(0, now.timeIntervalSince(lastVisitedAt))
        return Double(max(1, visitCount)) * Self.recencyMultiplier(age: age)
    }

    /// 确定性排序比较：先按 Frecency 降序，同分按最近访问时间降序，再按路径升序。
    static func isHigherRanked(
        _ lhs: DirectoryVisitRecord,
        _ rhs: DirectoryVisitRecord,
        at now: Date = .now
    ) -> Bool {
        let leftScore = lhs.frecencyScore(at: now)
        let rightScore = rhs.frecencyScore(at: now)
        if leftScore != rightScore {
            return leftScore > rightScore
        }
        if lhs.lastVisitedAt != rhs.lastVisitedAt {
            return lhs.lastVisitedAt > rhs.lastVisitedAt
        }
        return lhs.path < rhs.path
    }
}
