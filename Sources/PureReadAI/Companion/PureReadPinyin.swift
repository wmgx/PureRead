import Foundation

/// 用系统汉字转拼音校验多音字替换：替换字的读音（含声调）必须与模型给出的读音一致。
public enum PureReadPinyin {
    private static let toneMarks = Set("āáǎàēéěèīíǐìōóǒòūúǔùǖǘǚǜ")

    public static func of(_ text: String) -> String {
        (text.applyingTransform(.mandarinToLatin, reverse: false) ?? "").lowercased()
    }

    /// reading 必须带声调符号；不带声调的无法确认声调一致，按不通过处理（宁可不替换）。
    public static func matches(_ replacement: String, reading: String) -> Bool {
        let r = normalize(reading)
        guard !r.isEmpty, r.contains(where: { toneMarks.contains($0) }) else { return false }
        return normalize(of(replacement)) == r
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().filter { !$0.isWhitespace && $0 != "'" && $0 != "-" }
    }
}
