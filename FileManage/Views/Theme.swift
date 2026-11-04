import SwiftUI

extension Color {
    /// 全局正文颜色：浅色模式 #333，深色模式下相应提亮。
    /// 由窗口根视图统一注入，正文与图标默认都使用它，局部仍可覆盖为 .secondary 等层级色。
    static let appText = Color("TextPrimary")
}
