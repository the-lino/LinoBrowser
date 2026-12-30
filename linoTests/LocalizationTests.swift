import Foundation
@testable import Lino
import Testing

struct LocalizationTests {
    @Test func resolvesEnglishAndSimplifiedChineseStrings() {
        let en = Locale(identifier: "en")
        let zhHans = Locale(identifier: "zh-Hans")

        #expect(L10n.string("General", locale: en) == "General")
        #expect(L10n.string("Follow System", locale: en) == "Follow System")
        #expect(L10n.format("Search on %@", locale: en, "Google") == "Search on Google")

        #expect(L10n.string("General", locale: zhHans) == "通用")
        #expect(L10n.string("Follow System", locale: zhHans) == "跟随系统")
        #expect(L10n.format("Search on %@", locale: zhHans, "Google") == "在 Google 上搜索")

        #expect(L10n.string("Welcome to Lino", locale: en) == "Welcome to Lino")
        #expect(L10n.string("Welcome to Lino", locale: zhHans) == "欢迎使用 Lino")
        #expect(L10n.string("Start Browsing", locale: zhHans) == "开始浏览")
        #expect(L10n.string("New Space per browser", locale: zhHans) == "各自新建 Space")
        #expect(L10n.string("Memory mode", locale: zhHans) == "内存模式")
        #expect(L10n.string("Keep More Tabs", locale: zhHans) == "多标签优先")
        #expect(L10n.string("Keep Site Active", locale: zhHans) == "保持此网站始终活跃")
        #expect(L10n.string("Always active sites", locale: zhHans) == "始终保持活跃的网站")
        #expect(L10n.string("Theme color", locale: en) == "Theme color")
        #expect(L10n.string("Theme color", locale: zhHans) == "主题颜色")
        #expect(L10n.string("Custom color", locale: zhHans) == "自定义颜色")
        #expect(L10n.string("Ocean", locale: zhHans) == "海洋蓝")
        #expect(L10n.string("Import Browser Data", locale: en) == "Import Browser Data")
        #expect(L10n.string("Import Browser Data", locale: zhHans) == "导入浏览器数据")
        #expect(L10n.string("Bookmarks & History", locale: zhHans) == "书签与历史记录")
        #expect(L10n.string("Import CSV", locale: zhHans) == "导入 CSV")
        #expect(L10n.string("Import from Browser...", locale: zhHans) == "从其他浏览器导入...")
        #expect(L10n.format("%lld+ history found", locale: zhHans, 5000) == "发现 5,000+ 条历史")
    }
}
