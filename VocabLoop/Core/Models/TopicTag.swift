import Foundation

/// Chinese display names for the topic tags the content packs carry.
///
/// The tag set is fixed and shared by every language; its source of truth is
/// `content/enrich/topics.json`, which `scripts/seeds.py enrich` validates against.
/// A tag that is not listed here (a user label, say) is shown as written.
public enum TopicTag {
    public static let displayNames: [String: String] = [
        "business": "职场商务",
        "finance": "金融理财",
        "law-politics": "法律政治",
        "society-media": "社会新闻",
        "tech": "科技数码",
        "science-nature": "自然科学",
        "travel": "旅行出行",
        "food-drink": "餐饮美食",
        "health": "健康身体",
        "home": "居家生活",
        "shopping-style": "购物穿搭",
        "people-relationships": "人际情感",
        "culture-arts": "文化艺术",
        "sport-leisure": "运动休闲",
        "education": "教育学术",
        "ideas-communication": "观点表达",
        "time-quantity": "时间度量",
        "function-words": "功能词",
    ]

    public static func displayName(_ tag: String) -> String {
        displayNames[tag] ?? tag
    }
}
