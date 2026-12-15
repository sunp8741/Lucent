import SwiftUI

extension Color {
    /// 全局正文颜色：遵循系统原生语义色，确保浅色/深色/毛玻璃材质下对比度一致。
    static let appText = Color.primary

    /// 选中行正文色：蓝色高亮时用白色，普通行保持系统语义正文色。
    static func rowText(emphasized: Bool) -> Color {
        emphasized ? .white : .primary
    }

    /// 选中行次要信息色，与正文保持清晰层级。
    static func rowSecondaryText(emphasized: Bool) -> Color {
        emphasized ? Color.white.opacity(0.85) : Color.secondary
    }
}
