# Print To PDF 项目指南

## 项目概览

Print To PDF 是一个 macOS PDF 工具：用户既可以在任意 App 的打印窗口中选择 “Print To PDF”，由应用内置的打印服务器接收 PDF 并自动保存到保存目录，也可以把常见文档直接拖入主窗口，使用原生排版引擎转换为 PDF。

- 系统要求：macOS 13.0 或更高版本。
- 可执行文件：同时包含 `arm64` 和 `x86_64` 的通用二进制。
- 应用技术：Swift 5、SwiftUI、AppKit、Foundation、Network、StoreKit、UserNotifications；原生 App 不依赖第三方 Swift 包。
- 打印技术：macOS CUPS、应用内置的 IPP 打印服务器（仅监听回环地址）、PPD，以及通过 `lpadmin` 注册的打印队列。安装和卸载不使用 root，也不需要管理员密码。
- 当前版本：`Info.plist` 中为 1.3.0（build 5），Bundle ID 为 `com.printtopdf.app`。
- 界面支持 19 种语言：英语、简体中文、繁体中文、日语、韩语、法语、德语、西班牙语、巴西葡萄牙语、意大利语、俄语、阿拉伯语、荷兰语、波兰语、土耳其语、泰语、越南语、印度尼西亚语和印地语。
- App 以 accessory/菜单栏模式运行；关闭主窗口不会退出，菜单栏助手继续处理任务。

项目没有 `Package.swift`、Xcode 工程、`pyproject.toml` 或 `package.json`。Python 开发依赖及版本记录在 `requirements-dev.txt`，项目专用 `.venv` 由 `.gitignore` 排除，不提交或打包。构建入口是根目录的 `build.sh`，不要假定存在 SwiftPM 或 Xcode 工程构建流程。

## 目录与模块

- `Sources/PrintToPDFApp.swift`：`@main` 入口、SwiftUI 三标签页主窗口和 `AppDelegate`。“设置”页管理保存位置、打印机、登录启动并展示版本号和本地化发布时间；“文件转换”页接收文档拖放；“反馈”页使用单一模板收集反馈内容。支持 `--self-test` 与 `--background` 参数；后者启动后关闭主窗口，保留后台处理。`AppDelegate` 持有菜单栏图标和主窗口引用；点击图标记录 `status_item.clicked` 并显示主窗口，查找或显示失败记录 `window.show_failed`。
- `Sources/Localization.swift`：通过 `L10n.string` 和 `L10n.format` 从当前语言的 `Localizable.strings` 读取界面文本和格式化消息。
- `Sources/PurchaseManager.swift`：使用 StoreKit 2 加载并购买年度自动续期会员和终身非消耗型 Pro，处理交易验证、恢复购买、当前资格和本机已购缓存；商品 ID 分别为 `com.printtopdf.app.pro.yearly` 和 `com.printtopdf.app.pro.lifetime`，美国区价格分别为 4 美元和 6 美元，实际价格由 App Store Connect 配置。
- `Sources/UsageQuota.swift`：以线程安全方式管理每天 2 份免费 PDF 的本机计数、任务预留、成功提交、失败取消、跨日重置和已购不限量状态，避免打印归档与文档转换并发超额。
- `Sources/MembershipView.swift`：展示剩余额度、年费和终身购买选项、自动续订说明、恢复购买以及达到上限后的购买窗口。
- `Sources/AppModel.swift`：核心状态与系统协调。负责输出目录设置、文档选择与批量转换任务、启动内置打印服务器、打印机状态查询、免密码安装/卸载、队列自动修复与恢复、登录启动、系统通知、待处理目录监控、额度提示和关键事件日志。
- `Sources/DocumentConverter.swift`：使用 AppKit 原生读取文档，文本通过打印渲染生成自动分页的 A4 PDF；图片通过 Core Graphics 按原始像素宽高生成无白边单页 PDF。不依赖 Office 或第三方转换引擎，不保证复杂 Word 排版与原文完全一致。
- `Sources/CSVDocumentConverter.swift`：按 Unicode 标量解析 CSV，支持 CRLF、引号内逗号、双引号转义和单元格内换行；使用 Core Graphics 绘制带边框表格，自动列宽和行高、横向 A4 分页，并在每页重复表头。
- `Sources/MarkdownDocumentConverter.swift`：使用系统 `PresentationIntent` 解析 Markdown 结构，生成带标题字号、粗斜体、删除线、代码、链接、列表、引用和分隔线的富文本；表格通过 `NSTextTable` 原生排版，最终沿用 AppKit A4 多页打印渲染。
- `Sources/FileArchiver.swift`：把待处理目录中的 PDF 移到输出目录；跨卷移动失败时改用复制后删除；重名时生成 `名称 2.pdf`、`名称 3.pdf` 等。此文件还包含原生 `ProductSelfTest` 入口。
- `Sources/Diagnostics.swift`：轮转应用日志、隐私替换、系统及 CUPS 状态采集、近期打印任务摘要和诊断报告生成。
- `Sources/IPPMessage.swift`：IPP 报文编解码（RFC 8011 标签常量、请求解析、响应构造器），以及打印任务和任务事件的类型定义。
- `Sources/IPPPrintServer.swift`：内置 IPP 打印服务器。`NWListener` 只绑定 `127.0.0.1`，首选端口 18631，被占用时顺延，最后回退到系统分配的端口。支持 Print-Job、Validate-Job、Get-Printer-Attributes、Get-Job-Attributes、Get-Jobs 和 Cancel-Job，接受 IPP/1.x 与 2.x 请求。收到的数据先流式写入隐藏临时文件，`%PDF-` 校验通过后原子改名为 `时间 标题 (任务号).pdf` 并放入待处理目录；非 PDF 返回 `client-error-document-format-not-supported` 且不留文件。
- `Sources/IPPClientConnection.swift`：单个 HTTP/1.1 连接的解析与状态机：Content-Length、chunked、`Expect: 100-continue`、keep-alive、空闲超时和请求体大小上限。
- `Sources/PrinterRegistration.swift`：队列注册相关。解析 `lpstat`/`lpoptions` 输出，判断队列归属（本应用、旧版 `printtopdf:` 或他人），构造 `lpadmin` 参数，渲染 PPD，生成任务文件名，并提供关闭标准输入、带超时的系统命令封装 `SystemCommand`。
- `Sources/PrintServerSelfTest.swift`：`ProductSelfTest` 的扩展，真实启动打印服务器，用原生 socket 和系统 `ipptool` 做端到端检查。
- `Sources/FeedbackView.swift`：嵌入主窗口的统一反馈界面、两段式邮件模板、系统邮件分享、复制及导出兜底；反馈邮箱为 `lyzane.it@gmail.com`。
- `Sources/LoginItemManager.swift`：写入或删除 `~/Library/LaunchAgents/com.printtopdf.app.plist`，以 `--background` 参数注册下次登录启动；不会立即重复启动当前 App。
- `Resources/Localizations.json`：19 种语言的完整翻译源，每个键必须包含所有语言，并保留英语字符串中的格式化占位符。
- `Resources/compile_localizations.py`：校验翻译完整性及占位符一致性，构建时生成各语言的 `.lproj/Localizable.strings`。
- `Resources/printtopdf.ppd`：CUPS 打印机描述模板。纸张范围为 Letter、Legal、Tabloid、A0–A5，默认 A4；`application/pdf` 使用 `gziptoany` 直通，`application/vnd.cups-pdf`（macOS 应用打印时提交的类型）零滤镜直通。`APPrinterIconPath` 是占位符，App 注册队列时替换为复制到 `~/Library/Application Support/Print To PDF/Printer Icon.icns` 的图标路径。
- `Tests/test_printer.py`：PPD 的 Python 集成测试：`cupstestppd` 校验、`cupsfilter --list-filters` 的直通链、PDF 字节一致和文本转 PDF；使用临时目录，不注册真实打印机。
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

1. App 内置的 `IPPPrintServer` 在启动时绑定 `127.0.0.1`，只接受本机回环连接，不对局域网或互联网开放，也不发起任何出站连接。实际端口写入 `UserDefaults` 的 `PrintServerPort`，下次启动优先使用。
2. 安装虚拟打印机时，App 以当前用户运行 `/usr/sbin/lpadmin -p Print_To_PDF -E -v ipp://127.0.0.1:<端口>/ipp/print -P <渲染后的 PPD> -D "Print To PDF" -L <printer.location 译文> -o printer-is-shared=false`。macOS 对管理员账户静默完成 CUPS 认证，全程没有 root 提权，也不弹密码框（2026-12 在 macOS 26.5.2 实测）；非管理员账户会失败，界面提示需要管理员账户。队列必须保持 `printer-is-shared=false`，否则 CUPS 会把它共享到局域网。
3. 任意 App 打印时，CUPS 按 PPD 把任务转为 PDF 字节，由系统 `ipp` 后端通过 HTTP POST 发送给内置服务器，任务名被转发为 `<CUPS 任务号> - <标题>`。服务器解析 IPP 属性，把文档流式写入待处理目录中的 `.incoming-<UUID>.part`，校验 `%PDF-` 头后原子改名为 `时间 标题 (任务号).pdf`，与旧后端的文件名一致：任务号取 CUPS 的任务号，任务名不带这种前缀时（例如直接用 `ipptool` 提交）才使用服务器自己的递增编号。标题清理规则也与旧后端一致：移除控制字符，把路径及 Windows 保留字符（`/`、`:`、`*`、`?`、双引号、`<`、`>`、`|`）换成 `_`，去掉首尾空格并截断到 80 个字符；空标题使用 `Document`。
4. 待处理目录是 `~/Library/Application Support/Print To PDF/Pending/`。App 用 `DispatchSourceFileSystemObject` 监听目录，同时每 2 秒轮询兜底。App 未运行时打印任务留在 CUPS 队列；App 启动并监听就绪后，如果队列被系统暂停就执行 `lpadmin -p Print_To_PDF -E` 恢复，如果队列指向的端口与当前端口不一致就重新注册。App 始终不运行时不会生成 PDF，任务由当时正在运行 App 的用户会话接收。
5. `AppModel` 从 `UserDefaults` 的 `OutputFolder` 读取目标目录，未设置时默认创建并使用桌面的 `PrintToPDF` 文件夹。`FileArchiver` 移动 PDF 并处理重名，随后发送系统通知，并通过 `osascript` 的 Finder Apple Events 打开 Finder 选中最终保存的 PDF（一次归档多个文件时选中最后一个）。首次定位可能请求 Finder 自动化授权，失败不影响已保存文件。输出目录不能设置为 `~/Library/Application Support/Print To PDF` 或其子目录，防止归档逻辑自我消费。
6. 打印与文件转换共用每天 2 份免费 PDF 的额度，按成功保存的 PDF 计数，失败取消预留不占额度。免费额度用完时，批量转换停止，打印 PDF 保留在待处理目录；购买不限量资格或次日重置后继续归档。计数仅保存在本机，不提供严格防刷保证。
7. `PurchaseManager` 通过 StoreKit 查询商品、验证交易并监听交易更新，年费和终身任意一种有效资格均不限量。已购状态缓存在 `UserDefaults` 供离线使用，订阅到期后恢复每日额度；恢复购买使用 `AppStore.sync()`。商品未在 App Store Connect 配置时购买按钮不可用，不得以本机测试开关代替真实交易。
8. 队列归属由 `PrinterRegistration` 判断。先用 `lpstat -v Print_To_PDF` 确认队列存在并取出设备 URI（退出码非 0 表示不存在；`lpoptions` 对不存在的队列仍返回 0，不能用来判断），再用 `lpoptions -p Print_To_PDF` 读取 `printer-make-and-model` 和数值化的 `printer-state`，不解析本地化文本。回环 IPP `/ipp/print` 且型号为 “Print To PDF” 属于本应用，`printtopdf:` 且型号为 “Print To PDF” 属于旧版，其余一律视为他人打印机：拒绝覆盖、拒绝卸载，并提示用户先在系统设置中移除。
9. 旧版兼容：检测到旧版队列时，App 把 `/Users/Shared/Print To PDF/<用户名>/` 中的 `*.pdf` 移入待处理目录，并在“设置”页提示点击“修复或重新安装”完成接管。旧版以 root 安装的 `/usr/libexec/cups/backend/printtopdf` 和 `/Library/Printers/Icons/Print To PDF.icns` 不再使用，App 不会删除它们，需要用户手动清理。
10. `DiagnosticLogger` 将应用关键事件写入 `~/Library/Application Support/Print To PDF/Diagnostics/`，达到 512 KiB 后轮转，仅保留当前和前一份日志。打印服务器在内存中保留最近 30 条任务摘要（时间、任务号、结果、PDF 字节数，不含标题），随诊断报告输出；报告不包含 PDF 内容，会隐去用户目录和用户名，但错误信息仍可能含文档名。
11. “反馈”页通过 `NSSharingService.composeEmail` 请求系统邮件 App 创建邮件，正文和诊断附件由用户检查后手动发送；应用不会自动发送邮件。除 StoreKit 购买和订阅验证外，应用自身不发起其他网络连接，内置打印服务器也只在本机回环地址接收 CUPS 提交的任务。无法创建附件时提供复制全文、`mailto:` 和导出报告兜底。
12. “文件转换”页通过 `NSItemProvider` 接收文件 URL，也支持 `NSOpenPanel` 多选。批量任务在后台队列读取源文件，文档排版和绘制在主线程执行：纯文本和渲染后的 Markdown 使用 AppKit 打印渲染，CSV 表格与图片使用 Core Graphics 直接生成 PDF。输出先写入目标目录中的隐藏临时 PDF，校验成功后移动为不冲突的正式文件名。原文件保留，失败时清理临时文件；完全成功显示绿色高亮，任一失败显示红色高亮。Excel、PowerPoint 和 iWork 文档不纳入直接转换支持，应通过原 App 打印。

最终用户只需打包后的 App；运行产品不需要 Python、命令行开发工具或测试依赖。

## 构建与检查命令

构建需要 macOS 上可用的 Xcode 命令行工具链（`xcrun`、`swiftc`、`lipo`、`codesign`）、CUPS 工具（`cupstestppd`、`cupsfilter`、`ipptool`）以及 Python 3。打印机描述测试和图标生成的 Python 依赖及版本固定在 `requirements-dev.txt`。首次开发前创建项目专用环境：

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
4. 复制 `Info.plist`、图标和 PPD 模板。
5. 校验 `Localizations.json` 并生成 19 种语言的 `.lproj/Localizable.strings`。
6. 进行 ad hoc 签名，执行 `codesign --verify --deep --strict` 和 `plutil -lint`。
7. 运行 App 原生自检，并使用 `.venv/bin/python` 运行 Python 打印机描述测试。

可单独运行已有的两项自动检查：

```sh
"dist/Print To PDF.app/Contents/MacOS/Print To PDF" --self-test
.venv/bin/python Tests/test_printer.py
```

原生自检覆盖 PDF 移动、每日额度的预留/取消/提交、两次后拦截、跨日重置、Pro 不限量、限额打印文件保留及解锁后归档、字节不变、重名处理、反馈模板分段、收件地址、隐私路径替换、默认输出路径、版本及发布时间元数据、19 种语言资源加载和格式化文本，以及多页文本、DOCX、Markdown、CSV 表格、图片转 PDF 和主窗口按标题查找。Markdown 检查标题字号、粗体、列表、代码、原生表格及标记清除；CSV 检查多页、每页表头、引号内逗号和单元格换行；图片检查 PDF 页面与源图像素宽高一致；所有转换均检查源文件不变。打印机相关部分覆盖 `lpstat`/`lpoptions` 输出解析、队列归属判断、`lpadmin` 参数、PPD 占位符和标题清理，并真实启动打印服务器：确认非回环地址得不到 HTTP 应答、带 `100-continue` 的 Print-Job 落盘、chunked 的非 PDF 被拒且不留文件、keep-alive 连接上的属性查询、GET 返回 405，最后用系统 `ipptool` 跑 `print-job` 和 `get-printer-attributes`。自检不执行 `lpadmin`。Python 测试覆盖 PPD 校验、打印机图标声明及 ICNS 格式、`cupsfilter` 对 `application/pdf` 和 `application/vnd.cups-pdf` 的直通、PDF 字节不变和文本转 PDF。当前没有 GUI 自动化测试，也没有自动执行真实安装、系统打印、队列积压恢复、App Store 购买/恢复/续期、邮件分享或卸载的测试；真实内购必须在商品配置后使用 App Store 沙盒账号验证。

重新生成图标（会覆盖现有图标产物）：

```sh
.venv/bin/python Assets/make_icon.py
```

此命令使用开发环境中的 Pillow，并额外需要 macOS `sips`、`iconutil`；这些不是产品运行的依赖。

## 测试约定

- 新的 PPD 或 CUPS 过滤器测试沿用 `Tests/test_printer.py` 的方式：使用 `tempfile` 和 `finally` 清理，只调用只读工具，不注册真实打印机。
- 自动测试不得执行 `lpadmin`、`cupsenable`、`cupsaccept` 或 `lp`，也不要触发其他真实的系统目录或 CUPS 打印机变更；`lpadmin -p <名称>` 会直接创建一个原本不存在的队列，不能用它探测队列是否存在。探测端口是否在监听时必须检查对方是否真的返回 HTTP 应答：本机存在 TUN 代理接口时，对任意端口发起 TCP 连接都会被握手成功，仅凭“连接成功”会误判（2026-12 实测）。
- 文件归档逻辑优先扩展原生 `ProductSelfTest`；IPP/HTTP 解析、队列归属和 `lpadmin` 参数放入原生自检，PPD 与 CUPS 过滤器行为放入 Python 集成测试。
- 修改 Swift、PPD 或打包资源后，至少运行完整的 `./build.sh`，因为它同时验证两种架构、签名、plist 和现有测试。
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
- Shell 保持 `/bin/sh` 兼容、显式固定 `PATH`、变量加引号和明确非零退出。构建脚本使用 `set -eu`。
- Python 使用标准库风格的 `pathlib.Path`、`subprocess` 和类型标注；测试目前直接以 `assert` 验证并打印 `PASS`，没有 pytest 配置。
- 修改打印机名时，同步检查 `PrinterRegistration.printerName`、`PrinterRegistration.displayName` 和 PPD 的 `*NickName`，以及状态检测所需的 `printtopdf:` URI；`displayName` 同时是队列归属判断的依据，修改后旧队列会被视为他人打印机。修改首选端口时同步检查 `IPPPrintServer.preferredPort` 和 `PrinterRegistration.deviceURI(port:)`。
- 修改 Bundle ID 时，同步 `Info.plist`、LaunchAgent label 和发行说明；修改可执行文件名时，同步 `build.sh`、`Info.plist` 和 `LoginItemManager` 中的路径。
- 修改 PPD 后，确认它仍由 `build.sh` 复制进 App，并保留 `@PRINT_TO_PDF_PRINTER_ICON@` 占位符和两条 `*cupsFilter`（`application/pdf` 走 `gziptoany`，`application/vnd.cups-pdf` 零滤镜直通）：macOS 应用打印时提交的是后者，缺少这一条时任务无法送达。
- 不直接编辑 `build/`、`dist/` 或 `verify_app/` 中的副本来实现源码变更。

## 迭代交付约定

- 每次需求变更迭代完成并通过适用的构建和测试后，自动提交并推送本次 Git 变更，无需逐次确认；只提交本次相关文件，不混入用户已有的无关修改。提交或推送失败时必须明确报告。
- 每次需求变更迭代后，关闭本机正在运行的旧版 Print To PDF 进程，将新构建的 `dist/Print To PDF.app` 安装到 `/Applications/Print To PDF.app`，启动新版本并确认其正在运行。

## 安全与系统级注意事项

- 安装和卸载会修改当前 Mac 的 CUPS 配置；不要为了测试而在开发机上无提示地执行 `lpadmin`。
- “不需要 root 和密码”完全依赖 macOS 对管理员账户静默完成 CUPS 认证这一点（2026-12 在 macOS 26.5.2 实测）。不要为此引入 `osascript … with administrator privileges`、setuid 或特权帮助程序，这些做法会违反 Mac App Store 审核指南 2.4.5，也是本次改造要去掉的东西。
- 内置打印服务器必须只绑定回环地址，保留 `%PDF-` 头检查、隐藏临时文件加原子改名、文档大小上限，并把 `printer-is-shared=false` 作为注册队列的固定参数，否则 CUPS 会把队列共享到局域网。本机任何进程都能向回环端口提交任务，这与旧版任何用户都能打印到队列的暴露面相同。
- 输出目录选择必须继续排除 `~/Library/Application Support/Print To PDF` 及其子目录，防止归档逻辑自我消费；不要在真实的待处理目录手工放置敏感文件。
- App 会拒绝覆盖或卸载名称相同但不属于本应用的打印机；不要移除这项保护。
- 不要为“图标点击无响应”之类的系统问题在唤醒、解锁等时机自动隐藏、移除或重建 `NSStatusItem`：在拥挤的菜单栏（存在“…”溢出区）上，隐藏再显示会把图标挤进溢出区，移除重建甚至重新启动 App 也可能落到溢出区（2026-12 在 macOS 26.5.2 实测）。此类问题的恢复方式是重新启动 App。
- 文档转换和打印不上传文件；StoreKit 会连接 App Store 完成购买、恢复购买和订阅验证，应用没有自有账号体系或开发者服务器。内置打印服务器是应用唯一的监听端口，只绑定回环地址。新增其他网络行为、权限或 entitlement 属于产品行为变化，需要明确说明并更新文档。
- 签名身份和 notarytool 凭据应由本机钥匙串/notarytool profile 管理，不要写入仓库或脚本。
