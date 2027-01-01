import Foundation
import Combine
#if canImport(Security)
import Security
#endif
import PureReadFoundation
import PureReadLocalBook

// MARK: - OPDS Catalog Browser (OPDS 1.2 Atom XML + OPDS 2.0 JSON)

struct OPDSCatalogBookmark: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var url: String
    var username: String?
    var hasPassword: Bool
    var addedAt: Int64

    init(
        id: String = UUID().uuidString,
        name: String,
        url: String,
        username: String? = nil,
        hasPassword: Bool = false,
        addedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) {
        self.id = id
        self.name = name
        self.url = url
        let trimmedUser = username?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.username = (trimmedUser?.isEmpty == false) ? trimmedUser : nil
        self.hasPassword = hasPassword
        self.addedAt = addedAt
    }

    struct Preset: Identifiable, Sendable {
        let id: String
        let name: String
        let url: String
        let subtitle: String
    }

    static let recommendedPresets: [Preset] = [
        Preset(
            id: "standard-ebooks",
            name: "Standard Ebooks",
            url: "https://standardebooks.org/feeds/opds",
            subtitle: "精排公版英文电子书（EPUB）"
        ),
        Preset(
            id: "project-gutenberg",
            name: "Project Gutenberg",
            url: "https://m.gutenberg.org/ebooks.opds/",
            subtitle: "古登堡计划公版书库（OPDS 1.2）"
        )
    ]
}

enum OPDSKeychainHelper {
    private static let service = "top.wmgx.purereader.opds"

    static func readPassword(for account: String) -> String? {
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty else {
            return nil
        }
        return value
        #else
        return nil
        #endif
    }

    @discardableResult
    static func savePassword(_ password: String?, for account: String) -> Bool {
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        guard let password, !password.isEmpty else {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(password.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updated = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updated == errSecItemNotFound {
            let merged = query.merging(attributes) { _, new in new }
            return SecItemAdd(merged as CFDictionary, nil) == errSecSuccess
        }
        return updated == errSecSuccess
        #else
        return false
        #endif
    }

    static func deletePassword(for account: String) {
        _ = savePassword(nil, for: account)
    }
}

@MainActor
final class OPDSCatalogStore: ObservableObject {
    static let shared = OPDSCatalogStore()
    static let storageKey = "pureread.explore.opdsCatalogs.v1"

    @Published private(set) var catalogs: [OPDSCatalogBookmark] = []

    private let defaults: UserDefaults
    private let useKeychain: Bool
    private var inMemoryPasswords: [String: String] = [:]

    init(defaults: UserDefaults = .standard, useKeychain: Bool = false) {
        self.defaults = defaults
        self.useKeychain = useKeychain
        self.catalogs = Self.loadCatalogs(from: defaults)
    }

    static func normalizedURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.contains("://") { return trimmed }
        return "https://" + trimmed
    }

    @discardableResult
    func addCatalog(
        name: String,
        url: String,
        username: String? = nil,
        password: String? = nil
    ) -> OPDSCatalogBookmark? {
        let normalized = Self.normalizedURL(url)
        guard !normalized.isEmpty, URL(string: normalized) != nil else { return nil }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = URL(string: normalized)?.host ?? normalized
        let hasPassword = !(password?.isEmpty ?? true)
        let bookmark = OPDSCatalogBookmark(
            name: trimmedName.isEmpty ? fallbackName : trimmedName,
            url: normalized,
            username: username,
            hasPassword: hasPassword
        )
        if hasPassword, let password {
            storePassword(password, for: bookmark.id)
        }
        catalogs.append(bookmark)
        persist()
        return bookmark
    }

    func updateCatalog(_ updated: OPDSCatalogBookmark, newPassword: String? = nil, clearPassword: Bool = false) {
        guard let index = catalogs.firstIndex(where: { $0.id == updated.id }) else { return }
        var item = updated
        item.url = Self.normalizedURL(updated.url)
        if clearPassword {
            deleteStoredPassword(for: item.id)
            item.hasPassword = false
        } else if let newPassword, !newPassword.isEmpty {
            storePassword(newPassword, for: item.id)
            item.hasPassword = true
        }
        catalogs[index] = item
        persist()
    }

    func removeCatalog(_ catalog: OPDSCatalogBookmark) {
        let previous = catalogs.count
        catalogs.removeAll { $0.id == catalog.id }
        deleteStoredPassword(for: catalog.id)
        if catalogs.count != previous {
            persist()
        }
    }

    private static let passwordsStorageKey = "pureread.explore.opdsPasswords.v1"

    func password(for catalogID: String) -> String? {
        if let cached = inMemoryPasswords[catalogID] {
            return cached
        }
        let dict = defaults.dictionary(forKey: Self.passwordsStorageKey) as? [String: String]
        return dict?[catalogID]
    }

    private func storePassword(_ password: String, for catalogID: String) {
        inMemoryPasswords[catalogID] = password
        var dict = (defaults.dictionary(forKey: Self.passwordsStorageKey) as? [String: String]) ?? [:]
        dict[catalogID] = password
        defaults.set(dict, forKey: Self.passwordsStorageKey)
    }

    private func deleteStoredPassword(for catalogID: String) {
        inMemoryPasswords.removeValue(forKey: catalogID)
        var dict = (defaults.dictionary(forKey: Self.passwordsStorageKey) as? [String: String]) ?? [:]
        dict.removeValue(forKey: catalogID)
        defaults.set(dict, forKey: Self.passwordsStorageKey)
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(catalogs) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    private static func loadCatalogs(from defaults: UserDefaults) -> [OPDSCatalogBookmark] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([OPDSCatalogBookmark].self, from: data) else {
            return []
        }
        var seen = Set<String>()
        return decoded.filter { !$0.url.isEmpty && seen.insert($0.id).inserted }
    }
}

struct OPDSLink: Hashable, Sendable {
    let href: String
    let rel: String?
    let type: String?
    let title: String?
    let templated: Bool

    init(
        href: String,
        rel: String? = nil,
        type: String? = nil,
        title: String? = nil,
        templated: Bool = false
    ) {
        self.href = href
        self.rel = rel
        self.type = type
        self.title = title
        self.templated = templated
    }

    var isAcquisition: Bool {
        let r = (rel ?? "").lowercased()
        let t = (type ?? "").lowercased()
        if r.contains("acquisition") { return true }
        return fileExtension != nil && !isImage && !isNavigation
            && (t.contains("epub") || t.contains("pdf") || t.contains("cbz") || t.contains("comicbook")
                || t.contains("mobipocket") || t.contains("amazon.ebook") || t == "text/plain")
    }

    var isNavigation: Bool {
        let r = (rel ?? "").lowercased()
        let t = (type ?? "").lowercased()
        if r.contains("subsection") || r.contains("navigation") || r == "start" || r.contains("opds-spec.org/sort") || r.contains("opds-spec.org/featured") || r.contains("opds-spec.org/facet") {
            return true
        }
        return t.contains("application/atom+xml") || t.contains("application/opds+json")
    }

    var isImage: Bool {
        let r = (rel ?? "").lowercased()
        let t = (type ?? "").lowercased()
        return r.contains("opds-spec.org/image") || r == "cover" || t.hasPrefix("image/")
    }

    var isNextPage: Bool {
        (rel ?? "").lowercased() == "next"
    }

    var isSearch: Bool {
        (rel ?? "").lowercased() == "search"
    }

    var fileExtension: String? {
        let t = (type ?? "").lowercased()
        if t.contains("epub") { return "epub" }
        if t.contains("application/pdf") { return "pdf" }
        if t.contains("cbz") || t.contains("comicbook+zip") { return "cbz" }
        if t.contains("mobipocket") { return "mobi" }
        if t.contains("amazon.ebook") || t.contains("azw") { return "azw3" }
        if t == "text/plain" { return "txt" }
        if let url = URL(string: href) {
            let ext = url.pathExtension.lowercased()
            if PureReadMultiFormatParser.supportedExtensions.contains(ext) {
                return ext
            }
        }
        return nil
    }

    var formatLabel: String? {
        fileExtension?.uppercased()
    }
}

struct OPDSEntry: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let authors: [String]
    let summary: String?
    let coverURL: String?
    let navigationLink: OPDSLink?
    let acquisitionLinks: [OPDSLink]
    let updated: String?

    var isNavigationItem: Bool {
        acquisitionLinks.isEmpty && navigationLink != nil
    }

    var authorDisplay: String {
        authors.joined(separator: " / ")
    }

    var preferredAcquisitionLink: OPDSLink? {
        let priority = ["epub", "pdf", "cbz", "txt", "mobi", "azw3"]
        for ext in priority {
            if let match = acquisitionLinks.first(where: { $0.fileExtension == ext }) {
                return match
            }
        }
        return acquisitionLinks.first
    }
}

struct OPDSFeed: Equatable, Sendable {
    enum Format: String, Sendable {
        case opds1Atom
        case opds2JSON
    }

    let title: String
    let subtitle: String?
    let feedURL: String
    let entries: [OPDSEntry]
    let nextPageURL: String?
    let searchTemplateURL: String?
    let searchDescriptionURL: String?
    let format: Format
}

enum OPDSError: LocalizedError, Sendable {
    case invalidURL
    case httpStatus(Int)
    case invalidFeed(String)
    case downloadFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            "无效的 OPDS 目录地址。"
        case .httpStatus(let code):
            code == 401 || code == 403
                ? "OPDS 服务器需要身份验证（HTTP \(code)），请检查账号和密码。"
                : "OPDS 服务器返回错误（HTTP \(code)）。"
        case .invalidFeed(let detail):
            "无法解析 OPDS 目录：\(detail)"
        case .downloadFailed(let detail):
            "下载书籍失败：\(detail)"
        }
    }
}

enum OPDSParser {
    static func parse(data: Data, contentType: String? = nil, baseURL: URL?) throws -> OPDSFeed {
        let loweredCT = (contentType ?? "").lowercased()
        let firstNonWhitespace = data.first(where: { byte in
            byte != 0x20 && byte != 0x09 && byte != 0x0A && byte != 0x0D
        })
        if loweredCT.contains("json") || firstNonWhitespace == UInt8(ascii: "{") {
            return try parseOPDS2JSON(data: data, baseURL: baseURL)
        }
        return try parseOPDS1Atom(data: data, baseURL: baseURL)
    }

    static func resolveURL(_ href: String, against baseURL: URL?) -> String {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.contains("{") && trimmed.contains("}") {
            if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
                return trimmed
            }
            if let base = baseURL,
               let scheme = base.scheme,
               let host = base.host {
                let portPart = base.port.map { ":\($0)" } ?? ""
                if trimmed.hasPrefix("/") {
                    return "\(scheme)://\(host)\(portPart)\(trimmed)"
                }
                let baseDir = base.deletingLastPathComponent().absoluteString
                return baseDir.hasSuffix("/") ? baseDir + trimmed : baseDir + "/" + trimmed
            }
            return trimmed
        }
        if let resolved = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL {
            return resolved.absoluteString
        }
        return trimmed
    }

    static func buildSearchURL(template: String, query: String, baseURL: URL?) -> URL? {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return nil }
        var queryValueAllowed = CharacterSet.urlQueryAllowed
        queryValueAllowed.remove(charactersIn: "&=+#")
        let encoded = trimmedQuery.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? trimmedQuery
        var expanded = template
        if expanded.contains("{searchTerms}") {
            expanded = expanded.replacingOccurrences(of: "{searchTerms}", with: encoded)
        } else if expanded.contains("{searchTerms?}") {
            expanded = expanded.replacingOccurrences(of: "{searchTerms?}", with: encoded)
        } else if expanded.contains("{?query}") {
            expanded = expanded.replacingOccurrences(of: "{?query}", with: "?query=\(encoded)")
        } else if expanded.contains("{&query}") {
            expanded = expanded.replacingOccurrences(of: "{&query}", with: "&query=\(encoded)")
        } else if expanded.contains("{?searchTerms}") {
            expanded = expanded.replacingOccurrences(of: "{?searchTerms}", with: "?searchTerms=\(encoded)")
        } else if expanded.contains("{query}") {
            expanded = expanded.replacingOccurrences(of: "{query}", with: encoded)
        } else if let range = expanded.range(of: #"\{\?(query|searchTerms)(?:,[^}]+)?\}"#, options: .regularExpression) {
            let paramName = expanded[range].contains("searchTerms") ? "searchTerms" : "query"
            expanded.replaceSubrange(range, with: "?\(paramName)=\(encoded)")
        } else if let range = expanded.range(of: #"\{&(query|searchTerms)(?:,[^}]+)?\}"#, options: .regularExpression) {
            let paramName = expanded[range].contains("searchTerms") ? "searchTerms" : "query"
            expanded.replaceSubrange(range, with: "&\(paramName)=\(encoded)")
        } else if expanded.contains("?") {
            expanded += "&query=\(encoded)"
        } else {
            expanded += "?query=\(encoded)"
        }
        // Strip remaining optional OpenSearch tokens like {startPage?}
        expanded = expanded.replacingOccurrences(of: #"\{[^}]*\?\}"#, with: "", options: .regularExpression)
        let resolved = resolveURL(expanded, against: baseURL)
        return URL(string: resolved)
    }

    static func parseOpenSearchTemplate(data: Data, baseURL: URL?) -> String? {
        final class OpenSearchDelegate: NSObject, XMLParserDelegate {
            var atomTemplate: String?
            var fallbackTemplate: String?
            private var depth = 0
            private var elementCount = 0
            private static let maxDepth = 64
            private static let maxElements = 2_000

            func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
                parser.abortParsing()
            }
            func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
                parser.abortParsing()
            }
            func parser(_ parser: XMLParser, foundUnparsedEntityDeclarationWithName name: String, publicID: String?, systemID: String?, notationName: String?) {
                parser.abortParsing()
            }

            func parser(
                _ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]
            ) {
                depth += 1
                elementCount += 1
                if depth > Self.maxDepth || elementCount > Self.maxElements {
                    parser.abortParsing()
                    return
                }
                let name = elementName.lowercased()
                guard name == "url" || name.hasSuffix(":url") else { return }
                guard let template = attributeDict["template"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !template.isEmpty else { return }
                let type = (attributeDict["type"] ?? "").lowercased()
                if type.contains("atom+xml") || type.contains("opds") {
                    if atomTemplate == nil { atomTemplate = template }
                } else if fallbackTemplate == nil {
                    fallbackTemplate = template
                }
            }

            func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
                depth = max(0, depth - 1)
            }
        }
        let delegate = OpenSearchDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { return nil }
        guard let raw = delegate.atomTemplate ?? delegate.fallbackTemplate else { return nil }
        return resolveURL(raw, against: baseURL)
    }

    static func parseOPDS1Atom(data: Data, baseURL: URL?) throws -> OPDSFeed {
        final class AtomDelegate: NSObject, XMLParserDelegate {
            let baseURL: URL?
            var feedTitle = ""
            var feedSubtitle = ""
            var nextPageURL: String?
            var searchTemplateURL: String?
            var searchDescriptionURL: String?
            var entries: [OPDSEntry] = []

            private var insideEntry = false
            private var insideAuthor = false
            private var textBuffer = ""
            private var depth = 0
            private var elementCount = 0
            private static let maxDepth = 64
            private static let maxElements = 20_000
            private static let maxTextBufferChars = 262_144

            private var entryID = ""
            private var entryTitle = ""
            private var entryAuthors: [String] = []
            private var entrySummary = ""
            private var entryContent = ""
            private var entryUpdated = ""
            private var entryLinks: [OPDSLink] = []

            init(baseURL: URL?) {
                self.baseURL = baseURL
            }

            func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
                parser.abortParsing()
            }
            func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
                parser.abortParsing()
            }
            func parser(_ parser: XMLParser, foundUnparsedEntityDeclarationWithName name: String, publicID: String?, systemID: String?, notationName: String?) {
                parser.abortParsing()
            }

            func parser(
                _ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]
            ) {
                depth += 1
                elementCount += 1
                if depth > Self.maxDepth || elementCount > Self.maxElements {
                    parser.abortParsing()
                    return
                }
                let local = Self.localName(elementName)
                textBuffer = ""

                if local == "entry" {
                    insideEntry = true
                    insideAuthor = false
                    entryID = ""
                    entryTitle = ""
                    entryAuthors = []
                    entrySummary = ""
                    entryContent = ""
                    entryUpdated = ""
                    entryLinks = []
                    return
                }

                if insideEntry && local == "author" {
                    insideAuthor = true
                    return
                }

                if local == "link" {
                    guard let rawHref = attributeDict["href"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !rawHref.isEmpty else { return }
                    let resolvedHref = OPDSParser.resolveURL(rawHref, against: baseURL)
                    let rel = attributeDict["rel"]
                    let type = attributeDict["type"]
                    let title = attributeDict["title"]
                    let link = OPDSLink(href: resolvedHref, rel: rel, type: type, title: title)

                    if insideEntry {
                        entryLinks.append(link)
                    } else {
                        if link.isNextPage && nextPageURL == nil {
                            nextPageURL = resolvedHref
                        } else if link.isSearch {
                            let loweredType = (type ?? "").lowercased()
                            if loweredType.contains("opensearchdescription") {
                                if searchDescriptionURL == nil { searchDescriptionURL = resolvedHref }
                            } else if rawHref.contains("{") {
                                if searchTemplateURL == nil { searchTemplateURL = resolvedHref }
                            } else if searchDescriptionURL == nil {
                                searchDescriptionURL = resolvedHref
                            }
                        }
                    }
                }
            }

            func parser(_ parser: XMLParser, foundCharacters string: String) {
                if textBuffer.count + string.count > Self.maxTextBufferChars {
                    parser.abortParsing()
                    return
                }
                textBuffer += string
            }

            func parser(
                _ parser: XMLParser,
                didEndElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?
            ) {
                depth = max(0, depth - 1)
                let local = Self.localName(elementName)
                let cleaned = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)

                if insideEntry {
                    switch local {
                    case "entry":
                        finalizeEntry()
                        insideEntry = false
                    case "author":
                        insideAuthor = false
                    case "id":
                        if !cleaned.isEmpty { entryID = cleaned }
                    case "title":
                        if !cleaned.isEmpty { entryTitle = cleaned }
                    case "name":
                        if insideAuthor, !cleaned.isEmpty { entryAuthors.append(cleaned) }
                    case "summary":
                        if !cleaned.isEmpty { entrySummary = cleaned }
                    case "content":
                        if !cleaned.isEmpty { entryContent = cleaned }
                    case "updated":
                        if !cleaned.isEmpty { entryUpdated = cleaned }
                    default:
                        break
                    }
                } else {
                    switch local {
                    case "title":
                        if feedTitle.isEmpty, !cleaned.isEmpty { feedTitle = cleaned }
                    case "subtitle":
                        if feedSubtitle.isEmpty, !cleaned.isEmpty { feedSubtitle = cleaned }
                    default:
                        break
                    }
                }
                textBuffer = ""
            }

            private func finalizeEntry() {
                let acquisition = entryLinks.filter(\.isAcquisition)
                let cover = entryLinks.first(where: { ($0.rel ?? "").lowercased() == "http://opds-spec.org/image" })?.href
                    ?? entryLinks.first(where: { ($0.rel ?? "").lowercased() == "http://opds-spec.org/image/thumbnail" })?.href
                    ?? entryLinks.first(where: \.isImage)?.href
                let nav = entryLinks.first(where: { !$0.isAcquisition && !$0.isImage && $0.isNavigation })
                    ?? entryLinks.first(where: { !$0.isAcquisition && !$0.isImage && ($0.rel ?? "").isEmpty })
                let rawSummary = !entrySummary.isEmpty ? entrySummary : entryContent
                let plainSummary = rawSummary.isEmpty ? nil : Self.stripHTML(rawSummary)
                let resolvedID = !entryID.isEmpty ? entryID : (nav?.href ?? acquisition.first?.href ?? UUID().uuidString)
                let title = entryTitle.isEmpty ? "未命名条目" : entryTitle
                entries.append(
                    OPDSEntry(
                        id: resolvedID,
                        title: title,
                        authors: entryAuthors,
                        summary: plainSummary,
                        coverURL: cover,
                        navigationLink: nav,
                        acquisitionLinks: acquisition,
                        updated: entryUpdated.isEmpty ? nil : entryUpdated
                    )
                )
            }

            private static func localName(_ raw: String) -> String {
                if let colon = raw.lastIndex(of: ":") {
                    return String(raw[raw.index(after: colon)...]).lowercased()
                }
                return raw.lowercased()
            }

            private static func stripHTML(_ text: String) -> String {
                text.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
                    .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        let delegate = AtomDelegate(baseURL: baseURL)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            let reason = parser.parserError?.localizedDescription ?? "XML 格式错误"
            throw OPDSError.invalidFeed(reason)
        }
        return OPDSFeed(
            title: delegate.feedTitle.isEmpty ? (baseURL?.host ?? "OPDS 书库") : delegate.feedTitle,
            subtitle: delegate.feedSubtitle.isEmpty ? nil : delegate.feedSubtitle,
            feedURL: baseURL?.absoluteString ?? "",
            entries: delegate.entries,
            nextPageURL: delegate.nextPageURL,
            searchTemplateURL: delegate.searchTemplateURL,
            searchDescriptionURL: delegate.searchDescriptionURL,
            format: .opds1Atom
        )
    }

    static func parseOPDS2JSON(data: Data, baseURL: URL?) throws -> OPDSFeed {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw OPDSError.invalidFeed("JSON 根节点不是对象")
        }
        let metadata = root["metadata"] as? [String: Any] ?? [:]
        let feedTitle = (metadata["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let feedSubtitle = (metadata["subtitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let topLinks = parseOPDS2Links(root["links"], baseURL: baseURL)
        let nextPageURL = topLinks.first(where: \.isNextPage)?.href
        let searchLink = topLinks.first(where: \.isSearch)
        let searchTemplateURL: String? = if let searchLink,
            searchLink.templated || searchLink.href.contains("{") {
            searchLink.href
        } else {
            nil
        }
        let searchDescriptionURL: String? = (searchTemplateURL == nil) ? searchLink?.href : nil

        var entries: [OPDSEntry] = []

        // Parse top-level navigation items
        if let navigation = root["navigation"] as? [[String: Any]] {
            for nav in navigation {
                if let entry = parseOPDS2NavigationEntry(nav, baseURL: baseURL) {
                    entries.append(entry)
                }
            }
        }

        // Parse top-level publications
        if let publications = root["publications"] as? [[String: Any]] {
            for pub in publications {
                if let entry = parseOPDS2PublicationEntry(pub, baseURL: baseURL) {
                    entries.append(entry)
                }
            }
        }

        // Parse grouped feeds (OPDS 2.0 `groups`)
        if let groups = root["groups"] as? [[String: Any]] {
            for group in groups {
                if let groupNav = group["navigation"] as? [[String: Any]] {
                    for nav in groupNav {
                        if let entry = parseOPDS2NavigationEntry(nav, baseURL: baseURL) {
                            entries.append(entry)
                        }
                    }
                }
                if let groupPubs = group["publications"] as? [[String: Any]] {
                    for pub in groupPubs {
                        if let entry = parseOPDS2PublicationEntry(pub, baseURL: baseURL) {
                            entries.append(entry)
                        }
                    }
                }
                if (group["navigation"] == nil && group["publications"] == nil),
                   let groupMeta = group["metadata"] as? [String: Any],
                   let title = groupMeta["title"] as? String,
                   let link = parseOPDS2Links(group["links"], baseURL: baseURL).first {
                    entries.append(
                        OPDSEntry(
                            id: link.href,
                            title: title,
                            authors: [],
                            summary: groupMeta["subtitle"] as? String,
                            coverURL: nil,
                            navigationLink: link,
                            acquisitionLinks: [],
                            updated: nil
                        )
                    )
                }
            }
        }

        return OPDSFeed(
            title: (feedTitle?.isEmpty == false) ? feedTitle! : (baseURL?.host ?? "OPDS 书库"),
            subtitle: (feedSubtitle?.isEmpty == false) ? feedSubtitle : nil,
            feedURL: baseURL?.absoluteString ?? "",
            entries: entries,
            nextPageURL: nextPageURL,
            searchTemplateURL: searchTemplateURL,
            searchDescriptionURL: searchDescriptionURL,
            format: .opds2JSON
        )
    }

    private static func parseOPDS2Links(_ raw: Any?, baseURL: URL?) -> [OPDSLink] {
        guard let array = raw as? [[String: Any]] else { return [] }
        return array.compactMap { dict -> OPDSLink? in
            guard let rawHref = dict["href"] as? String, !rawHref.isEmpty else { return nil }
            let href = resolveURL(rawHref, against: baseURL)
            let rel: String?
            if let str = dict["rel"] as? String {
                rel = str
            } else if let arr = dict["rel"] as? [String] {
                rel = arr.first
            } else {
                rel = nil
            }
            let type = dict["type"] as? String
            let title = dict["title"] as? String
            let templated = dict["templated"] as? Bool ?? false
            return OPDSLink(href: href, rel: rel, type: type, title: title, templated: templated)
        }
    }

    private static func parseOPDS2NavigationEntry(_ dict: [String: Any], baseURL: URL?) -> OPDSEntry? {
        guard let rawHref = dict["href"] as? String, !rawHref.isEmpty else { return nil }
        let href = resolveURL(rawHref, against: baseURL)
        let title = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "分类"
        let link = OPDSLink(
            href: href,
            rel: (dict["rel"] as? String) ?? "subsection",
            type: (dict["type"] as? String) ?? "application/opds+json",
            title: title
        )
        return OPDSEntry(
            id: href,
            title: title,
            authors: [],
            summary: nil,
            coverURL: nil,
            navigationLink: link,
            acquisitionLinks: [],
            updated: nil
        )
    }

    private static func parseOPDS2PublicationEntry(_ dict: [String: Any], baseURL: URL?) -> OPDSEntry? {
        let meta = dict["metadata"] as? [String: Any] ?? [:]
        let title = localizedOPDS2String(meta["title"]) ?? "未命名书籍"
        let identifier = (meta["identifier"] as? String)
        let summary = localizedOPDS2String(meta["description"]) ?? localizedOPDS2String(meta["subtitle"])
        let updated = meta["modified"] as? String
        let authors = parseOPDS2Authors(meta["author"])
        let links = parseOPDS2Links(dict["links"], baseURL: baseURL)
        let images = parseOPDS2Links(dict["images"], baseURL: baseURL)
        let acquisition = links.filter(\.isAcquisition)
        let cover = images.first?.href ?? links.first(where: \.isImage)?.href
        let nav = links.first(where: { !$0.isAcquisition && !$0.isImage && $0.isNavigation })
        let id = identifier ?? acquisition.first?.href ?? nav?.href ?? UUID().uuidString
        return OPDSEntry(
            id: id,
            title: title,
            authors: authors,
            summary: summary,
            coverURL: cover,
            navigationLink: nav,
            acquisitionLinks: acquisition,
            updated: updated
        )
    }

    private static func localizedOPDS2String(_ raw: Any?) -> String? {
        if let str = raw as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let map = raw as? [String: String] {
            return map["zh"] ?? map["zh-CN"] ?? map["en"] ?? map.values.first
        }
        return nil
    }

    private static func parseOPDS2Authors(_ raw: Any?) -> [String] {
        if let str = raw as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? [] : [trimmed]
        }
        if let dict = raw as? [String: Any], let name = localizedOPDS2String(dict["name"]) {
            return [name]
        }
        if let array = raw as? [Any] {
            return array.compactMap { item -> String? in
                if let str = item as? String {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? nil : trimmed
                }
                if let dict = item as? [String: Any] {
                    return localizedOPDS2String(dict["name"])
                }
                return nil
            }
        }
        return []
    }
}

struct OPDSClient: Sendable {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func fetchFeed(
        url: URL,
        trustedOriginURL: URL? = nil,
        username: String? = nil,
        password: String? = nil
    ) async throws -> OPDSFeed {
        try Self.validateHTTPURL(url)
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.setValue("application/atom+xml, application/opds+json, application/json, application/xml;q=0.9, */*;q=0.8", forHTTPHeaderField: "Accept")
        applyBasicAuth(to: &request, targetURL: url, trustedOriginURL: trustedOriginURL ?? url, username: username, password: password)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw OPDSError.invalidFeed("无有效 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw OPDSError.httpStatus(http.statusCode)
        }
        let contentType = http.value(forHTTPHeaderField: "Content-Type")
        return try OPDSParser.parse(data: data, contentType: contentType, baseURL: http.url ?? url)
    }

    func resolveSearchTemplate(
        for feed: OPDSFeed,
        trustedOriginURL: URL? = nil,
        username: String? = nil,
        password: String? = nil
    ) async -> String? {
        if let direct = feed.searchTemplateURL, !direct.isEmpty {
            return direct
        }
        guard let descString = feed.searchDescriptionURL,
              let descURL = URL(string: descString),
              (try? Self.validateHTTPURL(descURL)) != nil else {
            return nil
        }
        let origin = trustedOriginURL ?? URL(string: feed.feedURL)
        var request = URLRequest(url: descURL, timeoutInterval: 15)
        applyBasicAuth(to: &request, targetURL: descURL, trustedOriginURL: origin, username: username, password: password)
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return nil
        }
        return OPDSParser.parseOpenSearchTemplate(data: data, baseURL: http.url ?? descURL)
    }

    func downloadBook(
        from url: URL,
        suggestedTitle: String,
        preferredExtension: String?,
        trustedOriginURL: URL? = nil,
        username: String? = nil,
        password: String? = nil
    ) async throws -> URL {
        try Self.validateHTTPURL(url)
        var request = URLRequest(url: url, timeoutInterval: 90)
        applyBasicAuth(to: &request, targetURL: url, trustedOriginURL: trustedOriginURL, username: username, password: password)
        let (tempURL, response) = try await session.download(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw OPDSError.downloadFailed("无有效 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw OPDSError.httpStatus(http.statusCode)
        }
        let resolvedExt = preferredExtension
            ?? Self.extensionFromContentType(http.value(forHTTPHeaderField: "Content-Type"))
            ?? Self.extensionFromFilename(http.suggestedFilename)
            ?? (url.pathExtension.isEmpty ? "epub" : url.pathExtension.lowercased())
        let safeBase = Self.sanitizedFilename(suggestedTitle.isEmpty ? "opds-book" : suggestedTitle)
        let destDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureReadOPDSDownloads", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        let destURL = destDir.appendingPathComponent("\(safeBase).\(resolvedExt)")
        if FileManager.default.fileExists(atPath: destURL.path) {
            try? FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.moveItem(at: tempURL, to: destURL)
        return destURL
    }

    private static func validateHTTPURL(_ url: URL) throws {
        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else {
            throw OPDSError.invalidURL
        }
    }

    static func isSameTrustedOrigin(target: URL, trustedOrigin: URL?) -> Bool {
        guard let trustedOrigin,
              let targetScheme = target.scheme?.lowercased(),
              let originScheme = trustedOrigin.scheme?.lowercased(),
              let targetHost = target.host?.lowercased(),
              let originHost = trustedOrigin.host?.lowercased() else {
            return false
        }
        // 严禁 HTTPS 降级为 HTTP
        if originScheme == "https" && targetScheme != "https" {
            return false
        }
        guard targetScheme == originScheme, targetHost == originHost else {
            return false
        }
        let targetPort = target.port ?? (targetScheme == "https" ? 443 : 80)
        let originPort = trustedOrigin.port ?? (originScheme == "https" ? 443 : 80)
        return targetPort == originPort
    }

    private func applyBasicAuth(
        to request: inout URLRequest,
        targetURL: URL,
        trustedOriginURL: URL?,
        username: String?,
        password: String?
    ) {
        guard let username, !username.isEmpty else { return }
        guard Self.isSameTrustedOrigin(target: targetURL, trustedOrigin: trustedOriginURL) else {
            return
        }
        let credentials = "\(username):\(password ?? "")"
        let encoded = Data(credentials.utf8).base64EncodedString()
        request.setValue("Basic \(encoded)", forHTTPHeaderField: "Authorization")
    }

    private static func extensionFromContentType(_ contentType: String?) -> String? {
        let ct = (contentType ?? "").lowercased()
        if ct.contains("epub") { return "epub" }
        if ct.contains("pdf") { return "pdf" }
        if ct.contains("cbz") || ct.contains("comicbook+zip") { return "cbz" }
        if ct.contains("mobipocket") { return "mobi" }
        if ct.contains("text/plain") { return "txt" }
        return nil
    }

    private static func extensionFromFilename(_ filename: String?) -> String? {
        guard let filename, !filename.isEmpty else { return nil }
        let ext = (filename as NSString).pathExtension.lowercased()
        return PureReadMultiFormatParser.supportedExtensions.contains(ext) ? ext : nil
    }

    private static func sanitizedFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "book" : String(cleaned.prefix(80))
    }
}
