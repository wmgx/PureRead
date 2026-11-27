# 纯阅（PureRead）

一款面向 iOS / iPadOS 15+、采用 Swift 6 严格并发构建的现代化模块化阅读器核心与客户端架构。

## 核心架构

PureRead 采用零循环依赖的分层 Swift Package 架构，全部核心模块独立自研：

| 模块 | 职责 | 关键设计 |
| --- | --- | --- |
| `PureReadFoundation` | 零外部依赖底座 | `LockedBox` 并发原语、划线批注与定位模型、表驱动 IANA `PureReadTextDecoder`、`PureJSONValue`、存储/网络/搜书/诊断协议 |
| `PureReadStorage` | 高并发持久化引擎 | **1-Writer + N-Reader WAL 读写分离连接池**、LRU 预处理语句缓存、繁简/单字/防剧透/BM25 并发 FTS5、TTL 键值存储 |
| `PureReadNetwork` | 隔离型中间件网络栈 | **按书源 `scopeID` 隔离的 RFC 6265 CookieJar**、Per-Host 并发/速率流控与自动熔断器、洋葱中间件管线（日志/重试/流控/Cookie/WAF）、跨源重定向凭证剥离 |
| `PureReadSearch` | 自适应搜书调度引擎 | EWMA 延迟与成功率遥测库、**按域名轮转错峰（Host-Interleaved Wave）+ 慢源槽位隔离**流式调度、多源质量优选增量去重聚合 |
| `PureReadModels` | 独立领域模型 | 书籍、章节、公开书源 JSON 规范、书签、阅读记录、净化替换规则、HTTP TTS 配置 |
| `PureReadLibrary` | 结构化书架与书源仓储 | 基于 WAL 连接池的结构化索引表与细粒度单行进度更新 |
| `PureReadRuleEngine` | 规则编译与执行引擎 | **AST 规则编译计划 LRU 缓存**、**可复用 `JSVirtualMachine` 池**、CSS/JSoup + XPath + JSONPath + Regex + JS 管道与 URL 模板构造器 |

## iOS / iPadOS 客户端（`App/`）

客户端工程由 [project.yml](project.yml) 经 XcodeGen 生成 [PureRead.xcodeproj](PureRead.xcodeproj)（Bundle ID `top.wmgx.purereader`，iOS / iPadOS 15.0+ Universal，Swift 6.0），包含：

- **四标签主界面与阅读器**：书架（本地 TXT 自动分章导入 + WAL 书库持久化）、找书（多书源流式聚合搜索）、书源（JSON 导入、开关管理、规则调试台与 AST/JS 池遥测）、我的（WAL 健康透视、数据库压缩、正文净化规则、运行诊断日志）与阅读器（5 套主题、抽屉目录、章节内 FTS5 搜索、系统朗读）。
- **独立自研原生引擎（`App/Engines/`）**：
  - `MetalPageCurlRenderer` + `PageCurlShaders.metal`（Metal 3D 仿真翻页）
  - `PDFVisionOCRService`（Vision 本地 PDF OCR 识别）
  - `ComicPanelDetector`（漫画分格检测）
  - `VoicePitchShifter` + `VoicePitchProfile`（Accelerate 实时变调与音高分析）
  - `AmbientNoisePlayer`（本地实时合成背景氛围白噪音及混音面板）
  - `ReaderVolumeKeyController`（硬件音量键翻页）

## 快速验证

```bash
# 运行全部核心模块单元测试
swift test

# 编译 iOS 模拟器客户端（可选：修改 project.yml 后运行 xcodegen generate）
xcodebuild -project PureRead.xcodeproj \
  -scheme PureRead \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  build CODE_SIGNING_ALLOWED=NO
```

## 依赖说明

第三方解析库均采用宽松开源协议：
- [SwiftSoup](https://github.com/scinfu/SwiftSoup)（MIT）
- [Kanna](https://github.com/tid-kijyun/Kanna)（MIT）
