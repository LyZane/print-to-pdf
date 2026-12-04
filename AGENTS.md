# Print To PDF 项目指南

## 项目概览

Print To PDF 是一个 macOS PDF 工具：用户既可以在任意 App 的打印窗口中选择 “Print To PDF”，由 CUPS 后端接收 PDF、用户态菜单栏应用自动移动到保存目录，也可以把常见文档直接拖入主窗口，使用原生排版引擎转换为 PDF。

- 系统要求：macOS 13.0 或更高版本。
- 可执行文件：同时包含 `arm64` 和 `x86_64` 的通用二进制。
- 应用技术：Swift 5、SwiftUI、AppKit、Foundation、StoreKit、UserNotifications；原生 App 不依赖第三方 Swift 包。
- 打印技术：macOS CUPS、POSIX shell 后端和 PPD。
- 当前版本：`Info.plist` 中为 1.2.0（build 4），Bundle ID 为 `com.printtopdf.app`。
- 界面支持 19 种语言：英语、简体中文、繁体中文、日语、韩语、法语、德语、西班牙语、巴西葡萄牙语、意大利语、俄语、阿拉伯语、荷兰语、波兰语、土耳其语、泰语、越南语、印度尼西亚语和印地语。
- App 以 accessory/菜单栏模式运行；关闭主窗口不会退出，菜单栏助手继续处理任务。

项目没有 `Package.swift`、Xcode 工程、`pyproject.toml` 或 `package.json`。Python 开发依赖及版本记录在 `requirements-dev.txt`，项目专用 `.venv` 由 `.gitignore` 排除，不提交或打包。构建入口是根目录的 `build.sh`，不要假定存在 SwiftPM 或 Xcode 工程构建流程。

## 目录与模块

- `Sources/PrintToPDFApp.swift`：`@main` 入口、SwiftUI 三标签页主窗口和 `AppDelegate`。“设置”页管理保存位置、打印机、登录启动并展示版本号和本地化发布时间；“文件转换”页接收文档拖放；“反馈”页使用单一模板收集反馈内容。支持 `--self-test` 与 `--background` 参数；后者启动后关闭主窗口，保留后台处理。`AppDelegate` 持有菜单栏图标和主窗口引用；点击图标记录 `status_item.clicked` 并显示主窗口，查找或显示失败记录 `window.show_failed`。
- `Sources/Localization.swift`：通过 `L10n.string` 和 `L10n.format` 从当前语言的 `Localizable.strings` 读取界面文本和格式化消息。
- `Sources/PurchaseManager.swift`：使用 StoreKit 2 加载并购买年度自动续期会员和终身非消耗型 Pro，处理交易验证、恢复购买、当前资格和本机已购缓存；商品 ID 分别为 `com.printtopdf.app.pro.yearly` 和 `com.printtopdf.app.pro.lifetime`，美国区价格分别为 4 美元和 6 美元，实际价格由 App Store Connect 配置。
- `Sources/UsageQuota.swift`：以线程安全方式管理每天 2 份免费 PDF 的本机计数、任务预留、成功提交、失败取消、跨日重置和已购不限量状态，避免打印归档与文档转换并发超额。
- `Sources/MembershipView.swift`：展示剩余额度、年费和终身购买选项、自动续订说明、恢复购买以及达到上限后的购买窗口。
- `Sources/AppModel.swift`：核心状态与系统协调。负责输出目录设置、文档选择与批量转换任务、打印机状态查询、管理员安装/卸载、登录启动、系统通知、中转目录监控、额度提示和关键事件日志。
- `Sources/DocumentConverter.swift`：使用 AppKit 原生读取文档，文本通过打印渲染生成自动分页的 A4 PDF；图片通过 Core Graphics 按原始像素宽高生成无白边单页 PDF。不依赖 Office 或第三方转换引擎，不保证复杂 Word 排版与原文完全一致。
- `Sources/CSVDocumentConverter.swift`：按 Unicode 标量解析 CSV，支持 CRLF、引号内逗号、双引号转义和单元格内换行；使用 Core Graphics 绘制带边框表格，自动列宽和行高、横向 A4 分页，并在每页重复表头。
- `Sources/MarkdownDocumentConverter.swift`：使用系统 `PresentationIntent` 解析 Markdown 结构，生成带标题字号、粗斜体、删除线、代码、链接、列表、引用和分隔线的富文本；表格通过 `NSTextTable` 原生排版，最终沿用 AppKit A4 多页打印渲染。
- `Sources/FileArchiver.swift`：把中转目录中的 PDF 移到输出目录；跨卷移动失败时改用复制后删除；重名时生成 `名称 2.pdf`、`名称 3.pdf` 等。此文件还包含原生 `ProductSelfTest`。
- `Sources/Diagnostics.swift`：轮转应用日志、隐私替换、系统及 CUPS 状态采集、后端事件汇总和诊断报告生成。
- `Sources/FeedbackView.swift`：嵌入主窗口的统一反馈界面、两段式邮件模板、系统邮件分享、复制及导出兜底；反馈邮箱为 `lyzane.it@gmail.com`。
- `Sources/LoginItemManager.swift`：写入或删除 `~/Library/LaunchAgents/com.printtopdf.app.plist`，以 `--background` 参数注册下次登录启动；不会立即重复启动当前 App。
- `Resources/Localizations.json`：19 种语言的完整翻译源，每个键必须包含所有语言，并保留英语字符串中的格式化占位符。
- `Resources/compile_localizations.py`：校验翻译完整性及占位符一致性，构建时生成各语言的 `.lproj/Localizable.strings`。
- `Resources/printtopdf`：CUPS backend。处理发现模式、文件或标准输入、PDF 头校验、文件名清理、安全临时文件和原子重命名；每次任务还写入不含标题的隐藏诊断事件。
- `Resources/printtopdf.ppd`：CUPS 打印机描述。纸张范围为 Letter、Legal、Tabloid、A0–A5，默认 A4；`application/pdf` 使用 `gziptoany` 直通；通过 `APPrinterIconPath` 使用 `/Library/Printers/Icons/Print To PDF.icns` 作为系统打印机图标。
- `Resources/install.sh`：以 root 安装 backend 和 App 图标、创建中转根目录、注册并启用 `Print_To_PDF` 打印机；系统打印机“位置”使用 App 传入的 `printer.location` 译文，不展示中转目录或实际输出目录。
- `Resources/uninstall.sh`：以 root 删除本项目的打印机、backend 和自定义打印机图标，不删除已保存 PDF。
- `Tests/test_backend.py`：后端和 PPD 的 Python 集成测试，使用临时目录，不安装真实打印机。
- `Assets/icon.svg`：方形应用图标源图，无外部留白和预绘制圆角。
- `Assets/make_icon.py`：用 macOS `sips` 渲染 SVG 源图，用 Pillow 生成各尺寸图标，并调用 `iconutil` 生成 `Resources/AppIcon.icns`；`Assets/AppIcon.iconset/` 和 `Assets/icon-1024.png` 是生成结果。
- `Info.plist`：App bundle、版本、最低系统版本、`LSUIElement` 配置，以及设置页展示的 `PrintToPDFReleaseDate` 发布时间。
- `entitlements.plist`：正式签名使用的 Apple Events 自动化 entitlement。
- `build.sh`：通用二进制构建、App 组装、ad hoc 签名及完整自动测试。
- `sign_release.sh`：Developer ID 签名、公证、staple 和 ZIP 重建。
- `Website/`：全球产品官网。`template.html` 和 `styles.css` 定义页面与响应式/RTL 布局，`translations.json` 包含与 App 相同的 19 种语言的营销文案，`build.py` 复用 App 界面翻译并生成独立语言页面、hreflang、JSON-LD、站点地图和 robots.txt，`social-card.png` 是社交分享卡片，`dist/` 是可部署的生成结果。网站不放源码仓库或 ZIP 下载入口，所有下载按钮统一指向 `APP_STORE_URL`；未配置时默认使用 App Store 产品名搜索页。`deploy/` 保存独立 Nginx 配置、acme.sh 证书配置脚本、原子发布脚本和迁移恢复说明，正式站点为 `https://print-to-pdf.app`。首页首次根据 `Accept-Language` 选择语言，之后使用 `print_to_pdf_language` Cookie 记住偏好。
- `使用说明.txt`、`发行说明.txt`：面向用户的中文操作和发布说明；行为变化时同步更新。
- `build/`、`dist/`：构建产物。`build.sh` 会删除并重建 `build/` 与 `dist/Print To PDF.app`。
- `verify_app/`：现有的一份 App 副本，当前构建和发布脚本没有引用它。功能修改应改上述源文件，不要直接改打包后的 App。

## 运行时架构与数据流

1. App 通过 `osascript` 的 `with administrator privileges` 调用内置安装脚本。backend 安装到 `/usr/libexec/cups/backend/printtopdf`，所有者为 `root:wheel`、权限为 `0700`；打印机名是 `Print_To_PDF`，URI 是 `printtopdf:`。
2. CUPS 调用 backend，参数格式为 `job-id user title copies options [file]`；没有文件参数时从标准输入读取。无参数调用会输出打印机发现信息。
3. backend 只接受以 `%PDF-` 开头的数据，默认写入 `/Users/Shared/Print To PDF/<打印用户名>/`。测试可用 `PRINT_TO_PDF_SPOOL_DIR` 重定向输出。
4. backend 使用 `umask 077` 和 `mktemp` 创建隐藏临时文件，先完整写入并校验，再设置所有者/权限，最后原子重命名为 `时间 标题 (任务号).pdf`。标题会移除控制字符、替换路径及 Windows 保留字符、修剪空格并截断到 80 个字符；空标题使用 `Document`。
5. App 启动时准备当前用户的中转目录，并用 `DispatchSourceFileSystemObject` 监听目录，同时每 2 秒轮询兜底。即使 App 当时未运行，PDF 也会留在中转目录，下次启动后继续归档。
6. `AppModel` 从 `UserDefaults` 的 `OutputFolder` 读取目标目录，未设置时默认创建并使用桌面的 `PrintToPDF` 文件夹。`FileArchiver` 移动 PDF 并处理重名，随后发送系统通知，并通过 `osascript` 的 Finder Apple Events 打开 Finder 选中最终保存的 PDF（一次归档多个文件时选中最后一个）。首次定位可能请求 Finder 自动化授权，失败不影响已保存文件。输出目录不能设置为中转根目录或其子目录。
7. 打印与文件转换共用每天 2 份免费 PDF 的额度，按成功保存的 PDF 计数，失败取消预留不占额度。免费额度用完时，批量转换停止，打印 PDF 保留在中转目录；购买不限量资格或次日重置后继续归档。计数仅保存在本机，不提供严格防刷保证。
8. `PurchaseManager` 通过 StoreKit 查询商品、验证交易并监听交易更新，年费和终身任意一种有效资格均不限量。已购状态缓存在 `UserDefaults` 供离线使用，订阅到期后恢复每日额度；恢复购买使用 `AppStore.sync()`。商品未在 App Store Connect 配置时购买按钮不可用，不得以本机测试开关代替真实交易。
9. 打印机状态通过 `/usr/bin/lpstat -v Print_To_PDF` 判断，输出必须包含 `printtopdf:`，避免误认同名的其他打印机。
10. `DiagnosticLogger` 将应用关键事件写入 `~/Library/Application Support/Print To PDF/Diagnostics/`，达到 512 KiB 后轮转，仅保留当前和前一份日志。backend 使用安全临时文件和原子重命名写入 `.printtopdf-diagnostic-*.log`，内容仅含任务号、阶段、结果、输入来源和 PDF 字节数。
11. “反馈”页通过 `NSSharingService.composeEmail` 请求系统邮件 App 创建邮件，正文和诊断附件由用户检查后手动发送；应用不会自动发送邮件。除 StoreKit 购买和订阅验证外，应用自身不发起其他网络连接。无法创建附件时提供复制全文、`mailto:` 和导出报告兜底。诊断报告不包含 PDF 内容，会隐去用户目录、中转目录和用户名，但错误信息仍可能含文档名。
12. “文件转换”页通过 `NSItemProvider` 接收文件 URL，也支持 `NSOpenPanel` 多选。批量任务在后台队列读取源文件，文档排版和绘制在主线程执行：纯文本和渲染后的 Markdown 使用 AppKit 打印渲染，CSV 表格与图片使用 Core Graphics 直接生成 PDF。输出先写入目标目录中的隐藏临时 PDF，校验成功后移动为不冲突的正式文件名。原文件保留，失败时清理临时文件；完全成功显示绿色高亮，任一失败显示红色高亮。Excel、PowerPoint 和 iWork 文档不纳入直接转换支持，应通过原 App 打印。

最终用户只需打包后的 App；运行产品不需要 Python、命令行开发工具或测试依赖。

## 构建与检查命令

构建需要 macOS 上可用的 Xcode 命令行工具链（`xcrun`、`swiftc`、`lipo`、`codesign`）、CUPS 工具以及 Python 3。后端测试和图标生成的 Python 依赖及版本固定在 `requirements-dev.txt`。首次开发前创建项目专用环境：

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -r requirements-dev.txt
```

`.venv` 只保留在本机并由 `.gitignore` 排除，不得提交或复制进 App。标准完整构建：

```sh
./build.sh
```

脚本依次执行：

1. 检查 `.venv/bin/python` 及 `Pillow`、`pypdf`、`reportlab` 是否可用；缺失时退出并显示初始化命令。
2. 分别以 macOS 13.0 为目标、使用 `-swift-version 5 -parse-as-library -O` 编译两种架构。
3. 用 `lipo` 合并为 `dist/Print To PDF.app/Contents/MacOS/Print To PDF`。
4. 复制 `Info.plist`、图标、backend、PPD 和安装/卸载脚本，并设置可执行权限。
5. 校验 `Localizations.json` 并生成 19 种语言的 `.lproj/Localizable.strings`。
6. 进行 ad hoc 签名，执行 `codesign --verify --deep --strict` 和 `plutil -lint`。
7. 运行 App 原生自检，并使用 `.venv/bin/python` 运行 Python 后端测试。

可单独运行已有的两项自动检查：

```sh
"dist/Print To PDF.app/Contents/MacOS/Print To PDF" --self-test
.venv/bin/python Tests/test_backend.py
```

原生自检覆盖 PDF 移动、每日额度的预留/取消/提交、两次后拦截、跨日重置、Pro 不限量、限额打印文件保留及解锁后归档、字节不变、重名处理、反馈模板分段、收件地址、隐私路径替换、默认输出路径、版本及发布时间元数据、19 种语言资源加载和格式化文本，以及多页文本、DOCX、Markdown、CSV 表格、图片转 PDF 和主窗口按标题查找。Markdown 检查标题字号、粗体、列表、代码、原生表格及标记清除；CSV 检查多页、每页表头、引号内逗号和单元格换行；图片检查 PDF 页面与源图像素宽高一致；所有转换均检查源文件不变。Python 测试覆盖安装脚本中的打印机位置说明、PPD 校验、自定义打印机图标声明及 ICNS 格式、CUPS filter 直通、发现模式、文件/标准输入、默认用户交接路径、双页 A3 横向内容、文件名清理、非 PDF 拒绝、临时文件清理及成功/失败诊断事件。当前没有 GUI 自动化测试，也没有自动执行真实安装、系统打印、App Store 购买/恢复/续期、邮件分享或卸载的测试；真实内购必须在商品配置后使用 App Store 沙盒账号验证。

重新生成图标（会覆盖现有图标产物）：

```sh
.venv/bin/python Assets/make_icon.py
```

此命令使用开发环境中的 Pillow，并额外需要 macOS `sips`、`iconutil`；这些不是产品运行的依赖。

## 测试约定

- 新后端测试沿用 `Tests/test_backend.py` 的方式：使用 `tempfile`、独立的 `PRINT_TO_PDF_SPOOL_DIR` 和 `finally` 清理，不要写入真实 `/Users/Shared/Print To PDF`。
- 测试默认共享路径时，应像现有测试一样修改 backend 的临时副本，不要触发真实系统目录或 CUPS 打印机变更。
- 文件归档逻辑优先扩展原生 `ProductSelfTest`；CUPS/PPD/backend 行为放入 Python 集成测试。
- 修改 Swift、PPD、backend 或打包资源后，至少运行完整的 `./build.sh`，因为它同时验证两种架构、签名、plist 和现有测试。
- 真实安装、打印、后台归档和卸载仍需在 macOS 上手工验证；发行说明特别要求发布前在未安装开发证书的另一台 Mac 上验证这些流程。
- 修改网站模板、样式或文案后执行 `python3 Website/build.py`，该命令会校验翻译覆盖并重新生成 `Website/dist/`；使用 `python3 Website/build.py --check` 可单独检查输出。站点正式域名通过 `SITE_URL` 环境变量传入，默认使用仓库对应的 GitHub Pages 地址。还应通过真实浏览器检查桌面、手机及阿拉伯语 RTL 页面。

## 发布流程

先完成 `./build.sh`，再执行：

```sh
./sign_release.sh "Developer ID Application: Your Name (TEAMID)" "notary-profile"
```

`sign_release.sh` 不会自行构建 App。执行前需要：

1. 将 Bundle ID 改为发布者控制的反向域名，并同步修改 `Info.plist` 与 `Sources/LoginItemManager.swift` 中的 `LoginItemManager.label`。
2. 准备 Developer ID Application 证书。
3. 用 `xcrun notarytool store-credentials` 预先保存 notarytool keychain profile。
4. 确保 `dist/Print To PDF.app` 是要发布的已测试版本。

脚本使用 hardened runtime、时间戳和 `entitlements.plist` 重新签名，验证签名后生成 ZIP、等待 Apple 公证、对 App staple 并再次生成最终 `dist/Print To PDF-macOS.zip`。ZIP 内使用与 ZIP 同名的顶层文件夹包裹 App，避免解压后文件散落；版本化 ZIP 也应遵循这一结构。普通 `build.sh` 产物只是 ad hoc 签名，不得描述为 Developer ID 签名或已通过 Apple 公证。

## 代码风格与同步约定

- 文档、UI 和面向用户的新增文本使用中文；现有源码标识符及 shell 注释使用英文，保持各文件现有语言与风格。
- Swift 使用 4 空格缩进、URL/FileManager 文件 API 和 SwiftUI 声明式布局。UI 状态类型继续使用 `@MainActor`；后台监控和归档沿用 `DispatchQueue`/`DispatchSource`，不要阻塞主线程。
- Shell 保持 `/bin/sh` 兼容、显式固定 `PATH`、变量加引号和明确非零退出。构建及安装脚本使用 `set -eu`；backend 逐项检查错误，不要盲目改变其错误处理模型。
- Python 使用标准库风格的 `pathlib.Path`、`subprocess` 和类型标注；测试目前直接以 `assert` 验证并打印 `PASS`，没有 pytest 配置。
- 修改打印机名时，同步检查 `AppModel.printerName`、`Resources/install.sh` 和 `Resources/uninstall.sh` 的 `Print_To_PDF`，以及状态检测所需的 `printtopdf:` URI。
- 修改 Bundle ID 时，同步 `Info.plist`、LaunchAgent label 和发行说明；修改可执行文件名时，同步 `build.sh`、`Info.plist` 和 `LoginItemManager` 中的路径。
- 修改安装组件、PPD 或 backend 后，确认它们仍由 `build.sh` 复制进 App，并保持安装脚本需要的权限。
- 不直接编辑 `build/`、`dist/` 或 `verify_app/` 中的副本来实现源码变更。

## 迭代交付约定

- 每次需求变更迭代完成并通过适用的构建和测试后，自动提交并推送本次 Git 变更，无需逐次确认；只提交本次相关文件，不混入用户已有的无关修改。提交或推送失败时必须明确报告。
- 每次需求变更迭代后，关闭本机正在运行的旧版 Print To PDF 进程，将新构建的 `dist/Print To PDF.app` 安装到 `/Applications/Print To PDF.app`，启动新版本并确认其正在运行。

## 安全与系统级注意事项

- 安装和卸载会修改系统 CUPS 配置及 `/usr/libexec/cups/backend/`，必须要求管理员权限；不要为了测试而在开发机上无提示地执行这些脚本。
- 保留 backend 的安全临时文件、`trap` 清理、PDF 头检查、所有权设置和原子重命名，避免 App 读取半成品或符号链接目标。
- 中转根目录及每用户目录当前使用 `0777`，用于 root CUPS 与用户 App 之间的交接；backend 文件优先设为打印用户所有的 `0600`，无权限 chown 时回退为 `0644`。修改权限模型前必须同时验证两种身份下的完整交接。
- 不要在真实中转目录手工放置敏感文件。输出目录选择也必须继续排除中转目录，防止归档逻辑自我消费。
- 安装/卸载脚本会拒绝操作名称相同但 URI 不属于 `printtopdf:` 的打印机；不要移除这项保护。
- 不要为“图标点击无响应”之类的系统问题在唤醒、解锁等时机自动隐藏、移除或重建 `NSStatusItem`：在拥挤的菜单栏（存在“…”溢出区）上，隐藏再显示会把图标挤进溢出区，移除重建甚至重新启动 App 也可能落到溢出区（2026-12 在 macOS 26.5.2 实测）。此类问题的恢复方式是重新启动 App。
- 文档转换和打印不上传文件；StoreKit 会连接 App Store 完成购买、恢复购买和订阅验证，应用没有自有账号体系或开发者服务器。新增其他网络行为、权限或 entitlement 属于产品行为变化，需要明确说明并更新文档。
- 签名身份和 notarytool 凭据应由本机钥匙串/notarytool profile 管理，不要写入仓库或脚本。
