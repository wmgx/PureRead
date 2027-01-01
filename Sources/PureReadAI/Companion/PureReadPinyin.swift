import Foundation

/// 用系统汉字转拼音校验多音字替换：
/// - 变更字的读音（含声调）必须与模型给出的读音严格一致；
/// - 未变更的上下文辅助字允许 `一`/`不` 变调、轻声及 ICU 单字回落差异，避免误杀合法替换；
/// - 支持 NFC 规范化、`v`/`u:` 转 `ü`、数字声调（如 `hang2 zhang3`）与仅标变更字读音格式。
public enum PureReadPinyin {
    private static let toneMarks = Set("āáǎàēéěèīíǐìōóǒòūúǔùǖǘǚǜńňǹḿ")

    /// 未变更上下文常见多音字（允许不同读音回落，避免因 ICU 脱离词境误拒合法替换）。
    private static let knownPolyphoneReadings: [Character: Set<String>] = [
        "地": ["di", "de"], "的": ["de", "di"], "得": ["de", "dei"],
        "着": ["zhe", "zhuo", "zhao"], "了": ["le", "liao"],
        "长": ["chang", "zhang"], "行": ["xing", "hang"], "重": ["zhong", "chong"],
        "乐": ["le", "yue"], "还": ["hai", "huan"], "和": ["he", "huo", "hu"],
        "都": ["dou", "du"], "朝": ["chao", "zhao"], "将": ["jiang", "qiang"],
        "传": ["chuan", "zhuan"], "藏": ["cang", "zang"], "血": ["xue", "xie"],
        "薄": ["bo", "bao"], "大": ["da", "dai"], "单": ["dan", "shan", "chan"],
        "校": ["xiao", "jiao"], "尉": ["wei", "yu"], "降": ["jiang", "xiang"],
        "宿": ["su", "xiu"], "舍": ["she"], "给": ["gei", "ji"],
        "供": ["gong"], "数": ["shu", "shuo"], "曲": ["qu"],
        "处": ["chu"], "调": ["diao", "tiao"], "差": ["cha", "chai", "ci"],
        "参": ["can", "shen", "cen"], "塞": ["sai", "se"], "没": ["mei", "mo"],
        "泊": ["bo", "po"], "炮": ["pao", "bao"], "削": ["xue", "xiao"],
        "折": ["zhe", "she"], "弹": ["dan", "tan"], "角": ["jiao", "jue"],
        "模": ["mo", "mu"], "殷": ["yin", "yan"], "说": ["shuo", "shui"],
        "煞": ["sha"], "屏": ["ping", "bing"], "颤": ["chan", "zhan"],
        "恶": ["e", "wu"], "度": ["du", "duo"], "鲜": ["xian"],
        "否": ["fou", "pi"], "艾": ["ai", "yi"], "识": ["shi", "zhi"],
        "胖": ["pang", "pan"], "解": ["jie", "xie"], "劲": ["jin", "jing"],
        "便": ["bian", "pian"], "率": ["lv", "lü", "shuai"], "绿": ["lv", "lü", "lu"],
        "荷": ["he"], "发": ["fa"], "间": ["jian"], "难": ["nan"],
        "系": ["xi", "ji"], "奔": ["ben"], "称": ["cheng", "chen"],
        "落": ["luo", "la", "lao"], "吐": ["tu"], "强": ["qiang", "jiang"],
        "载": ["zai"], "冠": ["guan"], "埋": ["mai", "man"],
        "相": ["xiang"], "拾": ["shi", "she"], "暴": ["bao", "pu"],
        "曝": ["pu", "bao"], "创": ["chuang"], "横": ["heng"],
        "勾": ["gou"], "量": ["liang"], "中": ["zhong"],
        "好": ["hao"], "当": ["dang"], "宁": ["ning"],
        "涨": ["zhang"], "应": ["ying"], "挑": ["tiao"],
        "尽": ["jin"], "菲": ["fei"], "为": ["wei"],
        "与": ["yu"], "只": ["zhi"], "转": ["zhuan"],
        "正": ["zheng"], "少": ["shao"], "空": ["kong"],
        "种": ["zhong"], "兴": ["xing"], "觉": ["jue", "jiao"],
        "似": ["si", "shi"], "倒": ["dao"], "背": ["bei"],
        "看": ["kan"], "教": ["jiao"], "分": ["fen"],
        "切": ["qie"], "散": ["san"], "圈": ["quan", "juan"],
        "扎": ["zha", "za"], "提": ["ti", "di"], "作": ["zuo"],
        "济": ["ji"], "脏": ["zang"], "更": ["geng"],
        "奇": ["qi", "ji"], "仇": ["chou", "qiu"], "区": ["qu", "ou"],
        "查": ["cha", "zha"], "繁": ["fan", "po"], "盖": ["gai", "ge"],
        "任": ["ren"], "曾": ["ceng", "zeng"], "朴": ["pu", "piao", "po"],
        "阿": ["a", "e"], "房": ["fang", "pang"], "龟": ["gui", "qiu", "jun"],
        "兹": ["zi", "ci"], "氏": ["shi", "zhi"], "蕃": ["bo", "fan"],
        "番": ["fan", "pan"], "六": ["liu", "lu"], "台": ["tai"],
        "丽": ["li"], "句": ["ju", "gou"], "万": ["wan", "mo"],
        "俟": ["si", "qi"], "澹": ["dan", "tan"], "冒": ["mao", "mo"],
        "顿": ["dun", "du"], "宛": ["wan", "yuan"], "汗": ["han"],
        "红": ["hong", "gong"], "亲": ["qin", "qing"], "会": ["hui", "kuai"],
        "稽": ["ji", "qi"], "谷": ["gu", "yu"], "食": ["shi", "yi"],
        "其": ["qi", "ji"], "於": ["yu", "wu"], "秘": ["mi", "bi"],
        "蚌": ["bang", "beng"], "伺": ["ci", "si"],
        "咱": ["zan", "za"], "咋": ["za", "zha", "ze"]
    ]

    public static func of(_ text: String) -> String {
        (text.applyingTransform(.mandarinToLatin, reverse: false) ?? "")
            .precomposedStringWithCanonicalMapping
            .lowercased()
    }

    /// 兼容旧签名：整词校验 `replacement` 与 `reading`（含声调符号或数字声调）。
    public static func matches(_ replacement: String, reading: String) -> Bool {
        let syllables = parseReadingSyllables(reading)
        guard !syllables.isEmpty, syllables.contains(where: hasToneMark) else { return false }
        let repSyllables = parseReadingSyllables(of(replacement))
        if syllables.count == repSyllables.count {
            let chars = Array(replacement)
            for idx in 0..<syllables.count {
                let target = syllables[idx]
                let actual = repSyllables[idx]
                if actual == target { continue }
                if chars.indices.contains(idx),
                   isToneSandhiCompatible(char: chars[idx], target: target) {
                    continue
                }
                if chars.indices.contains(idx),
                   isNeutralToneCompatible(actual: actual, target: target) {
                    continue
                }
                return false
            }
            return true
        }
        return normalize(of(replacement)) == normalize(syllables.joined())
    }

    /// 上下文感知的多音字替换校验：
    /// - 对发生替换的字符（`replacement[i] != word[i]`）：严格要求拼音与声调完全匹配；
    /// - 对未替换的上下文字符（`replacement[i] == word[i]`）：兼容 `一`/`不` 变调、轻声与多音字单字回落；
    /// - 同时支持整词读音（如 `"yín háng"`）与仅给变更字读音（如 `"háng"`）。
    public static func matches(word: String, replacement: String, reading: String) -> Bool {
        let rawW = Array(word)
        let rawR = Array(replacement)
        guard !rawW.isEmpty, rawW.count == rawR.count else { return false }

        // 比对前去掉标点：word 与 replacement 的标点位置及内容必须一致，变更字不能是标点。
        var wChars: [Character] = []
        var rChars: [Character] = []
        wChars.reserveCapacity(rawW.count)
        rChars.reserveCapacity(rawR.count)
        for idx in 0..<rawW.count {
            let w = rawW[idx]
            let r = rawR[idx]
            if w.isPunctuation || r.isPunctuation {
                guard w == r else { return false }
                continue
            }
            wChars.append(w)
            rChars.append(r)
        }
        guard !wChars.isEmpty else { return false }
        let changedIndices = (0..<wChars.count).filter { wChars[$0] != rChars[$0] }
        guard !changedIndices.isEmpty else { return false }

        let targetSyllables = parseReadingSyllables(reading)
        guard !targetSyllables.isEmpty, targetSyllables.contains(where: hasToneMark) else { return false }
        guard !isKnownMisreading(word: word, syllables: targetSyllables) else { return false }

        let strippedWord = String(wChars)
        let strippedReplacement = String(rChars)
        let repWhole = parseReadingSyllables(of(strippedReplacement))
        let wordWhole = parseReadingSyllables(of(strippedWord))

        // 1. 完整词读音（最常见格式，音节数 == 去标点后的字数）
        if targetSyllables.count == rChars.count {
            for idx in 0..<rChars.count {
                let target = targetSyllables[idx]
                let singleRep = singleCharPinyin(rChars[idx])
                let ctxRep = (repWhole.count == rChars.count) ? repWhole[idx] : singleRep
                if wChars[idx] != rChars[idx] {
                    // 变更字目标为轻声（无声调）时，允许替换字本身无声调或为同音节第一声；其他声调仍拒绝。
                    if !hasToneMark(target) {
                        guard matchesChangedNeutralTone(actual: singleRep, target: target) else { return false }
                    } else {
                        guard singleRep == target || ctxRep == target else { return false }
                    }
                } else {
                    // 未变更的上下文字符：允许原词读音、变调、轻声及已知多音字回落
                    if ctxRep == target || singleRep == target { continue }
                    if wordWhole.count == rChars.count && wordWhole[idx] == target { continue }
                    if isToneSandhiCompatible(char: rChars[idx], target: target) { continue }
                    if isNeutralToneCompatible(actual: singleRep, target: target) { continue }
                    if isNeutralToneCompatible(actual: ctxRep, target: target) { continue }
                    let targetBase = stripTone(target)
                    if stripTone(singleRep) == targetBase || stripTone(ctxRep) == targetBase { continue }
                    if let allowed = knownPolyphoneReadings[rChars[idx]], allowed.contains(targetBase) { continue }
                    return false
                }
            }
            return true
        }

        // 2. 模型仅提供了变更字的读音（例如 word="银行", replacement="银航", reading="háng"）
        if targetSyllables.count == changedIndices.count {
            for (k, charIdx) in changedIndices.enumerated() {
                let target = targetSyllables[k]
                guard hasToneMark(target) else { return false }
                let singleRep = singleCharPinyin(rChars[charIdx])
                let ctxRep = (repWhole.count == rChars.count) ? repWhole[charIdx] : singleRep
                guard singleRep == target || ctxRep == target else { return false }
            }
            return true
        }

        // 3. 无空格拼接读音回退（例如 "hángzhǎng"）
        if targetSyllables.count == 1 {
            return normalize(of(strippedReplacement)) == normalize(targetSyllables[0])
        }
        return false
    }

    static func normalize(_ s: String) -> String {
        let nfc = s.precomposedStringWithCanonicalMapping.lowercased()
        let converted = convertNumberedTonesIfNeeded(nfc)
        return converted.filter { !$0.isWhitespace && $0 != "'" && $0 != "-" }
    }

    // MARK: - Helpers

    private static func singleCharPinyin(_ ch: Character) -> String {
        parseReadingSyllables(of(String(ch))).first ?? ""
    }

    private static func hasToneMark(_ s: String) -> Bool {
        s.contains(where: { toneMarks.contains($0) })
    }

    private static func stripTone(_ syllable: String) -> String {
        let map: [Character: Character] = [
            "ā": "a", "á": "a", "ǎ": "a", "à": "a",
            "ē": "e", "é": "e", "ě": "e", "è": "e",
            "ī": "i", "í": "i", "ǐ": "i", "ì": "i",
            "ō": "o", "ó": "o", "ǒ": "o", "ò": "o",
            "ū": "u", "ú": "u", "ǔ": "u", "ù": "u",
            "ǖ": "ü", "ǘ": "ü", "ǚ": "ü", "ǜ": "ü",
            "ń": "n", "ň": "n", "ǹ": "n", "ḿ": "m"
        ]
        var result = ""
        result.reserveCapacity(syllable.count)
        for ch in syllable {
            result.append(map[ch] ?? ch)
        }
        return result
    }

    private static func isToneSandhiCompatible(char: Character, target: String) -> Bool {
        if char == "一" {
            return target == "yī" || target == "yí" || target == "yì"
        }
        if char == "不" {
            return target == "bù" || target == "bú"
        }
        return false
    }

    private static func isNeutralToneCompatible(actual: String, target: String) -> Bool {
        guard !target.isEmpty, !hasToneMark(target) else { return false }
        return stripTone(actual) == target
    }

    /// 变更字目标为轻声（无声调）时，允许替换字本身无声调，或为同音节的第一声；其他声调仍拒绝。
    private static func matchesChangedNeutralTone(actual: String, target: String) -> Bool {
        guard !target.isEmpty, !hasToneMark(target) else { return false }
        if !hasToneMark(actual), actual == target { return true }
        let firstTone = applyNumberedTone(to: target + "1")
        return hasToneMark(firstTone) && actual == firstTone
    }

    /// 模型常标错、而单字读音表又拦不住的两个词：“刘亨一行”读 xíng，“部曲”（私兵）读 qū。
    /// “这一行”“第一行”“三部曲”等另有正确读法，不在此列。
    private static func isKnownMisreading(word: String, syllables: [String]) -> Bool {
        func precedes(_ term: String, _ characters: String) -> Bool {
            guard let found = word.range(of: term), found.lowerBound > word.startIndex else { return false }
            return characters.contains(word[word.index(before: found.lowerBound)])
        }
        if syllables.contains("háng"),
           word.contains("一行人") || (word.count > 2 && word.hasSuffix("一行") && !precedes("一行", "这那哪每第同本")) {
            return true
        }
        return syllables.contains("qǔ") && word.contains("部曲") && !precedes("部曲", "二两三四五六七八九十")
    }

    private static func parseReadingSyllables(_ raw: String) -> [String] {
        let nfc = raw.precomposedStringWithCanonicalMapping
            .lowercased()
            .replacingOccurrences(of: "u:", with: "ü")
            .replacingOccurrences(of: "v", with: "ü")
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "'’-/,·|，、"))
        let roughTokens = nfc.components(separatedBy: separators).filter { !$0.isEmpty }
        var result: [String] = []
        result.reserveCapacity(roughTokens.count)
        for token in roughTokens {
            // 若单个 token 包含多个数字声调（如 "hang2zhang3"），按数字边界拆分
            if token.contains(where: { ("1"..."5").contains($0) || $0 == "0" }) {
                var current = ""
                for ch in token {
                    current.append(ch)
                    if ("0"..."5").contains(ch) {
                        let converted = applyNumberedTone(to: current)
                        if !converted.isEmpty { result.append(converted) }
                        current.removeAll(keepingCapacity: true)
                    }
                }
                if !current.isEmpty {
                    result.append(current)
                }
            } else {
                result.append(token)
            }
        }
        return result
    }

    private static func convertNumberedTonesIfNeeded(_ text: String) -> String {
        let tokens = parseReadingSyllables(text)
        return tokens.isEmpty ? text : tokens.joined(separator: " ")
    }

    private static func applyNumberedTone(to token: String) -> String {
        guard let last = token.last, let tone = Int(String(last)), (0...5).contains(tone) else {
            return token
        }
        let base = String(token.dropLast())
        guard !base.isEmpty else { return "" }
        if tone == 0 || tone == 5 { return base }

        let toneTable: [Character: [Character]] = [
            "a": ["ā", "á", "ǎ", "à"],
            "e": ["ē", "é", "ě", "è"],
            "i": ["ī", "í", "ǐ", "ì"],
            "o": ["ō", "ó", "ǒ", "ò"],
            "u": ["ū", "ú", "ǔ", "ù"],
            "ü": ["ǖ", "ǘ", "ǚ", "ǜ"]
        ]
        var chars = Array(base)
        // 标准汉语拼音标调规则：有 a/e 标 a/e，ou 标 o，否则标最后一个韵母
        let targetIndex: Int?
        if let idx = chars.firstIndex(where: { $0 == "a" || $0 == "e" }) {
            targetIndex = idx
        } else if let oIdx = chars.firstIndex(of: "o"), oIdx + 1 < chars.count, chars[oIdx + 1] == "u" {
            targetIndex = oIdx
        } else {
            targetIndex = chars.lastIndex(where: { toneTable[$0] != nil })
        }
        guard let idx = targetIndex, let forms = toneTable[chars[idx]] else { return base }
        chars[idx] = forms[tone - 1]
        return String(chars)
    }
}
