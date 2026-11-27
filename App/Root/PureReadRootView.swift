import SwiftUI

enum PureReadTab: Hashable {
    case bookshelf
    case search
    case sources
    case settings
}

struct PureReadRootView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @State private var selectedTab: PureReadTab = .bookshelf

    var body: some View {
        TabView(selection: $selectedTab) {
            PureReadBookshelfView()
                .tabItem {
                    Label("书架", systemImage: "books.vertical")
                }
                .tag(PureReadTab.bookshelf)

            PureReadSearchView()
                .tabItem {
                    Label("找书", systemImage: "magnifyingglass")
                }
                .tag(PureReadTab.search)

            PureReadSourcesView()
                .tabItem {
                    Label("书源", systemImage: "shippingbox")
                }
                .tag(PureReadTab.sources)

            PureReadSettingsView()
                .tabItem {
                    Label("我的", systemImage: "person.crop.circle")
                }
                .tag(PureReadTab.settings)
        }
        .tint(Color(red: 0.19, green: 0.42, blue: 0.36))
    }
}

struct PureReadLabeledRow: View {
    let title: String
    let value: String

    init(_ title: String, value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}
