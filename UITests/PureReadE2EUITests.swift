import XCTest

@MainActor
final class PureReadE2EUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func pickZipInDocumentPicker(app: XCUIApplication, fileNamePrefix: String, expectsOpenButton: Bool) {
        // 等待原生 UIDocumentPickerViewController 出现（兼容中英文系统语言）
        let cancelBtn = app.buttons["取消"].exists ? app.buttons["取消"] : app.buttons["Cancel"]
        if !cancelBtn.waitForExistence(timeout: 8) {
            // 部分系统版本在导航栏或弹出层展示文件列表
            XCTAssertTrue(app.collectionViews.firstMatch.waitForExistence(timeout: 8), "文件选择器未能弹出")
        }

        // 若未直接看到目标文件，尝试切到「浏览 / Browse」->「我的 iPhone / On My iPhone」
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
            for label in ["Downloads", "下载项"] {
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

        // 多选模式下需要再点右上角「打开 / Open」
        if expectsOpenButton {
            for openTitle in ["打开", "Open"] {
                let openBtn = app.navigationBars.buttons[openTitle].firstMatch
                if openBtn.exists && openBtn.isEnabled {
                    openBtn.tap()
                    break
                }
            }
        }
    }

    private func saveScreenshot(named name: String) {
        let dir = URL(fileURLWithPath: "/tmp/pureread-ui-screenshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = XCUIScreen.main.screenshot().pngRepresentation
        try? data.write(to: dir.appendingPathComponent("\(name).png"))
    }

    func test01_BookshelfPickerImportsRealTXTZipAndOpensReader() {
        let app = XCUIApplication()
        app.launch()

        // 1. 书架点击「+」打开原生文件选择器并实际点选 PureReadTestBook.zip
        let importBtn = app.buttons["bookshelf.importButton"]
        XCTAssertTrue(importBtn.waitForExistence(timeout: 8), "未找到书架导入按钮")
        importBtn.tap()

        pickZipInDocumentPicker(app: app, fileNamePrefix: "PureReadTestBook", expectsOpenButton: true)

        // 关闭导入完成提示弹窗（若有）
        let okBtn = app.alerts.buttons["确定"]
        if okBtn.waitForExistence(timeout: 8) {
            okBtn.tap()
        }

        // 2. 验证从 ZIP 解压出的书籍真正出现在书架上
        let importedBook = app.staticTexts["汉高祖实录测试"].firstMatch
        XCTAssertTrue(importedBook.waitForExistence(timeout: 8), "ZIP 导入的书籍未出现在书架上")
        saveScreenshot(named: "01-bookshelf-after-zip-import")

        // 3. 点击打开阅读器，验证原生可选正文画布渲染 + 翻页手势 + 唤出菜单
        importedBook.tap()
        let textView = app.textViews.firstMatch
        XCTAssertTrue(textView.waitForExistence(timeout: 8), "阅读器原生文本画布未渲染")
        saveScreenshot(named: "02-reader-page")

        // 左滑翻页（不触发误点）
        textView.swipeLeft()
        sleep(1)

        // 单击中部唤出阅读菜单
        let centerCoord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        centerCoord.tap()

        // 4. 验证升级后的阅读器目录抽屉与半屏阅读设置
        let tocBtn = app.buttons["目录"].firstMatch
        XCTAssertTrue(tocBtn.waitForExistence(timeout: 5), "阅读器菜单未展示「目录」按钮")
        tocBtn.tap()
        XCTAssertTrue(app.staticTexts["阅读"].waitForExistence(timeout: 4), "目录抽屉缺少阅读状态筛选")
        XCTAssertTrue(app.staticTexts["离线"].waitForExistence(timeout: 4), "目录抽屉缺少离线状态筛选")
        saveScreenshot(named: "02b-reader-toc-drawer")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'xmark' OR label == 'Close' OR label == '关闭'")).firstMatch.tap()
        sleep(1)
        centerCoord.tap()

        let settingsBtn = app.buttons["设置"].firstMatch
        XCTAssertTrue(settingsBtn.waitForExistence(timeout: 5), "阅读器菜单未展示「设置」按钮")
        settingsBtn.tap()
        let appearanceTab = app.buttons["外观"].firstMatch
        XCTAssertTrue(appearanceTab.waitForExistence(timeout: 5), "阅读设置缺少「外观」分栏")
        appearanceTab.tap()
        saveScreenshot(named: "02c-reader-settings-appearance")
        app.buttons["完成"].firstMatch.tap()

        // 5. 硬断言：打开沉浸听书，校验底部 5 键统一文字标签
        let audioBtn = app.buttons["reader.audioButton"].firstMatch
        XCTAssertTrue(audioBtn.waitForExistence(timeout: 6), "阅读器菜单未展示「朗读」按钮")
        audioBtn.tap()
        for label in ["倍速", "定时", "氛围", "声源", "设置"] {
            XCTAssertTrue(app.staticTexts[label].waitForExistence(timeout: 5), "听书底部缺少统一文字标签：\(label)")
        }
        saveScreenshot(named: "03-audio-5button-sheet")
        let closeAudio = app.buttons["收起"].firstMatch
        XCTAssertTrue(closeAudio.waitForExistence(timeout: 4), "听书面板缺少「收起」按钮")
        closeAudio.tap()

        // 6. 硬断言：打开 AI 伴读，校验 3 栏（对话 / 人物 / 全书）清爽切换
        let aiBtn = app.buttons["reader.aiButton"].firstMatch
        XCTAssertTrue(aiBtn.waitForExistence(timeout: 6), "阅读器菜单未展示「AI」按钮")
        aiBtn.tap()
        for tab in ["对话", "人物", "全书"] {
            let seg = app.buttons[tab].firstMatch
            XCTAssertTrue(seg.waitForExistence(timeout: 5), "AI 伴读缺少分栏：\(tab)")
            seg.tap()
        }
        saveScreenshot(named: "04-ai-companion-sheet")
        let closeAI = app.buttons["收起"].firstMatch
        XCTAssertTrue(closeAI.waitForExistence(timeout: 4), "AI 面板缺少「收起」按钮")
        closeAI.tap()
    }

    func test02_SearchSourcesStatsKnowledgeAndBackupZIPRestore() {
        let app = XCUIApplication()
        app.launch()

        // 1. 校验「找书」发现中心与书源管理（无嵌套双导航栏）
        let searchTab = app.tabBars.buttons["找书"]
        XCTAssertTrue(searchTab.waitForExistence(timeout: 8), "未找到「找书」标签页")
        searchTab.tap()
        XCTAssertTrue(app.staticTexts["发现与扩展书库"].waitForExistence(timeout: 5), "找书页缺少发现中心卡片")
        saveScreenshot(named: "05-search-discovery")

        app.staticTexts["书源管理"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["书源管理"].waitForExistence(timeout: 5), "书源管理导航栏未正常展示")
        saveScreenshot(named: "06-sources-manager")

        // 2. 切换「我的」并依次验证「阅读统计」「笔记与摘录」和「同步与备份」ZIP 恢复
        let mineTab = app.tabBars.buttons["我的"]
        XCTAssertTrue(mineTab.waitForExistence(timeout: 8), "未找到「我的」标签页")
        mineTab.tap()

        for section in ["我的阅读", "阅读偏好", "内容与来源", "应用与数据"] {
            XCTAssertTrue(app.staticTexts[section].waitForExistence(timeout: 5), "设置页缺少分组：\(section)")
        }
        saveScreenshot(named: "07-settings-card-layout")

        // 阅读统计（校验标题为「阅读统计」而非 2.5，含今日主卡与每日目标）
        app.staticTexts["阅读统计"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["阅读统计"].waitForExistence(timeout: 5), "阅读统计导航标题异常")
        XCTAssertTrue(app.staticTexts["每日阅读目标"].waitForExistence(timeout: 5), "阅读统计缺少每日目标卡")
        saveScreenshot(named: "08-statistics-dashboard")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 笔记与摘录（校验标题统一为「笔记与摘录」+ 3 分栏）
        app.staticTexts["笔记与摘录"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["笔记与摘录"].waitForExistence(timeout: 5), "笔记与摘录导航标题异常")
        XCTAssertTrue(app.buttons["每日回顾"].waitForExistence(timeout: 5), "笔记与摘录缺少「每日回顾」分栏")
        saveScreenshot(named: "09-knowledge-hub")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 同步与备份：在系统文件选择器中点选 PureReadTestBackup.zip
        app.staticTexts["同步与备份"].firstMatch.tap()
        let restoreBtn = app.buttons["sync.importZipButton"]
        if !restoreBtn.waitForExistence(timeout: 4) {
            app.swipeUp()
        }
        XCTAssertTrue(restoreBtn.waitForExistence(timeout: 6), "未找到从本地 .zip 备份恢复按钮")
        restoreBtn.tap()

        pickZipInDocumentPicker(app: app, fileNamePrefix: "PureReadTestBackup", expectsOpenButton: false)

        let restoredText = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已恢复'")).firstMatch
        XCTAssertTrue(restoredText.waitForExistence(timeout: 10), "ZIP 备份恢复后未显示成功结果")
        saveScreenshot(named: "10-backup-zip-restored")
    }
}
