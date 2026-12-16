import Foundation

/// 模糊匹配结果：包含综合得分以及在目标字符串中已合并、无重叠的高亮区间。
struct FuzzyMatchResult: Equatable, Sendable {
    let score: Double
    let matchedRanges: [Range<String.Index>]
}

/// 纯 Swift 模糊匹配器：支持大小写不敏感子序列匹配、多词空格分词、词/路径边界加分与精确字符高亮区间。
enum FuzzyMatcher {

    private struct IndexedChar {
        let index: String.Index
        let nextIndex: String.Index
        let character: Character
        let folded: String
        let isWordBoundary: Bool
        let isPathBoundary: Bool
        let isInLastSegment: Bool
    }

    static func match(query: String, in target: String) -> FuzzyMatchResult? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return FuzzyMatchResult(score: 0, matchedRanges: [])
        }
        guard !target.isEmpty else { return nil }

        let tokens = trimmed
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard !tokens.isEmpty else {
            return FuzzyMatchResult(score: 0, matchedRanges: [])
        }

        let indexedTarget = buildIndexedChars(from: target)
        guard !indexedTarget.isEmpty else { return nil }

        var totalScore: Double = 0
        var allRanges: [Range<String.Index>] = []
        var previousTokenStart = -1
        var inOrderBonus: Double = 0

        for token in tokens {
            guard let tokenMatch = matchSingleToken(token, in: indexedTarget, rawTarget: target) else {
                return nil
            }
            totalScore += tokenMatch.score
            allRanges.append(contentsOf: tokenMatch.ranges)
            if previousTokenStart >= 0, tokenMatch.firstPosition > previousTokenStart {
                inOrderBonus += 12
            }
            previousTokenStart = tokenMatch.firstPosition
        }

        if tokens.count > 1 {
            totalScore = (totalScore / Double(tokens.count)) * 1.15 + inOrderBonus
        }

        // 完整相等 / 整串前缀强加分
        let foldedQuery = trimmed.lowercased()
        let foldedTarget = target.lowercased()
        if foldedTarget == foldedQuery {
            totalScore += 500
        } else if foldedTarget.hasPrefix(foldedQuery) {
            totalScore += 180
        }

        // 轻微偏好更短、更聚焦的标题
        totalScore -= Double(indexedTarget.count) * 0.15

        return FuzzyMatchResult(
            score: totalScore,
            matchedRanges: mergeRanges(allRanges, in: target)
        )
    }

    // MARK: - Single token matching

    private struct TokenMatch {
        let score: Double
        let ranges: [Range<String.Index>]
        let firstPosition: Int
    }

    private static func matchSingleToken(
        _ token: String,
        in target: [IndexedChar],
        rawTarget: String
    ) -> TokenMatch? {
        let queryChars = token.map { String($0).lowercased() }
        let m = queryChars.count
        let n = target.count
        guard m > 0, m <= n else { return nil }

        // O(n) 快速子序列预检，不命中直接返回 nil
        var checkIndex = 0
        for item in target {
            if item.folded == queryChars[checkIndex] {
                checkIndex += 1
                if checkIndex == m { break }
            }
        }
        guard checkIndex == m else { return nil }

        // 常见长度走精确 DP 找到全局最优对齐（边界/连续/末尾路径段权重最优）
        if m <= 32, n <= 256 {
            return matchWithDP(queryChars: queryChars, target: target)
        } else {
            return matchGreedily(queryChars: queryChars, target: target)
        }
    }

    private static func matchWithDP(
        queryChars: [String],
        target: [IndexedChar]
    ) -> TokenMatch? {
        let m = queryChars.count
        let n = target.count
        let negInf = -Double.greatestFiniteMagnitude / 4

        var dp = Array(repeating: Array(repeating: negInf, count: n), count: m)
        var runLength = Array(repeating: Array(repeating: 0, count: n), count: m)
        var parent = Array(repeating: Array(repeating: -1, count: n), count: m)

        // 第一字符
        for j in 0..<n where target[j].folded == queryChars[0] {
            var score = charPositionBonus(target[j], isFirstQueryChar: true, targetIndex: j)
            if j == 0 {
                score += 24
            }
            dp[0][j] = score
            runLength[0][j] = 1
        }

        // 后续字符
        if m > 1 {
            for i in 1..<m {
                var bestPrevScore = negInf
                var bestPrevIndex = -1

                for j in 0..<n {
                    // 维护 k < j - 1 的非连续最优前驱（考虑间隔惩罚在转移时扣除）
                    if j >= 2 {
                        let prevK = j - 2
                        if dp[i - 1][prevK] > negInf {
                            // 加上 prevK * 0.6 方便 O(1) 比较 dp[i-1][k] - 0.6 * (j - k - 1)
                            let adjusted = dp[i - 1][prevK] + Double(prevK) * 0.6
                            if adjusted > bestPrevScore {
                                bestPrevScore = adjusted
                                bestPrevIndex = prevK
                            }
                        }
                    }

                    guard target[j].folded == queryChars[i] else { continue }

                    let baseBonus = charPositionBonus(target[j], isFirstQueryChar: false, targetIndex: j)
                    var bestScore = negInf
                    var bestParent = -1
                    var bestRun = 1

                    // 选项 1：与前一个字符紧邻连续命中
                    if j > 0, dp[i - 1][j - 1] > negInf {
                        let nextRun = runLength[i - 1][j - 1] + 1
                        let consecutiveBonus = Double(min(nextRun, 6)) * 14.0
                        let candidate = dp[i - 1][j - 1] + baseBonus + consecutiveBonus
                        bestScore = candidate
                        bestParent = j - 1
                        bestRun = nextRun
                    }

                    // 选项 2：跳过若干字符后命中
                    if bestPrevIndex >= 0 {
                        let gap = Double(j - bestPrevIndex - 1)
                        let gapPenalty = min(gap * 0.6, 18.0)
                        let candidate = dp[i - 1][bestPrevIndex] + baseBonus - gapPenalty
                        if candidate > bestScore {
                            bestScore = candidate
                            bestParent = bestPrevIndex
                            bestRun = 1
                        }
                    }

                    if bestParent >= 0 {
                        dp[i][j] = bestScore
                        parent[i][j] = bestParent
                        runLength[i][j] = bestRun
                    }
                }
            }
        }

        var endJ = -1
        var finalScore = negInf
        for j in 0..<n where dp[m - 1][j] > finalScore {
            finalScore = dp[m - 1][j]
            endJ = j
        }
        guard endJ >= 0, finalScore > negInf else { return nil }

        var positions = Array(repeating: 0, count: m)
        var currJ = endJ
        for i in stride(from: m - 1, through: 0, by: -1) {
            positions[i] = currJ
            currJ = parent[i][currJ]
        }

        // 若单 token 与整个目标完全相同或作为前缀命中，再给额外加权
        if positions.first == 0, positions.last == m - 1 {
            finalScore += (m == n) ? 140 : 60
        }

        let ranges = positions.map { pos in
            target[pos].index..<target[pos].nextIndex
        }
        return TokenMatch(score: finalScore, ranges: ranges, firstPosition: positions[0])
    }

    private static func matchGreedily(
        queryChars: [String],
        target: [IndexedChar]
    ) -> TokenMatch? {
        var positions: [Int] = []
        positions.reserveCapacity(queryChars.count)
        var score: Double = 0
        var qIdx = 0
        var lastPos = -2

        for (j, item) in target.enumerated() {
            if item.folded == queryChars[qIdx] {
                positions.append(j)
                score += charPositionBonus(item, isFirstQueryChar: qIdx == 0, targetIndex: j)
                if j == lastPos + 1 {
                    score += 18
                }
                lastPos = j
                qIdx += 1
                if qIdx == queryChars.count { break }
            }
        }
        guard qIdx == queryChars.count, let firstPos = positions.first else { return nil }

        let ranges = positions.map { target[$0].index..<target[$0].nextIndex }
        return TokenMatch(score: score, ranges: ranges, firstPosition: firstPos)
    }

    private static func charPositionBonus(
        _ item: IndexedChar,
        isFirstQueryChar: Bool,
        targetIndex: Int
    ) -> Double {
        var bonus: Double = 10.0
        if targetIndex == 0 {
            bonus += isFirstQueryChar ? 36.0 : 18.0
        } else if item.isPathBoundary {
            bonus += 32.0
        } else if item.isWordBoundary {
            bonus += 22.0
        }
        if item.isInLastSegment {
            bonus += 9.0
        }
        return bonus
    }

    private static func buildIndexedChars(from target: String) -> [IndexedChar] {
        var result: [IndexedChar] = []
        result.reserveCapacity(target.count)

        let lastSlashIndex = target.lastIndex(of: "/")
        var prevChar: Character?
        var idx = target.startIndex

        while idx < target.endIndex {
            let nextIdx = target.index(after: idx)
            let ch = target[idx]
            let isPathBoundary = (prevChar == "/")
            let isWordBoundary: Bool
            if let prev = prevChar {
                if prev == "/" || prev == "-" || prev == "_" || prev == "." || prev == " " {
                    isWordBoundary = true
                } else if prev.isLowercase && ch.isUppercase {
                    isWordBoundary = true
                } else {
                    isWordBoundary = false
                }
            } else {
                isWordBoundary = true
            }

            let isInLastSegment: Bool
            if let lastSlashIndex {
                isInLastSegment = idx > lastSlashIndex
            } else {
                isInLastSegment = true
            }

            result.append(IndexedChar(
                index: idx,
                nextIndex: nextIdx,
                character: ch,
                folded: String(ch).lowercased(),
                isWordBoundary: isWordBoundary,
                isPathBoundary: isPathBoundary,
                isInLastSegment: isInLastSegment
            ))

            prevChar = ch
            idx = nextIdx
        }

        return result
    }

    private static func mergeRanges(
        _ ranges: [Range<String.Index>],
        in target: String
    ) -> [Range<String.Index>] {
        guard !ranges.isEmpty else { return [] }
        let sorted = ranges.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = [sorted[0]]
        for range in sorted.dropFirst() {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                let upper = max(last.upperBound, range.upperBound)
                merged[merged.count - 1] = last.lowerBound..<upper
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}
