import Foundation

// Hongguo sends textual shortcodes. Use the closest system emoji for app-specific reactions.
enum DanmakuText {
    private static let reactions = [
        "笑哭": "😂", "大笑": "😆", "笑": "😄", "爽": "😆", "微笑": "🙂", "呲牙": "😁", "偷笑": "🤭",
        "捂脸": "🤦", "害羞": "😊", "调皮": "😜", "爱慕": "😍", "色": "😍", "酷": "😎", "白眼": "🙄",
        "抠鼻": "🤨", "鄙视": "😒", "思考": "🤔", "什么": "🤔", "惊讶": "😲", "惊呆": "😲", "震惊": "😱",
        "恐惧": "😨", "石化": "🗿", "探究": "🤔", "盯": "👀", "尴尬": "😅", "尬笑": "😅", "汗": "😅",
        "奸笑": "😏", "闭嘴": "🤐", "嘘": "🤫", "困": "😴", "睡": "😴", "哈欠": "🥱", "流泪": "😢",
        "快哭了": "😢", "大哭": "😭", "哭": "😭", "委屈": "🥺", "可怜": "🥺", "没看够": "🥺", "抓狂": "😫",
        "发怒": "😡", "怒": "😠", "撇嘴": "😕", "吐": "🤮", "打脸": "🤦", "灵光一闪": "💡", "赞": "👍",
        "强": "👍", "给力": "👍", "弱": "👎", "鼓掌": "👏", "ok": "👌", "胜利": "✌️", "耶": "✌️",
        "奋斗": "💪", "加油": "💪", "威武": "💪", "抱抱": "🤗", "比心": "🫰", "心": "❤️", "爱心": "❤️",
        "送花": "🌹", "玫瑰": "🌹", "鲜花": "💐", "钱": "💰", "马上有福": "🧧", "狗头": "🐶", "doge": "🐶",
        "懂了": "💡", "伤心": "💔", "吃瓜": "🍉", "求爆更": "🙏", "舔屏": "😋", "送心": "🫶", "飞吻": "😘",
        "捂臉": "🤦", "笑着哭": "😂", "破涕为笑": "😂", "泪奔": "😭", "泣不成声": "😭", "捂嘴笑": "🤭",
        "看": "👀", "暗中观察": "👀", "机智": "😏", "大金牙": "😁", "灵机一动": "💡", "凝视": "👀",
        "震撼": "😱", "发呆": "😶", "憨笑": "😄", "耍酷": "😎", "愣住": "😳", "晕": "😵", "吐血": "🤮",
        "赞同": "👍", "点赞": "👍", "666": "🤙", "抱拳": "🙏", "裂开": "🫠", "捂眼": "🫣", "比心心": "🫶",
        "催更": "⏰", "求更新": "🙏", "爱了": "🥰", "吃惊": "😲", "亲亲": "😘", "心碎": "💔", "惊喜": "🤩",
        "你细品": "🧐", "做鬼脸": "😜", "学会了": "💡", "敬礼": "🫡", "赶稿中": "✍️", "重拳出击": "👊",
        "顶帖": "👍", "饱了": "😋", "摸鱼": "🐟", "码字中": "✍️", "加更": "🔥", "爆更": "🔥", "撒花": "🎉",
        "求加更": "🙏", "打卡": "✅", "追更": "🏃", "蹲更新": "⏳", "蹲后续": "⏳", "前排": "🙋", "沙发": "🛋️",
        "看哭了": "😭", "绝绝子": "👍", "好看": "🤩", "五星好评": "🌟", "送礼物": "🎁", "打赏": "💰",
        "码住": "🔖", "收藏": "🔖", "收藏了": "🔖", "插眼": "👀", "蹲一个": "⏳", "求置顶": "📌"
    ]

    private static let names: [String: String] = {
        let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = Bundle.main.url(forResource: "Emoji", withExtension: "json") ?? source.appending(path: "Resources/Emoji.json")
        do { return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file)) }
        catch {
            Diagnostics.record("danmaku.emoji.failed", error: error)
            return [:]
        }
    }()

    static func expand(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard line.contains("[") || line.contains("［") else { return line }
        return line.replacing(/[\[［]([^\[\]［］]{1,80})[\]］]/) { match in
            let token = match.1.trimmingCharacters(in: .whitespaces).lowercased()
            return reactions[token] ?? names[token] ?? String(match.0)
        }
    }
}
