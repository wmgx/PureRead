# 纯阅（PureRead）

一款面向 iOS / iPadOS 15+、采用 Swift 6 严格并发构建的独立现代化模块化阅读器核心与客户端。

## 核心模块化架构（11 个 SwiftPM 库）

PureRead 采用零循环依赖的分层 Swift Package 架构，全部核心模块独立自研：

| 模块 | 职责 | 关键设计 |
| --- | --- | --- |
| `PureReadFoundation` | 零外部依赖底座 | `LockedBox` 并发原语、划线批注与定位模型、表驱动 IANA `PureReadTextDecoder`、`PureJSONValue`、存储/网络/搜书/诊断协议 |
| `PureReadStorage` | 高并发持久化引擎 | **1-Writer + N-Reader WAL 读写分离连接池**、LRU 预处理语句缓存、繁简/单字/防剧透/BM25 并发 FTS5、TTL 键值存储 |
| `PureReadNetwork` | 隔离型中间件网络栈 | **按书源 `scopeID` 隔离的 RFC 6265 CookieJar**、Per-Host 并发/速率流控与自动熔断器、洋葱中间件管线、跨源重定向凭证剥离 |
| `PureReadSearch` | 自适应搜书调度引擎 | EWMA 延迟与成功率遥测库、**按域名轮转错峰（Host-Interleaved Wave）+ 慢源槽位隔离**流式调度、多源质量优选增量去重聚合 |
| `PureReadModels` | 独立领域模型 | 书籍、章节、公开书源 JSON 规范、书签、阅读记录、净化替换规则、HTTP TTS 配置 |
| `PureReadLibrary` | 书库、离线下载、知识库与统计 | WAL 结构化仓储、**Application Support 永久下载与可淘汰临时缓存分离**、断点续传/失败重试下载队列、划线批注仓储、阅读统计 2.5 |
| `PureReadRuleEngine` | 规则编译与执行引擎 | **AST 规则编译计划 LRU 缓存**、**可复用 `JSVirtualMachine` 池**、CSS/JSoup + XPath + JSONPath + Regex + JS 管道与 URL 模板构造器 |
| `PureReadLocalBook` | 多格式本地书解析引擎 | 基于系统 `zlib` 的原生 ZIP 读写器（带流式防炸弹限额），支持 **TXT / MD / EPUB / DOCX / CBZ 漫画 / MOBI(AZW3) / PDF** |
| `PureReadTTS` | 在线 HTTP TTS、断句与对白切分 | 域名自动补全 HTTPS、中文音色查询、拒绝 HTTP 200 错误 JSON/HTML、中文小说旁白/对白切分与说话人推断、智能句界打包与多音字纠音 |
| `PureReadAI` | 进度锚点伴读、听书优化与精简账本 | OpenAI 兼容协议、以阅读/听书锚点为中心的防剧透伴读（续读回顾、问刚才、人物速查、书内找位置、设定表）、听书朗读优化与分角色解析、水章前瞻密度评估，以及按书/按模型/按时间的 Token 用量账本 |
| `PureReadSync` | 云同步与完整备份 | **WebDAV 客户端**、**iCloud 进度无冲突合并**、本地/云端完整 ZIP 备份打包与一键恢复 |

## iOS / iPadOS 客户端（`App/`）

客户端工程由 [project.yml](project.yml) 经 XcodeGen 生成 [PureRead.xcodeproj](PureRead.xcodeproj)（Bundle ID `top.wmgx.purereader`，iOS / iPadOS 15.0+ Universal，Swift 6.0）：

- **阅读器体系**：覆盖 / 平滑 / 滚动 / **Metal 3D 仿真翻页**、CoreText 高速分页、硬件音量键翻页、正文透明九宫格可拖动分界线、顶部返回章首开关、系统/阅读亮度分离、长按复制/添加净化规则/划线批注/AI 精解、水章章末提示、抽屉目录独立阅读状态与离线状态筛选、离线下载管理
- **多格式专用阅读器**：原生 `PDFKit` + **Apple Vision 端侧扫描页 OCR**；漫画阅读器（条漫/单页/**智能分格导览** + CoreImage 4 档画质增强）
- **沉浸听书与白噪音**：自建在线语音服务配置与试听、系统离线中文语音、AI 朗读优化（多音字同音替换、断句停顿、精听略读与近似情绪韵律）、分角色多音色朗读（旁白/男角/女角按引擎独立保存）、水章跳过与临时加速提示、睡着补救、**纯本地实时合成氛围白噪音混音**、睡眠定时与锁屏控制中心
- **知识库、AI 伴读与阅读统计**：划线批注检索/Markdown 导出/金句卡片；以进度锚点为中心的防剧透伴读面板（续读回顾、问刚才、人物速查、书内找位置、设定表）与精简 Token 账本（按书/按模型/按时间统计与估算费用）；12 周阅读热力图、14 天趋势柱状图、连续打卡与书籍时长排行
- **连接与同步**：WebDAV 网盘同步、iCloud 进度同步、本地 ZIP 完整导入导出、**局域网 Wi-Fi 浏览器传书（含 6 位配对码）**、**OPDS 1.2/2.0 在线书库浏览与下载**

## 快速验证

```bash
# 运行全部核心模块单元测试
swift test

# 编译 iOS 模拟器客户端（修改 project.yml 后可先执行 xcodegen generate）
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
