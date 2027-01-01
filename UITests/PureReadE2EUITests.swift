import XCTest

@MainActor
final class PureReadE2EUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func pickZipInDocumentPicker(app: XCUIApplication, fileNamePrefix: String, expectsOpenButton: Bool) {
        let cancelBtn = app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel"])).firstMatch
        if !cancelBtn.waitForExistence(timeout: 8) {
            XCTAssertTrue(app.collectionViews.firstMatch.waitForExistence(timeout: 8), "文件选择器未能弹出")
        }

        func findTargetCell() -> XCUIElement? {
            let pred = NSPredicate(format: "label CONTAINS[c] %@", fileNamePrefix)
            let cell = app.cells.matching(pred).firstMatch
            if cell.exists { return cell }
            let staticText = app.staticTexts.matching(pred).firstMatch
            if staticText.exists { return staticText }
            let btn = app.buttons.matching(pred).firstMatch
            if btn.exists { return btn }
            return nil
        }

        if findTargetCell() == nil {
            for label in ["浏览", "Browse"] {
                let tab = app.tabBars.buttons[label]
                if tab.exists { tab.tap(); sleep(1); break }
            }
        }
        if findTargetCell() == nil {
            for label in ["我的 iPhone", "On My iPhone", "我的 iPad", "On My iPad"] {
                let loc = app.cells.staticTexts[label].firstMatch
                if loc.waitForExistence(timeout: 2) {
                    loc.tap()
                    sleep(1)
                    break
                }
            }
        }
        if findTargetCell() == nil {
            for label in ["下载", "Downloads", "下载项"] {
                let loc = app.cells.staticTexts[label].firstMatch
                if loc.exists {
                    loc.tap()
                    sleep(1)
                    break
                }
            }
        }

        guard let target = findTargetCell() else {
            XCTFail("在系统文件选择器中未找到测试 ZIP 文件：\(fileNamePrefix)")
            return
        }
        XCTAssertTrue(target.isEnabled, "ZIP 文件在文件选择器中被置灰不可点击：\(fileNamePrefix)")
        target.tap()
        sleep(1)

        if expectsOpenButton {
            for openTitle in ["打开", "Open"] {
                let openBtn = app.navigationBars.buttons[openTitle].firstMatch
                if openBtn.exists && openBtn.isEnabled {
                    openBtn.tap()
                    sleep(1)
                    break
                }
            }
        }
        let stillPickerCancel = app.navigationBars.buttons["取消"].firstMatch
        if stillPickerCancel.exists {
            stillPickerCancel.tap()
            sleep(1)
        }
    }

    private func saveScreenshot(named name: String) {
        let dir = URL(fileURLWithPath: "/tmp/pureread-ui-screenshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = XCUIScreen.main.screenshot().pngRepresentation
        try? data.write(to: dir.appendingPathComponent("\(name).png"))
    }

    private func importSampleBook(_ app: XCUIApplication) {
        // 1. 书架点击右上角「…」菜单 -> 导入本地书籍 / ZIP，点选纯虚构测试包 PureReadSampleBook.zip
        let moreMenuBtn = app.buttons["bookshelf.moreMenuButton"].firstMatch
        XCTAssertTrue(moreMenuBtn.waitForExistence(timeout: 8), "未找到书架更多菜单按钮")
        moreMenuBtn.tap()
        let importMenuItem = app.buttons["导入本地书籍 / ZIP"].firstMatch
        XCTAssertTrue(importMenuItem.waitForExistence(timeout: 5), "书架菜单缺少「导入本地书籍 / ZIP」")
        importMenuItem.tap()

        pickZipInDocumentPicker(app: app, fileNamePrefix: "PureReadSampleBook", expectsOpenButton: true)

        let okBtn = app.alerts.buttons["确定"]
        if okBtn.waitForExistence(timeout: 8) {
            okBtn.tap()
        }
    }

    func test01_BookshelfPickerImportsRealTXTZipAndOpensReader() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-pureread.bookshelfSort", "最近添加",
            "-pureread.hideStatusBar", "YES",
            "-pureread.aiShowFloatingOrb", "YES"
        ]
        app.launch()

        importSampleBook(app)

        // 继续阅读区可能已有同名样书，从「想读」选择本次新导入的副本。
        let unreadFilter = app.buttons["想读"].firstMatch
        XCTAssertTrue(unreadFilter.waitForExistence(timeout: 5))
        saveScreenshot(named: "01-bookshelf-after-zip-import")
        unreadFilter.tap()
        let importedBook = app.staticTexts["青山行记测试"].firstMatch
        XCTAssertTrue(importedBook.waitForExistence(timeout: 8), "ZIP 导入的书籍未出现在书架上")

        // 3. 点击打开阅读器，验证原生可选正文画布渲染 + 正反向跟手翻页手势 + 点击翻页 + 唤出菜单与 AI 悬浮球
        importedBook.tap()
        let textView = app.textViews.firstMatch
        XCTAssertTrue(textView.waitForExistence(timeout: 8), "阅读器原生文本画布未渲染")
        saveScreenshot(named: "02-reader-page")

        let pageIndicator = app.staticTexts["reader.pageIndicator"].firstMatch
        let initialPageLabel = pageIndicator.waitForExistence(timeout: 5) ? pageIndicator.label : ""
        XCTAssertTrue(initialPageLabel.hasPrefix("1/"), "打开阅读器后首屏应停留在第 1 页，实际：\(initialPageLabel)")

        // 左滑翻下一页（必须在正文区内生效且实际页码推进到第 2 页）
        textView.swipeLeft()
        sleep(1)
        let afterSwipeLeftLabel = pageIndicator.label
        XCTAssertNotEqual(afterSwipeLeftLabel, initialPageLabel, "左滑翻页未生效！页码仍停留在 \(afterSwipeLeftLabel)")
        XCTAssertTrue(afterSwipeLeftLabel.hasPrefix("2/"), "左滑一次后应前进到第 2 页，实际：\(afterSwipeLeftLabel)")
        saveScreenshot(named: "02-reader-after-swipe-left")

        // 右滑返回上一页（必须回到第 1 页）
        textView.swipeRight()
        sleep(1)
        let afterSwipeRightLabel = pageIndicator.label
        XCTAssertEqual(afterSwipeRightLabel, initialPageLabel, "右滑回翻未生效！页码为 \(afterSwipeRightLabel)，预期 \(initialPageLabel)")
        saveScreenshot(named: "02-reader-after-swipe-right")

        // 右侧点击翻页推进到第 2 页
        let rightTap = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        rightTap.tap()
        sleep(1)
        let afterTapRightLabel = pageIndicator.label
        XCTAssertTrue(afterTapRightLabel.hasPrefix("2/"), "右侧点击翻页应前进到第 2 页，实际：\(afterTapRightLabel)")
        saveScreenshot(named: "02-reader-after-tap-right")

        // 模拟单手弧线轻滑（略带纵向偏移）回翻到第 1 页，再从右侧页边距区域左滑翻到第 2 页
        let arcStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.55))
        let arcEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.45))
        arcStart.press(forDuration: 0.02, thenDragTo: arcEnd)
        sleep(1)
        XCTAssertTrue(pageIndicator.label.hasPrefix("1/"), "单手微斜右滑应回翻到第 1 页，实际：\(pageIndicator.label)")

        let marginStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.50))
        let marginEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.52))
        marginStart.press(forDuration: 0.02, thenDragTo: marginEnd)
        sleep(1)
        XCTAssertTrue(pageIndicator.label.hasPrefix("2/"), "从右侧页边距左滑应翻到第 2 页，实际：\(pageIndicator.label)")

        // 验证第 2 页正文长按选区仍正常弹出（滑动翻页绝不抢占长按选词）
        textView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).press(forDuration: 0.9)
        sleep(1)
        saveScreenshot(named: "02-reader-page2-selection")
        XCTAssertTrue(
            app.buttons["复制"].firstMatch.waitForExistence(timeout: 3)
                || app.buttons["取消"].firstMatch.exists,
            "修复滑动翻页后，长按正文选区菜单必须依然正常弹出"
        )
        if app.buttons["取消"].firstMatch.exists {
            app.buttons["取消"].firstMatch.tap()
            sleep(1)
        }

        let centerCoord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let readingFrame = textView.frame
        centerCoord.tap()
        sleep(1)
        let bookmarkBtn = app.buttons["reader.bookmarkButton"].firstMatch
        XCTAssertTrue(bookmarkBtn.waitForExistence(timeout: 5), "阅读器顶栏缺少一键书签按钮")
        XCTAssertEqual(textView.frame, readingFrame, "弹出菜单时正文画布不应移位或重新布局")
        bookmarkBtn.tap()
        saveScreenshot(named: "02a-reader-menu")

        // 4. 验证左侧全高三标签目录抽屉（目录 / 书签 / 划线 + 筛选菜单）
        let tocBtn = app.buttons["目录"].firstMatch
        XCTAssertTrue(tocBtn.waitForExistence(timeout: 5), "阅读器菜单未展示「目录」按钮")
        tocBtn.tap()
        XCTAssertTrue(app.buttons["书签"].waitForExistence(timeout: 4), "目录抽屉缺少「书签」分栏")
        XCTAssertTrue(app.buttons["划线"].waitForExistence(timeout: 4), "目录抽屉缺少「划线」分栏")
        XCTAssertTrue(app.buttons["toc.filterMenu"].waitForExistence(timeout: 4), "目录抽屉缺少状态筛选菜单")
        saveScreenshot(named: "02b-reader-toc-drawer")
        let drawerDragStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: 0.37))
        let drawerDragShort = app.coordinate(withNormalizedOffset: CGVector(dx: 0.58, dy: 0.37))
        drawerDragStart.press(forDuration: 0.05, thenDragTo: drawerDragShort, withVelocity: .slow, thenHoldForDuration: 0.2)
        let closeDirectory = app.buttons["关闭目录"].firstMatch
        XCTAssertTrue(closeDirectory.exists, "短拖后目录应回到原位")
        let drawerDragEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.26, dy: 0.37))
        drawerDragStart.press(forDuration: 0.05, thenDragTo: drawerDragEnd, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(closeDirectory.waitForNonExistence(timeout: 4), "拖过阈值应关闭目录")
        sleep(1)
        centerCoord.tap()

        // 5. 验证两级阅读设置（快捷设置 -> 更多设置 4 分类）
        let settingsBtn = app.buttons["设置"].firstMatch
        XCTAssertTrue(settingsBtn.waitForExistence(timeout: 5), "阅读器菜单未展示「设置」按钮")
        settingsBtn.tap()
        let moreBtn = app.buttons["reader.moreSettingsButton"].firstMatch
        XCTAssertTrue(moreBtn.waitForExistence(timeout: 5), "快捷阅读设置缺少「更多设置」入口")
        saveScreenshot(named: "02c-reader-quick-settings")
        moreBtn.tap()
        let pagingTab = app.buttons["翻页"].firstMatch
        XCTAssertTrue(pagingTab.waitForExistence(timeout: 5), "更多设置缺少「翻页」分栏")
        pagingTab.tap()
        saveScreenshot(named: "02d-reader-more-settings")
        app.buttons["返回"].firstMatch.tap()
        app.buttons["完成"].firstMatch.tap()
        sleep(1)
        centerCoord.tap()

        // 6. 拖动听书悬浮球只改变停靠位置，随后轻点才开始朗读。
        let audioBtn = app.buttons["reader.audioButton"].firstMatch
        XCTAssertTrue(audioBtn.waitForExistence(timeout: 6), "阅读器菜单未展示听书悬浮球")
        let dragLeft = audioBtn.frame.midX > app.frame.midX
        let destination = app.coordinate(withNormalizedOffset: CGVector(dx: dragLeft ? 0.2 : 0.8, dy: 0.38))
        audioBtn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: destination, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertFalse(app.staticTexts["沉浸听书"].exists, "拖动松手不应开始朗读")
        XCTAssertEqual(audioBtn.frame.midX < app.frame.midX, dragLeft, "听书悬浮球应吸附到另一侧")
        let dockY = audioBtn.frame.midY
        audioBtn.tap()
        sleep(1)

        let immersiveBtn = app.buttons["沉浸听书"].firstMatch
        let immersiveText = app.staticTexts["沉浸听书"].firstMatch
        XCTAssertTrue(immersiveText.waitForExistence(timeout: 6), "点击朗读后未展开听书快捷栏")
        let dock = app.buttons["收起听书浮窗"].firstMatch
        XCTAssertEqual(dock.frame.midX < app.frame.midX, dragLeft)
        XCTAssertEqual(dock.frame.midY, dockY, accuracy: 2, "展开播控应保持悬浮球的停靠高度")
        saveScreenshot(named: "03b-reader-chrome-speech-row")

        // 从阅读页切档，进入沉浸页后应继续使用同一档位。
        let levelButton = app.buttons["精听"].firstMatch
        levelButton.tap()
        let brief = app.buttons["速览"].firstMatch
        XCTAssertTrue(brief.waitForExistence(timeout: 4))
        brief.tap()
        XCTAssertTrue(brief.isSelected)
        app.buttons["完成"].firstMatch.tap()
        XCTAssertEqual(levelButton.value as? String, "速览")

        if immersiveBtn.exists {
            immersiveBtn.tap()
        } else {
            immersiveText.tap()
        }
        for label in ["倍速", "定时", "氛围", "精听", "声源"] {
            XCTAssertTrue(app.staticTexts[label].waitForExistence(timeout: 5), "听书底部缺少统一文字标签：\(label)")
        }
        for label in ["目录", "设置"] {
            XCTAssertTrue(app.buttons[label].firstMatch.isHittable, "沉浸听书页头无法点击\(label)")
        }
        saveScreenshot(named: "03-audio-fullscreen")

        levelButton.tap()
        XCTAssertTrue(brief.waitForExistence(timeout: 4))
        XCTAssertTrue(brief.isSelected)
        saveScreenshot(named: "03d-listening-levels")
        app.buttons["全文"].firstMatch.tap()
        XCTAssertTrue(app.buttons["全文"].firstMatch.isSelected)
        app.buttons["完成"].firstMatch.tap()

        // 验证「声源」直达声音选择页（不再与「设置」重复）
        app.staticTexts["声源"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["选择声音"].waitForExistence(timeout: 5), "点击声源未进入独立声音选择器")
        app.buttons["完成"].firstMatch.tap()
        sleep(1)

        let collapseAudio = app.buttons["收起"].firstMatch
        XCTAssertTrue(collapseAudio.waitForExistence(timeout: 4), "全屏听书缺少顶部收起按钮")
        collapseAudio.tap()
        sleep(1)
        XCTAssertEqual(levelButton.value as? String, "全文")

        // 关闭阅读菜单后验证页内悬浮听书胶囊
        centerCoord.tap()
        sleep(1)
        XCTAssertTrue(app.buttons["展开沉浸听书"].waitForExistence(timeout: 5), "阅读页内缺少朗读悬浮胶囊")
        saveScreenshot(named: "03c-reader-floating-audio-capsule")
        app.buttons["停止朗读"].firstMatch.tap()
        sleep(1)
        centerCoord.tap()

        // 验证当前问书入口、默认空输入保护及可逆的推测开关。
        let aiBtn = app.buttons["reader.aiButton"].firstMatch
        XCTAssertTrue(aiBtn.waitForExistence(timeout: 6), "呼出菜单后未展示 AI 入口")
        aiBtn.tap()
        let sessions = app.buttons["会话列表"].firstMatch
        XCTAssertTrue(sessions.waitForExistence(timeout: 6))
        let send = app.buttons["发送"].firstMatch
        XCTAssertTrue(send.exists)
        XCTAssertFalse(send.isEnabled)
        let more = app.buttons["更多提问选项"].firstMatch
        more.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let speculationLabels = ["允许推测", "只按原文回答"]
        let before = speculationLabels.first { app.buttons[$0].firstMatch.waitForExistence(timeout: 2) } ?? ""
        let after = before == speculationLabels[0] ? speculationLabels[1] : speculationLabels[0]
        app.buttons[before].firstMatch.tap()
        more.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons[after].firstMatch.waitForExistence(timeout: 4))
        app.buttons[after].firstMatch.tap()
        saveScreenshot(named: "04-ai-companion")
        sessions.tap()
        let closeSessions = app.buttons["关闭会话列表"]
        XCTAssertTrue(closeSessions.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["新对话"].exists)
        saveScreenshot(named: "04b-ai-session-drawer")
        closeSessions.tap()
        XCTAssertTrue(closeSessions.waitForNonExistence(timeout: 4))
        let closeCompanion = app.buttons["关闭伴读"]
        XCTAssertTrue(closeCompanion.waitForExistence(timeout: 4))
        closeCompanion.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(closeCompanion.waitForNonExistence(timeout: 4), "会话抽屉关闭后应能退出伴读")

    }

    func test02_SearchSourcesStatsKnowledgeAndBackupZIPRestore() {
        let app = XCUIApplication()
        app.launch()

        // 校验「找书」入口、书源管理及原生侧滑返回。
        let searchTab = app.tabBars.buttons["找书"]
        XCTAssertTrue(searchTab.waitForExistence(timeout: 8), "未找到「找书」标签页")
        searchTab.tap()
        XCTAssertTrue(app.staticTexts["按书源浏览"].waitForExistence(timeout: 5), "找书页缺少「按书源浏览」卡片")
        XCTAssertTrue(app.staticTexts["OPDS 书库"].waitForExistence(timeout: 5), "找书页缺少「OPDS 书库」卡片")
        saveScreenshot(named: "05-search-discovery")

        app.staticTexts["管理书源"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["书源管理"].waitForExistence(timeout: 5), "书源管理导航栏未正常展示")
        saveScreenshot(named: "06-sources-manager")
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.44))
        let shortBack = app.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.44))
        edge.press(forDuration: 0.05, thenDragTo: shortBack, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(app.navigationBars["书源管理"].exists, "短拖应取消返回")
        let fullBack = app.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.44))
        edge.press(forDuration: 0.05, thenDragTo: fullBack, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(app.staticTexts["按书源浏览"].waitForExistence(timeout: 5), "左边缘拖动应回到找书")

        // 2. 切换「我的」并校验完整分组（阅读记录 / 朗读设置 / AI / 高级设置）
        let mineTab = app.tabBars.buttons["我的"]
        XCTAssertTrue(mineTab.waitForExistence(timeout: 8), "未找到「我的」标签页")
        mineTab.tap()

        for row in ["阅读记录", "阅读统计", "笔记与摘录", "AI", "朗读设置", "书源管理", "同步与备份", "高级设置"] {
            if !app.staticTexts[row].exists {
                app.swipeUp()
            }
            XCTAssertTrue(app.staticTexts[row].waitForExistence(timeout: 4), "「我的」页面缺少入口：\(row)")
        }
        app.swipeDown()
        saveScreenshot(named: "07-settings-card-layout")

        // 3. 阅读统计（校验今日主卡 + 周/月/年/全部 + 76pt 目标环 + 底部热力图）
        app.staticTexts["阅读统计"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["阅读统计"].waitForExistence(timeout: 5), "阅读统计导航标题异常")
        XCTAssertTrue(app.staticTexts["每日阅读目标"].waitForExistence(timeout: 5), "阅读统计缺少每日目标卡")
        saveScreenshot(named: "08-statistics-top")
        app.swipeUp()
        saveScreenshot(named: "08b-statistics-heatmap")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 4. 笔记与摘录（校验 4 统计条 + 4 分栏 + 真实书签页）
        app.staticTexts["笔记与摘录"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["笔记与摘录"].waitForExistence(timeout: 5), "笔记与摘录导航标题异常")
        XCTAssertTrue(app.buttons["每日回顾"].waitForExistence(timeout: 5), "笔记与摘录缺少「每日回顾」分栏")
        saveScreenshot(named: "09-knowledge-hub")
        app.buttons["书签"].firstMatch.tap()
        sleep(1)
        saveScreenshot(named: "09b-knowledge-bookmarks")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 4b. AI 设置（校验阅读联动和用量入口）
        app.staticTexts["AI"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["AI"].waitForExistence(timeout: 5), "AI 设置导航标题异常")
        let usage = app.staticTexts["本地使用统计与用量"]
        for _ in 0..<3 where !usage.isHittable { app.swipeUp() }
        XCTAssertTrue(usage.isHittable, "AI 设置缺少用量入口")
        saveScreenshot(named: "09c-ai-settings")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 4c. 朗读设置（校验声音 / 对话表现 / 语速 / 试听 / 更多播放设置已清除假开关）
        app.staticTexts["朗读设置"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["朗读设置"].waitForExistence(timeout: 5), "朗读设置导航标题异常")
        XCTAssertTrue(app.staticTexts["默认声音"].waitForExistence(timeout: 5), "朗读设置缺少「默认声音」")
        XCTAssertTrue(app.staticTexts["管理朗读服务"].waitForExistence(timeout: 4), "朗读设置缺少「管理朗读服务」")
        XCTAssertFalse(app.staticTexts["对话使用不同声音"].exists, "未接线的对话多音色假开关应已移除")
        saveScreenshot(named: "09d-tts-settings")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 4d. 存储空间（校验永久离线下载与临时阅读缓存真实体积行）
        if !app.staticTexts["存储空间"].exists { app.swipeUp() }
        app.staticTexts["存储空间"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["存储空间"].waitForExistence(timeout: 5), "存储空间导航标题异常")
        XCTAssertTrue(app.staticTexts["离线下载（永久保留）"].waitForExistence(timeout: 4), "存储空间缺少永久下载占用展示")
        XCTAssertTrue(app.staticTexts["临时阅读缓存"].waitForExistence(timeout: 4), "存储空间缺少临时缓存占用展示")
        saveScreenshot(named: "09e-storage-maintenance")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 5. 同步与备份（校验常用预设 + ZIP 备份恢复）
        if !app.staticTexts["同步与备份"].exists {
            app.swipeUp()
        }
        app.staticTexts["同步与备份"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["常用预设"].waitForExistence(timeout: 5), "同步与备份缺少「常用预设」卡片")
        saveScreenshot(named: "10a-sync-webdav")

        let restoreBtn = app.buttons["sync.importZipButton"]
        for _ in 0..<3 where !restoreBtn.exists {
            app.swipeUp()
        }
        XCTAssertTrue(restoreBtn.waitForExistence(timeout: 6), "未找到从本地 .zip 备份恢复按钮")
        restoreBtn.tap()

        pickZipInDocumentPicker(app: app, fileNamePrefix: "PureReadTestBackup", expectsOpenButton: false)

        let restoredText = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已恢复'")).firstMatch
        XCTAssertTrue(restoredText.waitForExistence(timeout: 10), "ZIP 备份恢复后未显示成功结果")
        saveScreenshot(named: "10b-backup-zip-restored")

        // 6. 返回「我的」顶层后切回书架，打开刚恢复的在线书籍，验证底栏「换源」按钮与换源半浮窗
        app.navigationBars.buttons.element(boundBy: 0).tap()
        sleep(1)
        app.tabBars.buttons["书架"].tap()
        let onlineBook = app.staticTexts["备份恢复测试书"].firstMatch
        if onlineBook.waitForExistence(timeout: 6) {
            onlineBook.tap()
            sleep(1)
            let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            center.tap()
            let changeSourceBtn = app.buttons["reader.changeSourceButton"].firstMatch
            XCTAssertTrue(changeSourceBtn.waitForExistence(timeout: 5), "在线书籍阅读器底栏缺少「换源」按钮")
            changeSourceBtn.tap()
            XCTAssertTrue(app.staticTexts["当前书源"].waitForExistence(timeout: 5), "换源面板未正常弹出")
            saveScreenshot(named: "11-reader-change-source")
            app.buttons["取消"].firstMatch.tap()
        }
    }
}
