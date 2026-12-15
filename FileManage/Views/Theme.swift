import SwiftUI

extension Color {
    /// 全局正文颜色：浅色模式 #333，深色模式下相应提亮。
    /// 由窗口根视图统一注入，正文与图标默认都使用它，局部仍可覆盖为 .secondary 等层级色。
    static let appText = Color("TextPrimary")

    /// 选中行正文色：蓝色高亮时用白色，普通行保持全局正文色。
    static func rowText(emphasized: Bool) -> Color {
        emphasized ? .white : .appText
    }

    /// 选中行次要信息色，与正文保持层级差异。
    static func rowSecondaryText(emphasized: Bool) -> Color {
        emphasized ? Color.white.opacity(0.85) : Color.appText.opacity(0.5)
    }
}
