import CoreGraphics
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 纯阅语义化界面色彩系统（极简墨黑纸白风格，支持浅色 / 深色 / OLED 纯黑自适应）。
enum ReadingTheme {
    static let oledPureBlackKey = "pureread.oledPureBlack"

    static var usesOLEDPureBlackChrome: Bool {
        UserDefaults.standard.bool(forKey: oledPureBlackKey)
    }

    #if canImport(UIKit)
    static let accent = adaptive(0x171717, dark: 0xDADAE0, oledDark: 0xE8E8EE)
    static let accentFill = adaptive(0x171717, dark: 0x414148, oledDark: 0x38383E)
    static let emphasisSurface = adaptive(0x171717, dark: 0x29292E, oledDark: 0x1A1A1E)
    static let selectionBorder = adaptive(0x171717, dark: 0x777780, oledDark: 0x8E8E98)
    static let accentSoft = adaptive(0xEEEEEF, dark: 0x29292C, oledDark: 0x1A1A1E)
    static let toggleTint = Color(uiColor: .systemGreen)
    static let coral = Color(red: 0.76, green: 0.48, blue: 0.27)
    static let paper = adaptiveColor(
        light: UIColor(red: 0.965, green: 0.945, blue: 0.895, alpha: 1),
        dark: UIColor(red: 0.16, green: 0.16, blue: 0.18, alpha: 1),
        oledDark: UIColor.black
    )
    static let canvas = adaptive(0xFCFCFC, dark: 0x111113, oledDark: 0x000000)
    static let groupedCanvas = adaptive(0xF3F3F4, dark: 0x1C1C1F, oledDark: 0x111111)
    static let surface = adaptive(0xFFFFFF, dark: 0x232326, oledDark: 0x000000)
    static let elevatedSurface = adaptive(0xFFFFFF, dark: 0x232326, oledDark: 0x111111)
    static let separator = adaptive(0xE6E6E8, dark: 0x363639, oledDark: 0x2C2C30)
    static let ink = Color.primary
    static let secondaryInk = Color.secondary
    #else
    static let accent = Color(red: 0.09, green: 0.09, blue: 0.09)
    static let accentFill = Color(red: 0.09, green: 0.09, blue: 0.09)
    static let emphasisSurface = Color(red: 0.09, green: 0.09, blue: 0.09)
    static let selectionBorder = Color(red: 0.09, green: 0.09, blue: 0.09)
    static let accentSoft = Color.gray.opacity(0.14)
    static let toggleTint = Color.green
    static let coral = Color(red: 0.76, green: 0.48, blue: 0.27)
    static let paper = Color(red: 0.965, green: 0.945, blue: 0.895)
    static let canvas = Color.white
    static let groupedCanvas = Color.gray.opacity(0.08)
    static let surface = Color.white
    static let elevatedSurface = Color.white
    static let separator = Color.gray.opacity(0.25)
    static let ink = Color.primary
    static let secondaryInk = Color.secondary
    #endif
    static let onAccent = Color.white

    #if canImport(UIKit)
    private static func adaptive(_ light: UInt32, dark: UInt32, oledDark: UInt32? = nil) -> Color {
        Color(uiColor: UIColor { traits in
            let hex: UInt32
            if traits.userInterfaceStyle == .dark {
                hex = (oledDark != nil && usesOLEDPureBlackChrome) ? oledDark! : dark
            } else {
                hex = light
            }
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: 1.0
            )
        })
    }

    private static func adaptiveColor(light: UIColor, dark: UIColor, oledDark: UIColor? = nil) -> Color {
        Color(uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return (oledDark != nil && usesOLEDPureBlackChrome) ? oledDark! : dark
            }
            return light
        })
    }
    #endif
}

/// 统一顶部页头（大字标题 + 右侧圆形工具按钮）。
struct PureReadPageHeader<Actions: View>: View {
    let title: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 16) {
            Text(title)
                .font(.title2.weight(.semibold))
                .foregroundStyle(ReadingTheme.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                actions
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 16)
    }
}

/// 圆形单色顶部工具按钮。
struct PureReadToolbarIcon: View {
    let systemName: String
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 18

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: min(iconSize, 24), weight: .regular))
            .foregroundStyle(ReadingTheme.accent)
            .frame(width: 42, height: 42)
            .background(ReadingTheme.groupedCanvas, in: Circle())
            .accessibilityHidden(true)
    }
}

/// 卡片式设置分组容器（18pt 圆角 + 柔和微阴影）。
struct PureReadSettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(ReadingTheme.secondaryInk)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                content()
            }
            .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(ReadingTheme.separator.opacity(0.45), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.025), radius: 18, x: 0, y: 6)
        }
    }
}

/// 卡片式设置标准行（单色 SF Symbol + 52pt 舒适点击高度 + 左侧缩进发丝分割线）。
struct PureReadSettingsRow: View {
    let title: String
    let icon: String
    var subtitle: String? = nil
    var value: String? = nil
    var showsChevron: Bool = true
    var showsSeparator: Bool = true

    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 52

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(ReadingTheme.accent)
                .frame(width: 26, height: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(ReadingTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let value, !value.isEmpty {
                        Text(value)
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .lineLimit(1)
                    }
                    if showsChevron {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.6))
                            .accessibilityHidden(true)
                    }
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .lineLimit(2)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(minHeight: rowHeight)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            if showsSeparator {
                Rectangle()
                    .fill(ReadingTheme.separator)
                    .frame(height: 0.5)
                    .padding(.leading, 60)
                    .padding(.trailing, 18)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// 兼容 iOS 15+ 的导航栈容器。
struct ReadingNavigationStack<Content: View>: View {
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack(root: content)
        } else {
            NavigationView(content: content)
                .navigationViewStyle(.stack)
        }
    }
}

extension View {
    @ViewBuilder
    func readingScrollableHalfSheet(fraction: CGFloat = 0.6) -> some View {
        if #available(iOS 16.0, *) {
            self
                .presentationDetents([.fraction(fraction), .large])
                .presentationDragIndicator(.visible)
        } else {
            self
        }
    }

    @ViewBuilder
    func readingHideTabBar() -> some View {
        if #available(iOS 16.0, *) {
            self.toolbar(.hidden, for: .tabBar)
        } else {
            self
        }
    }

    func readingProminentButtonStyle() -> some View {
        self.buttonStyle(.borderedProminent)
            .tint(ReadingTheme.accentFill)
            .foregroundStyle(ReadingTheme.onAccent)
    }

    func readingSecondaryButtonStyle() -> some View {
        self.buttonStyle(.bordered)
            .tint(ReadingTheme.accentFill)
            .foregroundStyle(ReadingTheme.accent)
    }

    @ViewBuilder
    func readingChoiceButtonStyle(isSelected: Bool) -> some View {
        if isSelected {
            self.readingProminentButtonStyle()
        } else {
            self.readingSecondaryButtonStyle()
        }
    }
}

/// 统一书籍封面组件：优先加载 `customCoverUrl` / `coverUrl` 真封面图，缺失或加载失败时呈现克制的书脊质感排印封面。
struct PureReadBookCoverView: View {
    @Environment(\.colorScheme) private var colorScheme

    let title: String
    let author: String
    let coverURL: String?
    var cornerRadius: CGFloat = 8

    private static let lightPalettes: [(bg: Color, ink: Color)] = [
        (Color(red: 0.96, green: 0.94, blue: 0.90), Color(red: 0.16, green: 0.15, blue: 0.14)),
        (Color(red: 0.93, green: 0.94, blue: 0.93), Color(red: 0.15, green: 0.18, blue: 0.17)),
        (Color(red: 0.94, green: 0.93, blue: 0.95), Color(red: 0.18, green: 0.16, blue: 0.20))
    ]

    private static let darkPalettes: [(bg: Color, ink: Color)] = [
        (Color(red: 0.17, green: 0.17, blue: 0.19), Color(red: 0.88, green: 0.87, blue: 0.85)),
        (Color(red: 0.15, green: 0.18, blue: 0.18), Color(red: 0.86, green: 0.89, blue: 0.88)),
        (Color(red: 0.18, green: 0.16, blue: 0.20), Color(red: 0.89, green: 0.87, blue: 0.91))
    ]

    private var palette: (bg: Color, ink: Color) {
        let hash = abs(title.unicodeScalars.reduce(0) { $0 * 31 + Int($1.value) })
        let list = colorScheme == .dark ? Self.darkPalettes : Self.lightPalettes
        return list[hash % list.count]
    }

    private var resolvedURL: URL? {
        guard let raw = coverURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" || scheme == "file" else {
            return nil
        }
        return url
    }

    var body: some View {
        ZStack {
            if let url = resolvedURL {
                AsyncImage(url: url, transaction: Transaction(animation: .easeInOut(duration: 0.18))) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                    default:
                        editorialPlaceholder
                    }
                }
            } else {
                editorialPlaceholder
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            // 左侧微妙书脊光影 + 极细外边框
            ZStack(alignment: .leading) {
                LinearGradient(
                    colors: [.black.opacity(0.10), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 5)
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(ReadingTheme.separator.opacity(0.75), lineWidth: 0.5)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.08), radius: 5, x: 0, y: 2)
    }

    private var editorialPlaceholder: some View {
        ZStack(alignment: .topLeading) {
            palette.bg
            VStack(alignment: .leading, spacing: 4) {
                Rectangle()
                    .fill(palette.ink.opacity(0.22))
                    .frame(width: 14, height: 1.5)
                    .padding(.bottom, 2)
                Text(title.isEmpty ? "无题" : title)
                    .font(.system(size: 12, weight: .semibold, design: .serif))
                    .foregroundStyle(palette.ink)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if !author.isEmpty {
                    Text(author)
                        .font(.system(size: 9, weight: .regular))
                        .foregroundStyle(palette.ink.opacity(0.62))
                        .lineLimit(1)
                }
            }
            .padding(8)
        }
    }
}

/// Metal 3D 翻页控制器通用协议。
@MainActor
protocol ReaderPageCurlRigProtocol: AnyObject {
    func layout(fraction rawFraction: CGFloat, anchorY: CGFloat?)
    func teardown()
}

@MainActor
extension ReaderPageCurlRigProtocol {
    func layout(fraction rawFraction: CGFloat) {
        layout(fraction: rawFraction, anchorY: nil)
    }
}

/// 对话配音角色性别分类。
enum DialogueGender: String, Codable, CaseIterable, Hashable, Sendable {
    case male = "男"
    case female = "女"
    case unknown = "未知"
}

/// 对话配音角色年龄段分类。
enum DialogueAge: String, Codable, CaseIterable, Hashable, Sendable {
    case child, teen, young, adult, elder, unknown

    var label: String {
        switch self {
        case .child: return "儿童"
        case .teen: return "少年"
        case .young: return "青年"
        case .adult: return "成年"
        case .elder: return "老年"
        case .unknown: return "未知"
        }
    }
}

/// 音色候选项。
struct DialogueVoiceOption: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let gender: DialogueGender
    var defaultGender: DialogueGender?

    init(id: String, name: String, gender: DialogueGender, defaultGender: DialogueGender? = nil) {
        self.id = id
        self.name = name
        self.gender = gender
        self.defaultGender = defaultGender
    }
}

/// 对话角色配音名册数据结构。
enum DialogueAIStore {
    struct CharacterInfo: Codable, Hashable, Sendable {
        var name: String
        var sex: DialogueGender

        init(name: String, sex: DialogueGender = .unknown) {
            self.name = name
            self.sex = sex
        }
    }

    struct Role: Codable, Hashable, Sendable {
        var character: CharacterInfo
        var gender: DialogueGender?
        var age: DialogueAge
        var voices: [String: String]

        init(
            character: CharacterInfo,
            gender: DialogueGender? = nil,
            age: DialogueAge = .unknown,
            voices: [String: String] = [:]
        ) {
            self.character = character
            self.gender = gender
            self.age = age
            self.voices = voices
        }
    }
}
