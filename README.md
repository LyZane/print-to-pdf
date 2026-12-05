# Print To PDF

**把任何可以打印的内容，轻松保存为 PDF。**

网页、文档、图片、表格……只要 Mac 能打印，就能交给 Print To PDF。文件全程保存在你的电脑上，不会上传；只有购买、恢复购买和验证订阅状态时需要连接 App Store。

每天可免费成功生成 2 份 PDF，打印与文件转换共用额度。年度会员 4 美元，终身 Pro 6 美元，均可无限生成；无需注册单独的 App 账号。

界面跟随 macOS 首选语言，支持英语、简体中文、繁体中文、日语、韩语、法语、德语、西班牙语、巴西葡萄牙语、意大利语、俄语、阿拉伯语、荷兰语、波兰语、土耳其语、泰语、越南语、印度尼西亚语和印地语。

<p align="center">
  <a href="https://github.com/LyZane/print-to-pdf/raw/refs/heads/main/dist/Print-To-PDF-v1.0.1-macOS.zip">
    <img src="https://img.shields.io/badge/下载%20Print%20To%20PDF-v1.0.1%20for%20macOS-2563EB?style=for-the-badge&logo=apple&logoColor=white" alt="下载 Print To PDF v1.0.1 for macOS">
  </a>
</p>

<p align="center">适用于 macOS 13 或更高版本，支持 Apple 芯片和 Intel Mac。</p>

<p align="center">
  <img src="Assets/poster.jpg" alt="Print To PDF：将任何内容打印为 PDF" width="560">
</p>

## 产品网站

`Website/` 包含与 App 相同的 19 种语言的响应式产品官网，提供独立语言页面、语言菜单、SEO 元数据、站点地图和社交分享卡片。无需 Node.js 或前端依赖，执行以下命令即可重新生成静态站：

```sh
python3 Website/build.py
```

输出目录为 `Website/dist/`，可直接部署到静态网站托管服务。默认站点地址为 `https://lyzane.github.io/print-to-pdf`，部署到其他域名时使用 `SITE_URL=https://你的域名 python3 Website/build.py` 更新规范链接和站点地图。所有下载入口统一指向 App Store，产品正式上架后使用 `APP_STORE_URL=https://apps.apple.com/app/id你的应用ID python3 Website/build.py` 一次性更新；未配置时暂时打开 App Store 的“Print To PDF”搜索页。本地预览可执行 `python3 -m http.server 8765 --directory Website/dist`。

## 第一次使用

1. 点击上方的 **下载按钮**，解压下载的 ZIP 文件，并打开解压出的同名文件夹。
2. 将其中的 **Print To PDF** 拖入“应用程序”文件夹，然后打开它。
3. 在 **“设置”** 页点击 **“安装虚拟打印机”**。不需要输入管理员密码，但需要用管理员账户登录 Mac。
4. 安装完成后，就可以开始使用了。

> 首次打开时，如果 macOS 提示无法验证开发者，请在“应用程序”中按住 Control 点击 Print To PDF，选择 **“打开”**，再确认一次。

## 如何保存 PDF

1. 在任意 App 中打开要保存的内容。
2. 选择菜单栏中的 **“文件” → “打印”**。
3. 在打印机列表中选择 **Print To PDF**。
4. 点击 **“打印”**。

PDF 会自动保存，并在“访达”中打开所在文件夹、选中文件，无需另存为或寻找输出位置。Print To PDF 需要保持运行才能接收打印任务；关闭主窗口后它会留在菜单栏继续工作。

默认保存到桌面的 **PrintToPDF** 文件夹。你也可以在 Print To PDF 的 **“设置”** 页点击 **“选择文件夹…”**，换成自己常用的位置。

系统设置中的打印机“位置”按安装时的 App 语言显示 **“保存目录由 Print To PDF App 设置”** 的对应译文，实际保存位置以 App 的 **“设置”** 页为准。从旧版本升级后，请重新点击 **“安装虚拟打印机”** 更新此说明；从 1.2 或更早版本升级时，**“设置”** 页会提示点击 **“修复或重新安装”**，点击后打印机切换到新的工作方式，不再需要管理员密码。

## 拖入文件直接转换

在 **“文件转换”** 页把文件拖到虚线区域，或点击 **“选择文件…”**，即可批量生成 PDF 并保存到同一目录，原文件不会被修改或删除。

- 支持 **DOC/DOCX、ODT、RTF/RTFD、TXT、Markdown、CSV、日志文本和常见图片**。
- Markdown 渲染标题、粗斜体、删除线、代码、链接、列表、引用、分隔线和表格，不输出原始标记。
- CSV 按真实表格排版，支持引号、单元格换行、自动分页和每页重复表头。
- 图片按原始像素尺寸生成无白边 PDF 页面，不再嵌入 A4 纸张。
- 完全成功显示绿色高亮，任一文件失败显示红色高亮。
- 使用 macOS 原生转换，不需要安装 Office 或其他转换软件，文件不会上传。
- 复杂 Word 文档的排版可能与原 App 略有差异；**Excel、PowerPoint、Pages、Numbers 和 Keynote** 请通过原 App 打印，以保留原始排版。

## 常见问题

**关闭窗口后还能用吗？**  
可以。关闭主窗口不会退出，菜单栏中的打印机图标会继续工作。需要完全退出时，在 **“设置”** 页点击 **“退出 Print To PDF”**。

**打印时忘记打开 App 怎么办？**  
没关系。任务会留在 macOS 的打印队列里，下次打开 Print To PDF 后自动接收，并保存到你设置的文件夹。建议在 **“设置”** 页打开 **“登录 Mac 时自动启动”**。免费额度用完时，已接收的打印文件会留在 App 的待处理文件夹，购买或次日额度重置后继续保存。

**免费额度如何计算？**
每天成功生成的前 2 份 PDF 免费，打印与文件转换共用额度，失败不占次数。年度会员 4 美元、终身 Pro 6 美元，购买后不限量；可在设置页恢复购买。

**每次开机都要手动打开吗？**  
在 **“设置”** 页打开 **“登录 Mac 时自动启动”** 即可。

**我的文件会被上传吗？**  
不会。打印和保存都在你的 Mac 上完成。只有购买、恢复购买和订阅状态验证需要连接 App Store。

**如何卸载？**  
先在 Print To PDF 的 **“设置”** 页点击 **“卸载打印机”**，再退出 App 并将它移到废纸篓。已经保存的 PDF 不会被删除。

**从 1.2 或更早版本升级后，旧文件要处理吗？**  
不需要。旧版用管理员密码安装的后端和图标已经不再使用，App 不会自动删除它们。点击 **“修复或重新安装”** 完成升级后，如果想彻底清理，在“终端”执行：

```sh
sudo rm -f /usr/libexec/cups/backend/printtopdf "/Library/Printers/Icons/Print To PDF.icns"
sudo rm -rf "/Users/Shared/Print To PDF"
```

## 需要帮助？

可以在 App 的 **“反馈”** 页填写反馈内容并发送，也可以发送邮件至 [lyzane.it@gmail.com](mailto:lyzane.it@gmail.com)。
