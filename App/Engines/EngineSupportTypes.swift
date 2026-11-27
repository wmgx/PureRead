import CoreGraphics
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 纯阅语义化界面色彩系统（支持亮暗模式自适应）。
enum ReadingTheme {
    #if canImport(UIKit)
    static let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.34, green: 0.74, blue: 0.63, alpha: 1)
            : UIColor(red: 0.19, green: 0.42, blue: 0.36, alpha: 1)
    })
    static let accentFill = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.24, green: 0.56, blue: 0.47, alpha: 1)
            : UIColor(red: 0.19, green: 0.42, blue: 0.36, alpha: 1)
    })
    static let selectionBorder = accent
    #else
    static let accent = Color(red: 0.19, green: 0.42, blue: 0.36)
    static let accentFill = Color(red: 0.19, green: 0.42, blue: 0.36)
    static let selectionBorder = Color(red: 0.19, green: 0.42, blue: 0.36)
    #endif
    static let onAccent = Color.white

    #if canImport(UIKit)
    static let canvas = Color(uiColor: .systemBackground)
    static let groupedCanvas = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let ink = Color(uiColor: .label)
    static let separator = Color(uiColor: .separator)
    #else
    static let canvas = Color.white
    static let groupedCanvas = Color.gray.opacity(0.08)
    static let surface = Color.white
    static let ink = Color.primary
    static let separator = Color.gray.opacity(0.25)
    #endif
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

    func readingSecondaryButtonStyle() -> some View {
        self.buttonStyle(.bordered)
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
