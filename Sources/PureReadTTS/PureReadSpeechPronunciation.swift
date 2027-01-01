import Foundation
import PureReadModels

// MARK: - 纠音条目与分级纠音引擎

/// 单条读音替换规则（供手动规则、AI 读音、全书继承读音与内置词典共用）。
public struct PureReadPronunciationEntry: Equatable, Hashable, Sendable {
    public let original: String
    public let replacement: String
    public let isRegex: Bool

    public init(original: String, replacement: String, isRegex: Bool = false) {
        self.original = original
        self.replacement = replacement
        self.isRegex = isRegex
    }
}

/// 听书专用发声文本规范化（仅作用于送给 TTS 的文本，绝不修改展示文本与原文偏移）：
/// - 剔除爬虫/防盗正文里常见的零宽字符与软连字符，避免拆断多音字词边界；
/// - 清理会被 TTS 念成"黑色菱形/星号"的装饰符号；
/// - 剥离会导致 Edge TTS / Apple 语音插入生硬空拍的引号与书名/方头括号（`『』`、`「」`、`“”`、`‘’`、`"`、`《》`、`〈〉`、`【】`、`〖〗`），同时妥善保留英文缩写撇号与相邻引语断句；
/// - 规范化 `...` / `---` / 重复标点，并将中文分句间显著空白及章节标题空白转为自然换气逗号。
public enum PureReadSpeechTextNormalizer {
    private static let invisibleScalars: Set<UInt32> = [
        0x200B, // ZERO WIDTH SPACE
        0x200C, // ZERO WIDTH NON-JOINER
        0x200D, // ZERO WIDTH JOINER
        0x2060, // WORD JOINER
        0xFEFF, // BOM / ZERO WIDTH NO-BREAK SPACE
        0x00AD  // SOFT HYPHEN
    ]

    private static let decorativeOrnamentSet = Set<UnicodeScalar>(
        "★☆◆◇■□●○▲△▼▽◢◣◤◥✦✧✩✪✫✬✭✮✯❖❥❧❦❀✿❁✾✽❃❊❋☀☁☂☃☄☉☊☋☌☍☏☐☑☒☓☔☕•·".unicodeScalars
            .filter { $0.value != 0x00B7 } // 保留外文人名间隔号 ·（如 约翰·史密斯）
    )

    private static let chapterHeaderRegex = try? NSRegularExpression(
        pattern: #"(第[零〇○一二三四五六七八九十百千万0-9]+[章节回卷集部篇])([ \t\u3000]+)(?=[\u4E00-\u9FFFA-Za-z0-9“「『《])"#
    )
    /// 句首方头括号标签（如 `【系统提示】恭喜宿主`）在剥离括号前补自然逗号停顿，避免与后文粘连。
    private static let leadingTagBracketRegex = try? NSRegularExpression(
        pattern: #"^\s*[【〖]([^】〗]{1,18})[】〗]\s*(?=[\u4E00-\u9FFFA-Za-z0-9])"#
    )
    /// 紧邻两段无标点引语（如 `“走吧”“好”`）之间补逗号，避免去引号后粘成一词。
    private static let adjacentQuotesRegex = try? NSRegularExpression(
        pattern: #"([”」』"'])\s*([“「『"])"#
    )
    /// 段首无内部标点的短对话紧跟说话人标签（如 `“我来了”他说道`）补逗号，不伤及 `“砰”的一声` / `“玄铁令”仔细端详`。
    private static let unpunctuatedLeadingDialogueRegex = try? NSRegularExpression(
        pattern: #"^\s*[“「『"]([^”」』"。\n！？!?，,；;：:…—]{2,30})[”」』"]\s*(?=(?:他|她|它|我|你|众人)[\u4E00-\u9FFF]{0,4}(?:说道|笑道|问道|喝道|喊道|答道|低语|冷笑道|沉声道|道|说|问|喊))"#
    )
    private static let asciiEllipsisRegex = try? NSRegularExpression(pattern: #"\.{3,}"#)
    private static let unicodeEllipsisRunRegex = try? NSRegularExpression(pattern: #"…{3,}"#)
    private static let asciiDashRunRegex = try? NSRegularExpression(pattern: #"-{2,}"#)
    private static let emDashRunRegex = try? NSRegularExpression(pattern: #"—{3,}"#)
    private static let tildeRunRegex = try? NSRegularExpression(pattern: #"[~～]{2,}"#)
    private static let symbolDividerRegex = try? NSRegularExpression(pattern: #"[*＊=_#]{2,}"#)
    private static let dupPeriodRegex = try? NSRegularExpression(pattern: #"。{2,}"#)
    private static let dupCommaRegex = try? NSRegularExpression(pattern: #"，{2,}"#)
    private static let dupEnumCommaRegex = try? NSRegularExpression(pattern: #"、{2,}"#)
    private static let dupSemicolonRegex = try? NSRegularExpression(pattern: #"；{2,}"#)
    private static let dupColonRegex = try? NSRegularExpression(pattern: #"：{2,}"#)
    /// 去引号后可能产生的冗余标点组合（如 `“这怎么可能？”，愣住了` -> `这怎么可能？，愣住了` -> `这怎么可能？愣住了`）。
    private static let endPunctFollowedByPauseRegex = try? NSRegularExpression(pattern: #"([。！？!?])[，,、。]+"#)
    private static let spaceAroundCJKPunctRegex = try? NSRegularExpression(pattern: #"[ \t]+([，。！？；：、……——])|([，。！？；：、……——])[ \t]+"#)
    /// 中文字与引号/书名号/方头括号之间的多余空白，避免剥离括号后残留空格停顿。
    private static let spaceAdjacentToCJKWrapperRegex = try? NSRegularExpression(
        pattern: #"(?<=[\u4E00-\u9FFF])[ \t]+(?=[“”‘’「」『』《》〈〉【】〖〗])|(?<=[“”‘’「」『』《》〈〉【】〖〗])[ \t]+(?=[\u4E00-\u9FFF])"#
    )

    public static func normalizeForSpeech(_ text: String) -> String {
        guard !text.isEmpty else { return text }

        // 1. 剥离零宽字符与装饰符号（保留外文人名中点 `·`）
        var cleaned = String()
        cleaned.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            if invisibleScalars.contains(scalar.value) { continue }
            if decorativeOrnamentSet.contains(scalar) {
                cleaned.append(" ")
                continue
            }
            cleaned.append(Character(scalar))
        }

        // 2. 在去引号前处理需要保留停顿语义的少数特殊引语边界
        cleaned = replace(cleaned, regex: leadingTagBracketRegex, with: "$1，")
        cleaned = replace(cleaned, regex: unpunctuatedLeadingDialogueRegex, with: "$1，")
        cleaned = replace(cleaned, regex: adjacentQuotesRegex, with: "，")

        // 3. 剥离引号与书名/方头括号（消除 Edge / Apple TTS 在 `『』`、`「」`、`“”`、`【】` 处插入的生硬空拍）
        cleaned = replace(cleaned, regex: spaceAdjacentToCJKWrapperRegex, with: "")
        cleaned = stripSpeechPauseWrappers(cleaned)

        // 4. 规范化省略号、破折号、波浪号与重复/冲突中文标点
        cleaned = replace(cleaned, regex: asciiEllipsisRegex, with: "……")
        cleaned = replace(cleaned, regex: unicodeEllipsisRunRegex, with: "……")
        cleaned = replace(cleaned, regex: asciiDashRunRegex, with: "——")
        cleaned = replace(cleaned, regex: emDashRunRegex, with: "——")
        cleaned = replace(cleaned, regex: tildeRunRegex, with: "～")
        cleaned = replace(cleaned, regex: symbolDividerRegex, with: " ")
        cleaned = replace(cleaned, regex: dupPeriodRegex, with: "。")
        cleaned = replace(cleaned, regex: dupCommaRegex, with: "，")
        cleaned = replace(cleaned, regex: dupEnumCommaRegex, with: "、")
        cleaned = replace(cleaned, regex: dupSemicolonRegex, with: "；")
        cleaned = replace(cleaned, regex: dupColonRegex, with: "：")
        cleaned = replace(cleaned, regex: endPunctFollowedByPauseRegex, with: "$1")
        cleaned = replace(cleaned, regex: spaceAroundCJKPunctRegex, with: "$1$2")

        // 5. 章节标题序号与正文标题间补逗号停顿（如“第一章 风起云涌” -> “第一章，风起云涌”）
        cleaned = replace(cleaned, regex: chapterHeaderRegex, with: "$1，")

        // 6. 将中文字句间的显著空白转为自然换气逗号，避免无标点空格句被 TTS 连成一团
        cleaned = convertCJKClauseSpacesToCommas(cleaned)

        // 7. 清理句首悬空的残留子句标点（避免切段后句首出现孤立逗号/顿号）
        var trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = trimmed.first, "，,、；;".contains(first) {
            trimmed.removeFirst()
            trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    private static let strippedWrapperScalars: Set<UInt32> = [
        0x201C, // “
        0x201D, // ”
        0x300C, // 「
        0x300D, // 」
        0x300E, // 『
        0x300F, // 』
        0x0022, // "
        0x300A, // 《
        0x300B, // 》
        0x3008, // 〈
        0x3009, // 〉
        0x3010, // 【
        0x3011, // 】
        0x3016, // 〖
        0x3017  // 〗
    ]

    private static func isASCIILetterChar(_ ch: Character) -> Bool {
        guard let s = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        return (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value)
    }

    private static func stripSpeechPauseWrappers(_ text: String) -> String {
        let chars = Array(text)
        var out = String()
        out.reserveCapacity(text.count)
        for i in 0..<chars.count {
            let ch = chars[i]
            if ch == "‘" || ch == "’" {
                // 英文缩写撇号（如 don’t / John’s）保留为 ASCII `'`，其余中文单引号剥离
                let prevASCII = i > 0 && isASCIILetterChar(chars[i - 1])
                let nextASCII = i + 1 < chars.count && isASCIILetterChar(chars[i + 1])
                if ch == "’" && prevASCII && nextASCII {
                    out.append("'")
                }
                continue
            }
            if let s = ch.unicodeScalars.first, ch.unicodeScalars.count == 1,
               strippedWrapperScalars.contains(s.value) {
                continue
            }
            out.append(ch)
        }
        return out
    }

    private static func replace(_ source: String, regex: NSRegularExpression?, with template: String) -> String {
        guard let regex else { return source }
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        return regex.stringByReplacingMatches(in: source, range: range, withTemplate: template)
    }

    private static func isCJKScalar(_ scalar: UnicodeScalar) -> Bool {
        (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
    }

    private static func isCJKChar(_ ch: Character) -> Bool {
        ch.unicodeScalars.first.map(isCJKScalar) ?? false
    }

    private static func convertCJKClauseSpacesToCommas(_ text: String) -> String {
        let chars = Array(text)
        guard chars.count >= 5 else { return text }
        var output = String()
        output.reserveCapacity(text.count)

        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == " " || ch == "\t" || ch == "\u{3000}" {
                var j = i
                var hasWideOrMulti = false
                while j < chars.count && (chars[j] == " " || chars[j] == "\t" || chars[j] == "\u{3000}") {
                    if chars[j] == "\u{3000}" { hasWideOrMulti = true }
                    j += 1
                }
                if j - i >= 2 { hasWideOrMulti = true }

                let prevIsCJK = i > 0 && isCJKChar(chars[i - 1])
                let nextIsCJK = j < chars.count && isCJKChar(chars[j])
                if prevIsCJK && nextIsCJK {
                    // 统计空白前后的连续汉字长度，避免把“张 三”拆出逗号
                    var leftCJK = 0
                    var l = i - 1
                    while l >= 0 && isCJKChar(chars[l]) {
                        leftCJK += 1
                        l -= 1
                    }
                    var rightCJK = 0
                    var r = j
                    while r < chars.count && isCJKChar(chars[r]) {
                        rightCJK += 1
                        r += 1
                    }
                    if (hasWideOrMulti && leftCJK >= 2 && rightCJK >= 2)
                        || (leftCJK >= 4 && rightCJK >= 4) {
                        output.append("，")
                        i = j
                        continue
                    }
                }
                // 普通英文/混排空白折叠为单个空格
                output.append(" ")
                i = j
                continue
            }
            output.append(ch)
            i += 1
        }
        return output
    }
}

/// 零歧义精选中文网文/历史/仙侠高频多音字内置词典：
/// - 仅收录 Edge TTS / Apple 系统语音极易读错且无上下文歧义的复姓、历史地名、古官职、玄幻专词与经典成语；
/// - 每条替换词均经 ICU 拼音逐字校验声调与读音完全一致，避免破坏原词内其余多音字；
/// - 附带少量防误伤恒等保护词（如“不单于”保护“不单于此”不被“单于”误替）。
public enum PureReadBuiltInPolyphoneLexicon {
    public struct VerifiedItem: Equatable, Hashable, Sendable {
        public let word: String
        public let replacement: String
        public let reading: String

        public init(word: String, replacement: String, reading: String) {
            self.word = word
            self.replacement = replacement
            self.reading = reading
        }
    }

    /// 供自动校验测试与纠音引擎共用的全量词表（均保证 `word.count == replacement.count`）。
    public static let verifiedItems: [VerifiedItem] = [
        // 防误伤恒等保护词（单趟最长匹配优先锁住例外搭配）
        VerifiedItem(word: "不单于", replacement: "不单于", reading: "bù dān yú"),

        // 一、历史复姓、人名与古地名
        VerifiedItem(word: "尉迟", replacement: "玉池", reading: "yù chí"),
        VerifiedItem(word: "万俟", replacement: "墨齐", reading: "mò qí"),
        VerifiedItem(word: "澹台", replacement: "谈抬", reading: "tán tái"),
        VerifiedItem(word: "单于", replacement: "蝉于", reading: "chán yú"),
        VerifiedItem(word: "长孙", replacement: "掌孙", reading: "zhǎng sūn"),
        VerifiedItem(word: "令狐", replacement: "灵狐", reading: "líng hú"),
        VerifiedItem(word: "阿房宫", replacement: "婀旁宫", reading: "ē páng gōng"),
        VerifiedItem(word: "龟兹", replacement: "秋词", reading: "qiū cí"),
        VerifiedItem(word: "大月氏", replacement: "大肉支", reading: "dà ròu zhī"),
        VerifiedItem(word: "小月氏", replacement: "小肉支", reading: "xiǎo ròu zhī"),
        VerifiedItem(word: "月氏国", replacement: "肉支国", reading: "ròu zhī guó"),
        VerifiedItem(word: "月氏人", replacement: "肉支人", reading: "ròu zhī rén"),
        VerifiedItem(word: "月氏王", replacement: "肉支王", reading: "ròu zhī wáng"),
        VerifiedItem(word: "吐谷浑", replacement: "土玉魂", reading: "tǔ yù hún"),
        VerifiedItem(word: "吐蕃", replacement: "土波", reading: "tǔ bō"),
        VerifiedItem(word: "冒顿", replacement: "莫毒", reading: "mò dú"),
        VerifiedItem(word: "身毒国", replacement: "渊毒国", reading: "yuān dú guó"),
        VerifiedItem(word: "大宛国", replacement: "大渊国", reading: "dà yuān guó"),
        VerifiedItem(word: "大宛马", replacement: "大渊马", reading: "dà yuān mǎ"),
        VerifiedItem(word: "番禺", replacement: "潘于", reading: "pān yú"),
        VerifiedItem(word: "高句丽", replacement: "高沟梨", reading: "gāo gōu lí"),
        VerifiedItem(word: "天台山", replacement: "天胎山", reading: "tiān tāi shān"),
        VerifiedItem(word: "天台宗", replacement: "天胎宗", reading: "tiān tāi zōng"),
        VerifiedItem(word: "天台县", replacement: "天胎县", reading: "tiān tāi xiàn"),
        VerifiedItem(word: "台州", replacement: "胎州", reading: "tāi zhōu"),
        VerifiedItem(word: "会稽", replacement: "快机", reading: "kuài jī"),
        VerifiedItem(word: "曲阜", replacement: "驱赴", reading: "qū fù"),
        VerifiedItem(word: "渑池", replacement: "免池", reading: "miǎn chí"),
        VerifiedItem(word: "皋陶", replacement: "高摇", reading: "gāo yáo"),
        VerifiedItem(word: "郦食其", replacement: "利异机", reading: "lì yì jī"),
        VerifiedItem(word: "审食其", replacement: "审异机", reading: "shěn yì jī"),
        VerifiedItem(word: "樊於期", replacement: "樊乌期", reading: "fán wū qī"),
        VerifiedItem(word: "可汗", replacement: "克寒", reading: "kè hán"),
        VerifiedItem(word: "秘鲁", replacement: "必鲁", reading: "bì lǔ"),
        VerifiedItem(word: "蚌埠", replacement: "蹦步", reading: "bèng bù"),
        VerifiedItem(word: "歙县", replacement: "设县", reading: "shè xiàn"),
        VerifiedItem(word: "蔚县", replacement: "玉县", reading: "yù xiàn"),
        VerifiedItem(word: "浚县", replacement: "训县", reading: "xùn xiàn"),
        VerifiedItem(word: "单县", replacement: "善县", reading: "shàn xiàn"),
        VerifiedItem(word: "洪洞县", replacement: "洪同县", reading: "hóng tóng xiàn"),
        VerifiedItem(word: "阿胶", replacement: "婀胶", reading: "ē jiāo"),
        VerifiedItem(word: "长乐宫", replacement: "常乐宫", reading: "cháng lè gōng"),
        VerifiedItem(word: "长乐未央", replacement: "常乐未央", reading: "cháng lè wèi yāng"),

        // 二、古代官职与称谓
        VerifiedItem(word: "校尉", replacement: "笑位", reading: "xiào wèi"),
        VerifiedItem(word: "都尉", replacement: "督位", reading: "dū wèi"),
        VerifiedItem(word: "太尉", replacement: "太位", reading: "tài wèi"),
        VerifiedItem(word: "廷尉", replacement: "廷位", reading: "tíng wèi"),
        VerifiedItem(word: "裨将", replacement: "皮匠", reading: "pí jiàng"),
        VerifiedItem(word: "参将", replacement: "餐匠", reading: "cān jiàng"),
        VerifiedItem(word: "给事中", replacement: "己事中", reading: "jǐ shì zhōng"),
        VerifiedItem(word: "长史", replacement: "掌史", reading: "zhǎng shǐ"),
        VerifiedItem(word: "长公主", replacement: "掌公主", reading: "zhǎng gōng zhǔ"),
        VerifiedItem(word: "长公子", replacement: "掌公子", reading: "zhǎng gōng zǐ"),
        VerifiedItem(word: "解元", replacement: "戒元", reading: "jiè yuán"),

        // 三、玄幻 / 仙侠 / 武侠 / 古风高频易错词
        VerifiedItem(word: "重瞳", replacement: "崇瞳", reading: "chóng tóng"),
        VerifiedItem(word: "重明鸟", replacement: "崇明鸟", reading: "chóng míng niǎo"),
        VerifiedItem(word: "重楼", replacement: "崇楼", reading: "chóng lóu"),
        VerifiedItem(word: "重铸", replacement: "崇铸", reading: "chóng zhù"),
        VerifiedItem(word: "重塑", replacement: "崇塑", reading: "chóng sù"),
        VerifiedItem(word: "重聚", replacement: "崇聚", reading: "chóng jù"),
        VerifiedItem(word: "重凝", replacement: "崇凝", reading: "chóng níng"),
        VerifiedItem(word: "重燃", replacement: "崇燃", reading: "chóng rán"),
        VerifiedItem(word: "道行高深", replacement: "道恒高深", reading: "dào héng gāo shēn"),
        VerifiedItem(word: "道行深厚", replacement: "道恒深厚", reading: "dào héng shēn hòu"),
        VerifiedItem(word: "道行浅薄", replacement: "道恒浅博", reading: "dào héng qiǎn bó"),
        VerifiedItem(word: "一身道行", replacement: "一身道恒", reading: "yī shēn dào héng"),
        VerifiedItem(word: "多年道行", replacement: "多年道恒", reading: "duō nián dào héng"),
        VerifiedItem(word: "百年道行", replacement: "百年道恒", reading: "bǎi nián dào héng"),
        VerifiedItem(word: "千年道行", replacement: "千年道恒", reading: "qiān nián dào héng"),
        VerifiedItem(word: "万年道行", replacement: "万年道恒", reading: "wàn nián dào héng"),
        VerifiedItem(word: "道行尽废", replacement: "道恒进废", reading: "dào héng jìn fèi"),
        VerifiedItem(word: "道行大进", replacement: "道恒大进", reading: "dào héng dà jìn"),
        VerifiedItem(word: "道行精进", replacement: "道恒精进", reading: "dào héng jīng jìn"),
        VerifiedItem(word: "大藏经", replacement: "大葬经", reading: "dà zàng jīng"),
        VerifiedItem(word: "神藏境", replacement: "神葬境", reading: "shén zàng jìng"),
        VerifiedItem(word: "秘藏境", replacement: "秘葬境", reading: "mì zàng jìng"),
        VerifiedItem(word: "三藏法师", replacement: "三葬法师", reading: "sān zàng fǎ shī"),
        VerifiedItem(word: "唐三藏", replacement: "唐三葬", reading: "táng sān zàng"),
        VerifiedItem(word: "血泊", replacement: "血坡", reading: "xuè pō"),
        VerifiedItem(word: "殷红", replacement: "烟红", reading: "yān hóng"),
        VerifiedItem(word: "绿林好汉", replacement: "陆林好汉", reading: "lù lín hǎo hàn"),
        VerifiedItem(word: "绿林豪杰", replacement: "陆林豪杰", reading: "lù lín háo jié"),
        VerifiedItem(word: "绿林大盗", replacement: "陆林大盗", reading: "lù lín dà dào"),
        VerifiedItem(word: "绿林中人", replacement: "陆林中人", reading: "lù lín zhōng rén"),
        VerifiedItem(word: "星宿", replacement: "星秀", reading: "xīng xiù"),
        VerifiedItem(word: "二十八宿", replacement: "二十八秀", reading: "èr shí bā xiù"),
        VerifiedItem(word: "屏息", replacement: "丙息", reading: "bǐng xī"),
        VerifiedItem(word: "屏气", replacement: "丙气", reading: "bǐng qì"),
        VerifiedItem(word: "屏退", replacement: "丙退", reading: "bǐng tuì"),
        VerifiedItem(word: "颤栗", replacement: "战栗", reading: "zhàn lì"),
        VerifiedItem(word: "寒颤", replacement: "寒战", reading: "hán zhàn"),
        VerifiedItem(word: "游说", replacement: "游税", reading: "yóu shuì"),
        VerifiedItem(word: "说客", replacement: "税客", reading: "shuì kè"),
        VerifiedItem(word: "炮烙", replacement: "袍洛", reading: "páo luò"),
        VerifiedItem(word: "炮制", replacement: "袍制", reading: "páo zhì"),
        VerifiedItem(word: "如法炮制", replacement: "如法袍制", reading: "rú fǎ páo zhì"),
        VerifiedItem(word: "扁舟", replacement: "偏舟", reading: "piān zhōu"),
        VerifiedItem(word: "弱冠", replacement: "弱贯", reading: "ruò guàn"),
        VerifiedItem(word: "及冠", replacement: "及贯", reading: "jí guàn"),
        VerifiedItem(word: "冠礼", replacement: "贯礼", reading: "guàn lǐ"),
        VerifiedItem(word: "冠绝", replacement: "贯绝", reading: "guàn jué"),
        VerifiedItem(word: "勇冠三军", replacement: "勇贯三军", reading: "yǒng guàn sān jūn"),
        VerifiedItem(word: "名冠天下", replacement: "名贯天下", reading: "míng guàn tiān xià"),
        VerifiedItem(word: "金创药", replacement: "金窗药", reading: "jīn chuāng yào"),
        VerifiedItem(word: "遭到重创", replacement: "遭到众窗", reading: "zāo dào zhòng chuāng"),
        VerifiedItem(word: "身受重创", replacement: "身受众窗", reading: "shēn shòu zhòng chuāng"),
        VerifiedItem(word: "深受重创", replacement: "深受众窗", reading: "shēn shòu zhòng chuāng"),
        VerifiedItem(word: "受了重创", replacement: "受了众窗", reading: "shòu le zhòng chuāng"),
        VerifiedItem(word: "强劲", replacement: "强静", reading: "qiáng jìng"),
        VerifiedItem(word: "苍劲", replacement: "苍静", reading: "cāng jìng"),
        VerifiedItem(word: "刚劲", replacement: "刚静", reading: "gāng jìng"),
        VerifiedItem(word: "雄劲", replacement: "雄静", reading: "xióng jìng"),
        VerifiedItem(word: "劲敌", replacement: "静敌", reading: "jìng dí"),
        VerifiedItem(word: "劲旅", replacement: "静旅", reading: "jìng lǚ"),
        VerifiedItem(word: "劲风", replacement: "静风", reading: "jìng fēng"),
        VerifiedItem(word: "疾风劲草", replacement: "疾风静草", reading: "jí fēng jìng cǎo"),
        VerifiedItem(word: "勾当", replacement: "够荡", reading: "gòu dàng"),
        VerifiedItem(word: "钦差", replacement: "钦拆", reading: "qīn chāi"),
        VerifiedItem(word: "差遣", replacement: "拆遣", reading: "chāi qiǎn"),
        VerifiedItem(word: "官差", replacement: "官拆", reading: "guān chāi"),
        VerifiedItem(word: "差役", replacement: "拆役", reading: "chāi yì"),
        VerifiedItem(word: "当差", replacement: "当拆", reading: "dāng chāi"),
        VerifiedItem(word: "解差", replacement: "戒拆", reading: "jiè chāi"),
        VerifiedItem(word: "押解", replacement: "押戒", reading: "yā jiè"),
        VerifiedItem(word: "解送", replacement: "戒送", reading: "jiè sòng"),
        VerifiedItem(word: "起解", replacement: "起戒", reading: "qǐ jiè"),
        VerifiedItem(word: "没有着落", replacement: "没有卓落", reading: "méi yǒu zhuó luò"),
        VerifiedItem(word: "有了着落", replacement: "有了卓落", reading: "yǒu le zhuó luò"),
        VerifiedItem(word: "毫无着落", replacement: "毫无卓落", reading: "háo wú zhuó luò"),
        VerifiedItem(word: "尚无着落", replacement: "尚无卓落", reading: "shàng wú zhuó luò"),
        VerifiedItem(word: "衣着", replacement: "衣卓", reading: "yī zhuó"),
        VerifiedItem(word: "沉着冷静", replacement: "沉卓冷静", reading: "chén zhuó lěng jìng"),
        VerifiedItem(word: "沉着应对", replacement: "沉卓映对", reading: "chén zhuó yìng duì"),
        VerifiedItem(word: "做女红", replacement: "做女工", reading: "zuò nǚ gōng"),
        VerifiedItem(word: "绣女红", replacement: "绣女工", reading: "xiù nǚ gōng"),
        VerifiedItem(word: "学女红", replacement: "学女工", reading: "xué nǚ gōng"),
        VerifiedItem(word: "精于女红", replacement: "精于女工", reading: "jīng yú nǚ gōng"),
        VerifiedItem(word: "供奉", replacement: "共奉", reading: "gòng fèng"),
        VerifiedItem(word: "供品", replacement: "共品", reading: "gòng pǐn"),
        VerifiedItem(word: "供桌", replacement: "共桌", reading: "gòng zhuō"),
        VerifiedItem(word: "口供", replacement: "口共", reading: "kǒu gòng"),
        VerifiedItem(word: "招供", replacement: "招共", reading: "zhāo gòng"),
        VerifiedItem(word: "补给", replacement: "补己", reading: "bǔ jǐ"),
        VerifiedItem(word: "给养", replacement: "己养", reading: "jǐ yǎng"),
        VerifiedItem(word: "供给", replacement: "供己", reading: "gōng jǐ"),
        VerifiedItem(word: "刻薄", replacement: "刻博", reading: "kè bó"),
        VerifiedItem(word: "单薄", replacement: "单博", reading: "dān bó"),
        VerifiedItem(word: "浅薄", replacement: "浅博", reading: "qiǎn bó"),
        VerifiedItem(word: "厚此薄彼", replacement: "厚此博彼", reading: "hòu cǐ bó bǐ"),
        VerifiedItem(word: "妄自菲薄", replacement: "妄自匪博", reading: "wàng zì fěi bó"),
        VerifiedItem(word: "如履薄冰", replacement: "如履博冰", reading: "rú lǚ bó bīng"),
        VerifiedItem(word: "厚积薄发", replacement: "厚积博发", reading: "hòu jī bó fā"),
        VerifiedItem(word: "日薄西山", replacement: "日博西山", reading: "rì bó xī shān"),
        VerifiedItem(word: "煞白", replacement: "霎白", reading: "shà bái"),
        VerifiedItem(word: "煞气", replacement: "霎气", reading: "shà qì"),
        VerifiedItem(word: "凶煞", replacement: "凶霎", reading: "xiōng shà"),
        VerifiedItem(word: "血煞", replacement: "血霎", reading: "xuè shà"),
        VerifiedItem(word: "阴煞", replacement: "阴霎", reading: "yīn shà"),
        VerifiedItem(word: "地煞", replacement: "弟霎", reading: "dì shà"),
        VerifiedItem(word: "煞星", replacement: "霎星", reading: "shà xīng"),
        VerifiedItem(word: "煞神", replacement: "霎神", reading: "shà shén"),
        VerifiedItem(word: "天煞孤星", replacement: "天霎孤星", reading: "tiān shà gū xīng"),
        VerifiedItem(word: "大煞风景", replacement: "大霎风景", reading: "dà shà fēng jǐng"),
        VerifiedItem(word: "煞有介事", replacement: "霎有介事", reading: "shà yǒu jiè shì"),
        VerifiedItem(word: "煞费苦心", replacement: "霎费苦心", reading: "shà fèi kǔ xīn"),
        VerifiedItem(word: "弹指", replacement: "谈指", reading: "tán zhǐ"),
        VerifiedItem(word: "弹劾", replacement: "谈核", reading: "tán hé"),
        VerifiedItem(word: "忖度", replacement: "忖夺", reading: "cǔn duó"),
        VerifiedItem(word: "猜度", replacement: "猜夺", reading: "cāi duó"),
        VerifiedItem(word: "审时度势", replacement: "审时夺势", reading: "shěn shí duó shì"),
        VerifiedItem(word: "度德量力", replacement: "夺德亮力", reading: "duó dé liàng lì"),
        VerifiedItem(word: "以己度人", replacement: "以己夺人", reading: "yǐ jǐ duó rén"),
        VerifiedItem(word: "吐血", replacement: "兔血", reading: "tù xuè"),
        VerifiedItem(word: "拘泥", replacement: "拘腻", reading: "jū nì"),
        VerifiedItem(word: "泥古不化", replacement: "腻古不化", reading: "nì gǔ bù huà"),
        VerifiedItem(word: "倔强", replacement: "倔匠", reading: "jué jiàng"),
        VerifiedItem(word: "称职", replacement: "衬职", reading: "chèn zhí"),
        VerifiedItem(word: "匀称", replacement: "匀衬", reading: "yún chèn"),
        VerifiedItem(word: "投奔", replacement: "投笨", reading: "tóu bèn"),
        VerifiedItem(word: "直奔", replacement: "直笨", reading: "zhí bèn"),
        VerifiedItem(word: "折本", replacement: "蛇本", reading: "shé běn"),
        VerifiedItem(word: "折耗", replacement: "蛇耗", reading: "shé hào"),
        VerifiedItem(word: "削藩", replacement: "靴藩", reading: "xuē fān"),
        VerifiedItem(word: "削爵", replacement: "靴爵", reading: "xuē jué"),
        VerifiedItem(word: "削职", replacement: "靴职", reading: "xuē zhí"),
        VerifiedItem(word: "削铁如泥", replacement: "消铁如泥", reading: "xiāo tiě rú ní"),
        VerifiedItem(word: "应承", replacement: "映承", reading: "yìng chéng"),
        VerifiedItem(word: "应诺", replacement: "映诺", reading: "yìng nuò"),
        VerifiedItem(word: "臧否", replacement: "赃匹", reading: "zāng pǐ"),
        VerifiedItem(word: "否极泰来", replacement: "匹极泰来", reading: "pǐ jí tài lái"),
        VerifiedItem(word: "拾级而上", replacement: "设级而上", reading: "shè jí ér shàng"),
        VerifiedItem(word: "拾阶而上", replacement: "设阶而上", reading: "shè jiē ér shàng"),
        VerifiedItem(word: "曝晒", replacement: "瀑晒", reading: "pù shài"),
        VerifiedItem(word: "一曝十寒", replacement: "一瀑十寒", reading: "yī pù shí hán"),
        VerifiedItem(word: "一暴十寒", replacement: "一瀑十寒", reading: "yī pù shí hán"),
        VerifiedItem(word: "重荷", replacement: "众贺", reading: "zhòng hè"),

        // 四、经典四字成语（固定语境零误伤）
        VerifiedItem(word: "鲜为人知", replacement: "显唯人知", reading: "xiǎn wéi rén zhī"),
        VerifiedItem(word: "数见不鲜", replacement: "硕见不鲜", reading: "shuò jiàn bù xiān"),
        VerifiedItem(word: "数典忘祖", replacement: "暑典忘祖", reading: "shǔ diǎn wàng zǔ"),
        VerifiedItem(word: "数不胜数", replacement: "暑不胜暑", reading: "shǔ bù shèng shǔ"),
        VerifiedItem(word: "不可胜数", replacement: "不可胜暑", reading: "bù kě shèng shǔ"),
        VerifiedItem(word: "屈指可数", replacement: "屈指可暑", reading: "qū zhǐ kě shǔ"),
        VerifiedItem(word: "便宜行事", replacement: "辨宜行事", reading: "biàn yí xíng shì"),
        VerifiedItem(word: "自给自足", replacement: "自己自足", reading: "zì jǐ zì zú"),
        VerifiedItem(word: "家给人足", replacement: "家己人足", reading: "jiā jǐ rén zú"),
        VerifiedItem(word: "目不暇给", replacement: "目不暇己", reading: "mù bù xiá jǐ"),
        VerifiedItem(word: "荷枪实弹", replacement: "贺枪实弹", reading: "hè qiāng shí dàn"),
        VerifiedItem(word: "茅塞顿开", replacement: "茅涩顿开", reading: "máo sè dùn kāi"),
        VerifiedItem(word: "敷衍塞责", replacement: "敷衍涩责", reading: "fū yǎn sè zé"),
        VerifiedItem(word: "顿开茅塞", replacement: "顿开茅涩", reading: "dùn kāi máo sè"),
        VerifiedItem(word: "退避三舍", replacement: "退避三设", reading: "tuì bì sān shè"),
        VerifiedItem(word: "强词夺理", replacement: "抢词夺理", reading: "qiǎng cí duó lǐ"),
        VerifiedItem(word: "强人所难", replacement: "抢人所难", reading: "qiǎng rén suǒ nán"),
        VerifiedItem(word: "勉为其难", replacement: "勉唯其难", reading: "miǎn wéi qí nán"),
        VerifiedItem(word: "差强人意", replacement: "插强人意", reading: "chā qiáng rén yì"),
        VerifiedItem(word: "风尘仆仆", replacement: "风尘葡葡", reading: "fēng chén pú pú"),
        VerifiedItem(word: "前仆后继", replacement: "前扑后继", reading: "qián pū hòu jì"),
        VerifiedItem(word: "自怨自艾", replacement: "自怨自艺", reading: "zì yuàn zì yì"),
        VerifiedItem(word: "暴虎冯河", replacement: "暴虎凭河", reading: "bào hǔ píng hé"),
        VerifiedItem(word: "安步当车", replacement: "安步荡车", reading: "ān bù dàng chē"),
        VerifiedItem(word: "博闻强识", replacement: "博闻强志", reading: "bó wén qiáng zhì"),
        VerifiedItem(word: "一年半载", replacement: "一年半宰", reading: "yī nián bàn zǎi"),
        VerifiedItem(word: "千载难逢", replacement: "千宰难逢", reading: "qiān zǎi nán féng"),
        VerifiedItem(word: "三年五载", replacement: "三年五宰", reading: "sān nián wǔ zǎi"),
        VerifiedItem(word: "怨声载道", replacement: "怨声再道", reading: "yuàn shēng zài dào"),
        VerifiedItem(word: "心广体胖", replacement: "心广体盘", reading: "xīn guǎng tǐ pán"),
        VerifiedItem(word: "沐猴而冠", replacement: "沐猴而贯", reading: "mù hóu ér guàn"),
        VerifiedItem(word: "亲密无间", replacement: "亲密无见", reading: "qīn mì wú jiàn"),
        VerifiedItem(word: "反间计", replacement: "反见计", reading: "fǎn jiàn jì"),
        VerifiedItem(word: "黑白相间", replacement: "黑白相见", reading: "hēi bái xiāng jiàn"),
        VerifiedItem(word: "浑身解数", replacement: "浑身谢数", reading: "hún shēn xiè shù"),
        VerifiedItem(word: "曲意逢迎", replacement: "驱意逢迎", reading: "qū yì féng yíng"),
        VerifiedItem(word: "是非曲直", replacement: "是非驱直", reading: "shì fēi qū zhí"),
        VerifiedItem(word: "一哄而散", replacement: "一轰而散", reading: "yī hōng ér sàn"),
        VerifiedItem(word: "哄堂大笑", replacement: "轰堂大笑", reading: "hōng táng dà xiào"),
        VerifiedItem(word: "量体裁衣", replacement: "亮体裁衣", reading: "liàng tǐ cái yī"),
        VerifiedItem(word: "量力而行", replacement: "亮力而行", reading: "liàng lì ér xíng"),
        VerifiedItem(word: "不自量力", replacement: "不自亮力", reading: "bù zì liàng lì"),
        VerifiedItem(word: "量入为出", replacement: "亮入唯出", reading: "liàng rù wéi chū"),
        VerifiedItem(word: "应运而生", replacement: "映运而生", reading: "yìng yùn ér shēng"),
        VerifiedItem(word: "应接不暇", replacement: "映接不暇", reading: "yìng jiē bù xiá"),
        VerifiedItem(word: "里应外合", replacement: "里映外合", reading: "lǐ yìng wài hé"),
        VerifiedItem(word: "有求必应", replacement: "有求必映", reading: "yǒu qiú bì yìng"),
        VerifiedItem(word: "叶公好龙", replacement: "叶公号龙", reading: "yè gōng hào lóng"),
        VerifiedItem(word: "好高骛远", replacement: "号高骛远", reading: "hào gāo wù yuǎn"),
        VerifiedItem(word: "好大喜功", replacement: "号大喜功", reading: "hào dà xǐ gōng"),
        VerifiedItem(word: "好逸恶劳", replacement: "号逸务劳", reading: "hào yì wù láo"),
        VerifiedItem(word: "深恶痛绝", replacement: "深务痛绝", reading: "shēn wù tòng jué"),
        VerifiedItem(word: "深恶痛疾", replacement: "深务痛疾", reading: "shēn wù tòng jí"),
        VerifiedItem(word: "丢三落四", replacement: "丢三辣四", reading: "diū sān là sì"),
        VerifiedItem(word: "正中下怀", replacement: "正众下怀", reading: "zhèng zhòng xià huái"),
        VerifiedItem(word: "一矢中的", replacement: "一矢众帝", reading: "yī shǐ zhòng dì"),
        VerifiedItem(word: "一语中的", replacement: "一语众帝", reading: "yī yǔ zhòng dì"),
        VerifiedItem(word: "称心如意", replacement: "衬心如意", reading: "chèn xīn rú yì"),
        VerifiedItem(word: "呱呱坠地", replacement: "姑姑坠帝", reading: "gū gū zhuì dì"),
        VerifiedItem(word: "吉人天相", replacement: "吉人天向", reading: "jí rén tiān xiàng"),
        VerifiedItem(word: "相机行事", replacement: "向机行事", reading: "xiàng jī xíng shì"),
        VerifiedItem(word: "济济一堂", replacement: "己己一堂", reading: "jǐ jǐ yī táng"),
        VerifiedItem(word: "人才济济", replacement: "人才己己", reading: "rén cái jǐ jǐ"),
        VerifiedItem(word: "草长莺飞", replacement: "草掌莺飞", reading: "cǎo zhǎng yīng fēi"),
        VerifiedItem(word: "揠苗助长", replacement: "揠苗助掌", reading: "yà miáo zhù zhǎng"),
        VerifiedItem(word: "拔苗助长", replacement: "拔苗助掌", reading: "bá miáo zhù zhǎng"),
        VerifiedItem(word: "教学相长", replacement: "教学相掌", reading: "jiào xué xiāng zhǎng"),
        VerifiedItem(word: "此消彼长", replacement: "此消彼掌", reading: "cǐ xiāo bǐ zhǎng"),
        VerifiedItem(word: "水涨船高", replacement: "水掌船高", reading: "shuǐ zhǎng chuán gāo"),
        VerifiedItem(word: "头昏脑涨", replacement: "头昏脑丈", reading: "tóu hūn nǎo zhàng"),
        VerifiedItem(word: "朝不保夕", replacement: "招不保夕", reading: "zhāo bù bǎo xī"),
        VerifiedItem(word: "只争朝夕", replacement: "只争招夕", reading: "zhǐ zhēng zhāo xī"),
        VerifiedItem(word: "一朝一夕", replacement: "一招一夕", reading: "yī zhāo yī xī"),
        VerifiedItem(word: "重蹈覆辙", replacement: "崇蹈覆辙", reading: "chóng dǎo fù zhé"),
        VerifiedItem(word: "重见天日", replacement: "崇见天日", reading: "chóng jiàn tiān rì"),
        VerifiedItem(word: "故地重游", replacement: "故帝崇游", reading: "gù dì chóng yóu"),
        VerifiedItem(word: "故技重施", replacement: "故技崇施", reading: "gù jì chóng shī"),
        VerifiedItem(word: "重峦叠嶂", replacement: "崇峦叠嶂", reading: "chóng luán dié zhàng"),
        VerifiedItem(word: "神差鬼使", replacement: "神拆鬼使", reading: "shén chāi guǐ shǐ"),
        VerifiedItem(word: "鬼使神差", replacement: "鬼使神拆", reading: "guǐ shǐ shén chāi"),
        VerifiedItem(word: "歃血为盟", replacement: "歃血唯盟", reading: "shà xuè wéi méng"),
        VerifiedItem(word: "引吭高歌", replacement: "引航高歌", reading: "yǐn háng gāo gē")
    ]

    public static let entries: [PureReadPronunciationEntry] = verifiedItems.map {
        PureReadPronunciationEntry(original: $0.word, replacement: $0.replacement)
    }

    /// 预编译的首字分桶索引（按词长降序，加速所有离线与在线听书片段纠音）。
    static let compiledBuckets: [Character: [([Character], String)]] = PureReadPronunciationEngine.buildLiteralBuckets(from: entries)
}

/// 分级锁区单趟纠音引擎：
/// - 严格优先级：`手动规则 > 本章 AI 读音 > 全书继承读音 > 内置多音字词典`；
/// - 每一层级命中并替换后的片段立即锁区，低优先级与同级短词绝不能二次覆盖高优先级结果；
/// - 同级字面规则采用 O(n) 首字分桶单趟最长匹配，彻底杜绝级联串改。
public enum PureReadPronunciationEngine {
    public static func apply(
        to text: String,
        manualRules: [PureReadPronunciationEntry] = [],
        chapterAIRules: [PureReadPronunciationEntry] = [],
        bookAIRules: [PureReadPronunciationEntry] = [],
        enableBuiltInLexicon: Bool = true
    ) -> String {
        guard !text.isEmpty else { return text }

        let manualRegex = manualRules.filter { $0.isRegex && !$0.original.isEmpty }
        let manualLiteral = manualRules.filter { !$0.isRegex && !$0.original.isEmpty }
        let hasAny = !manualRegex.isEmpty || !manualLiteral.isEmpty
            || !chapterAIRules.isEmpty || !bookAIRules.isEmpty || enableBuiltInLexicon
        guard hasAny else { return text }

        var chars = Array(text)
        var locked = Array(repeating: false, count: chars.count)

        // Tier 1a: 手动正则规则（仅在未锁区域生效，替换结果立即锁定）
        for rule in manualRegex {
            applyRegexRule(rule, chars: &chars, locked: &locked)
        }

        // Tier 1b: 手动字面规则（单趟最长匹配，恒等规则如 A->A 亦可作为屏蔽词锁定）
        if !manualLiteral.isEmpty {
            applyLiteralBuckets(buildLiteralBuckets(from: manualLiteral), chars: &chars, locked: &locked)
        }

        // Tier 2: 本章 AI 语境多音字
        if !chapterAIRules.isEmpty {
            applyLiteralBuckets(buildLiteralBuckets(from: chapterAIRules), chars: &chars, locked: &locked)
        }

        // Tier 3: 本书前文一致继承读音
        if !bookAIRules.isEmpty {
            applyLiteralBuckets(buildLiteralBuckets(from: bookAIRules), chars: &chars, locked: &locked)
        }

        // Tier 4: 内置零歧义多音字词典
        if enableBuiltInLexicon {
            applyLiteralBuckets(PureReadBuiltInPolyphoneLexicon.compiledBuckets, chars: &chars, locked: &locked)
        }

        return String(chars)
    }

    static func buildLiteralBuckets(from rules: [PureReadPronunciationEntry]) -> [Character: [([Character], String)]] {
        var buckets: [Character: [([Character], String)]] = [:]
        var seen = Set<String>()
        for rule in rules where !rule.isRegex && !rule.original.isEmpty {
            guard seen.insert(rule.original).inserted else { continue }
            let wordChars = Array(rule.original)
            guard let first = wordChars.first else { continue }
            buckets[first, default: []].append((wordChars, rule.replacement))
        }
        for key in buckets.keys {
            buckets[key]?.sort { $0.0.count > $1.0.count }
        }
        return buckets
    }

    private static func applyLiteralBuckets(
        _ buckets: [Character: [([Character], String)]],
        chars: inout [Character],
        locked: inout [Bool]
    ) {
        guard !buckets.isEmpty, !chars.isEmpty else { return }
        var outChars: [Character] = []
        var outLocked: [Bool] = []
        outChars.reserveCapacity(chars.count)
        outLocked.reserveCapacity(chars.count)

        var i = 0
        var didMutate = false
        while i < chars.count {
            if locked[i] {
                outChars.append(chars[i])
                outLocked.append(true)
                i += 1
                continue
            }
            if let candidates = buckets[chars[i]] {
                var matched: (len: Int, replacement: String)?
                for (wordChars, replacement) in candidates {
                    let len = wordChars.count
                    guard i + len <= chars.count else { continue }
                    var ok = true
                    for offset in 0..<len {
                        if locked[i + offset] || chars[i + offset] != wordChars[offset] {
                            ok = false
                            break
                        }
                    }
                    if ok {
                        matched = (len, replacement)
                        break
                    }
                }
                if let matched {
                    let repChars = Array(matched.replacement)
                    outChars.append(contentsOf: repChars)
                    outLocked.append(contentsOf: repeatElement(true, count: repChars.count))
                    didMutate = true
                    i += matched.len
                    continue
                }
            }
            outChars.append(chars[i])
            outLocked.append(false)
            i += 1
        }
        if didMutate {
            chars = outChars
            locked = outLocked
        }
    }

    private static func applyRegexRule(
        _ rule: PureReadPronunciationEntry,
        chars: inout [Character],
        locked: inout [Bool]
    ) {
        guard let regex = try? NSRegularExpression(pattern: rule.original), !chars.isEmpty else { return }
        // 按连续未锁区段分别执行正则，确保绝不越界破坏已锁区域
        var outChars: [Character] = []
        var outLocked: [Bool] = []
        outChars.reserveCapacity(chars.count)
        outLocked.reserveCapacity(chars.count)

        var i = 0
        var didMutate = false
        while i < chars.count {
            if locked[i] {
                outChars.append(chars[i])
                outLocked.append(true)
                i += 1
                continue
            }
            let start = i
            while i < chars.count && !locked[i] { i += 1 }
            let segment = String(chars[start..<i])
            let ns = segment as NSString
            let matches = regex.matches(in: segment, range: NSRange(location: 0, length: ns.length))
            if matches.isEmpty {
                outChars.append(contentsOf: chars[start..<i])
                outLocked.append(contentsOf: repeatElement(false, count: i - start))
                continue
            }
            didMutate = true
            var cursor = 0
            for match in matches where match.range.location >= cursor {
                if match.range.location > cursor {
                    let prefix = Array(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
                    outChars.append(contentsOf: prefix)
                    outLocked.append(contentsOf: repeatElement(false, count: prefix.count))
                }
                let replaced = regex.replacementString(for: match, in: segment, offset: 0, template: rule.replacement)
                let repChars = Array(replaced)
                outChars.append(contentsOf: repChars)
                outLocked.append(contentsOf: repeatElement(true, count: repChars.count))
                cursor = NSMaxRange(match.range)
            }
            if cursor < ns.length {
                let tail = Array(ns.substring(from: cursor))
                outChars.append(contentsOf: tail)
                outLocked.append(contentsOf: repeatElement(false, count: tail.count))
            }
        }
        if didMutate {
            chars = outChars
            locked = outLocked
        }
    }
}

// MARK: - 听书正文替换净化与插图标记清理

/// 听书正文净化器：统一应用启用且匹配书籍范围的 `scopeContent` 替换净化规则，并剥离 `[[IMG:...]]` / `[[PR_IMG:...]]` 插图标记。
public enum PureReadSpeechTextSanitizer {
    private static let imageTokenRegex = try? NSRegularExpression(pattern: #"\[\[(?:PR_)?IMG:[^\]]+\]\]"#)

    /// 剥离 `[[IMG:...]]` 与 `[[PR_IMG:...]]` 插图占位标记并修剪首尾空白。
    public static func stripImageTokens(_ text: String) -> String {
        guard text.contains("[[IMG:") || text.contains("[[PR_IMG:"), let regex = imageTokenRegex else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let ns = text as NSString
        let stripped = regex.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: ""
        )
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 按与阅读器一致的语义执行正文净化与插图标记清理。
    public static func sanitize(
        _ text: String,
        bookName: String,
        sourceUrl: String,
        replaceRules: [PureReadReplaceRule],
        enableReplaceRules: Bool = true
    ) -> String {
        var result = text
        if enableReplaceRules && !replaceRules.isEmpty {
            for rule in replaceRules where rule.isEnabled && rule.scopeContent {
                guard rule.matchesScope(bookName: bookName, sourceUrl: sourceUrl) else { continue }
                result = rule.apply(to: result)
            }
        }
        return stripImageTokens(result)
    }
}
