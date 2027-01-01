import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 原生 UIKit 文件选择器封装（强制 `asCopy: true` + 宽松 `UTType`），
/// 彻底解决 SwiftUI `.fileImporter` 在 iOS 文件 App / iCloud / 第三方网盘中
/// 选中 `.zip` 压缩包时置灰或无法点击「打开 / 选择」的问题。
struct PureReadDocumentPicker: UIViewControllerRepresentable {
    /// 支持所有本地书籍、书源与 ZIP 备份（含 `.item` 兜底，确保绝不置灰）。
    static let allImportableTypes: [UTType] = {
        var types: [UTType] = [.item, .zip, .archive, .data, .plainText, .text, .pdf, .json]
        for ext in ["epub", "mobi", "azw3", "cbz", "docx", "md", "markdown"] {
            if let ut = UTType(filenameExtension: ext), !types.contains(ut) {
                types.append(ut)
            }
        }
        if let pkZip = UTType("com.pkware.zip-archive"), !types.contains(pkZip) {
            types.append(pkZip)
        }
        return types
    }()

    /// 支持导入本地自定义字体（`.ttf` / `.otf` / `.ttc`）。
    static let fontTypes: [UTType] = {
        var types: [UTType] = [.font, .data, .item]
        for ext in ["ttf", "otf", "ttc"] {
            if let ut = UTType(filenameExtension: ext), !types.contains(ut) {
                types.insert(ut, at: 0)
            }
        }
        return types
    }()

    /// 专用于 ZIP 备份导入的类型集合（兼容 `public.zip-archive` / `com.pkware.zip-archive` / `public.archive` / `public.data` / `public.item`）。
    static let zipArchiveTypes: [UTType] = {
        var types: [UTType] = [.zip, .archive, .data, .item]
        if let pkZip = UTType("com.pkware.zip-archive") { types.insert(pkZip, at: 0) }
        if let extZip = UTType(filenameExtension: "zip") { types.insert(extZip, at: 0) }
        return types
    }()

    let contentTypes: [UTType]
    let allowsMultipleSelection: Bool
    let onPick: ([URL]) -> Void
    var onCancel: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        let onCancel: (() -> Void)?

        init(onPick: @escaping ([URL]) -> Void, onCancel: (() -> Void)?) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel?()
        }
    }
}
