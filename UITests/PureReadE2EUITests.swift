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

        // 4. 硬断言：打开沉浸听书，校验底部 5 键统一文字标签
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

        // 5. 硬断言：打开 AI 伴读，校验 3 栏（对话 / 人物 / 全书）清爽切换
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

    func test02_SettingsCardLayoutAndBackupZIPPickerRestore() {
        let app = XCUIApplication()
        app.launch()

        let mineTab = app.tabBars.buttons["我的"]
        XCTAssertTrue(mineTab.waitForExistence(timeout: 8), "未找到「我的」标签页")
        mineTab.tap()

        // 验证黑白卡片式「我的」页面 4 大分组与核心入口
        for section in ["我的阅读", "阅读偏好", "内容与来源", "应用与数据"] {
            XCTAssertTrue(app.staticTexts[section].waitForExistence(timeout: 5), "设置页缺少分组：\(section)")
        }
        for row in ["阅读统计", "笔记与摘录", "朗读设置", "AI 伴读", "书源管理", "替换净化", "同步与备份"] {
            XCTAssertTrue(app.staticTexts[row].exists, "设置页缺少入口：\(row)")
        }
        saveScreenshot(named: "05-settings-card-layout")

        // 进入「同步与备份」并点击「从本地 .zip 备份恢复」，在系统文件选择器中点选 PureReadTestBackup.zip
        app.staticTexts["同步与备份"].firstMatch.tap()
        let restoreBtn = app.buttons["sync.importZipButton"]
        if !restoreBtn.waitForExistence(timeout: 4) {
            app.swipeUp()
        }
        XCTAssertTrue(restoreBtn.waitForExistence(timeout: 6), "未找到从本地 .zip 备份恢复按钮")
        restoreBtn.tap()

        pickZipInDocumentPicker(app: app, fileNamePrefix: "PureReadTestBackup", expectsOpenButton: false)

        // 验证恢复成功状态提示出现（含具体恢复数量）
        let restoredText = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已恢复'")).firstMatch
        XCTAssertTrue(restoredText.waitForExistence(timeout: 10), "ZIP 备份恢复后未显示成功结果")
        saveScreenshot(named: "06-backup-zip-restored")
    }
}
