import AppKit
import SwiftUI

enum FeedbackKind: String, Identifiable {
    case suggestion
    case issue

    var id: String { rawValue }
    var title: String { self == .suggestion ? "功能建议" : "故障反馈" }
    var descriptionPrompt: String {
        self == .suggestion ? "请描述希望增加或改进的功能，以及它能解决什么问题。" : "请描述遇到的问题、出现时间和实际结果。"
    }
}

enum FeedbackEmail {
    static let recipient = "lyzane.it@gmail.com"

    static func subject(kind: FeedbackKind) -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知版本"
        return "Print To PDF \(kind.title) - \(version)"
    }

    static func body(
        kind: FeedbackKind,
        description: String,
        steps: String,
        expectation: String,
        diagnosticsAttached: Bool
    ) -> String {
        var userSection = "反馈类型：\(kind.title)\n\n情况说明：\n\(description.trimmingCharacters(in: .whitespacesAndNewlines))"
        if kind == .issue {
            userSection += "\n\n复现步骤：\n\(steps.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未填写" : steps.trimmingCharacters(in: .whitespacesAndNewlines))"
            userSection += "\n\n期望结果：\n\(expectation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未填写" : expectation.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
        let diagnosticSection = diagnosticsAttached
            ? "诊断报告已作为“Print-To-PDF-Diagnostic.txt”附件提供。报告不包含 PDF 内容，请在发送前检查。"
            : "用户选择不提供诊断报告。"
        return "【用户说明】\n\(userSection)\n\n【协助分析的信息】\n\(diagnosticSection)\n"
    }
}

@MainActor
final class FeedbackWindowController: NSObject {
    static let shared = FeedbackWindowController()

    private var window: NSWindow?
    private var hostingController: NSHostingController<FeedbackView>?

    private override init() {}

    func show(kind: FeedbackKind, model: AppModel) {
        let rootView = FeedbackView(kind: kind, model: model) { [weak self] in
            self?.window?.close()
        }
        let feedbackWindow: NSWindow
        if let window {
            feedbackWindow = window
            hostingController?.rootView = rootView
        } else {
            let hostingController = NSHostingController(rootView: rootView)
            let window = NSWindow(contentViewController: hostingController)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            window.isMovableByWindowBackground = true
            self.window = window
            self.hostingController = hostingController
            feedbackWindow = window
        }

        feedbackWindow.title = "Print To PDF - \(kind.title)"
        let visibleFrame = (NSApp.keyWindow?.screen ?? feedbackWindow.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 680, height: 800)
        let desiredHeight: CGFloat = kind == .suggestion ? 650 : 760
        let contentSize = NSSize(
            width: min(680, max(1, visibleFrame.width - 32)),
            height: min(desiredHeight, max(1, visibleFrame.height - 64))
        )
        feedbackWindow.contentMinSize = NSSize(
            width: min(520, contentSize.width),
            height: min(400, contentSize.height)
        )
        feedbackWindow.setContentSize(contentSize)
        feedbackWindow.center()

        var frame = feedbackWindow.frame
        frame.origin.x = min(max(frame.origin.x, visibleFrame.minX), max(visibleFrame.minX, visibleFrame.maxX - frame.width))
        frame.origin.y = min(max(frame.origin.y, visibleFrame.minY), max(visibleFrame.minY, visibleFrame.maxY - frame.height))
        feedbackWindow.setFrame(frame, display: false)
        NSApp.activate(ignoringOtherApps: true)
        feedbackWindow.makeKeyAndOrderFront(nil)
    }
}

struct FeedbackView: View {
    let kind: FeedbackKind
    @ObservedObject var model: AppModel
    let onClose: () -> Void

    @State private var description = ""
    @State private var steps = ""
    @State private var expectation = ""
    @State private var includeDiagnostics = true
    @State private var diagnosticReport = ""
    @State private var isGenerating = true
    @State private var statusMessage = ""
    @State private var mailService: NSSharingService?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(kind.title).font(.title2.bold())
                    Text("点击发送后会打开系统邮件 App，收件人为 \(FeedbackEmail.recipient)。内容不会自动发送，你可以先检查并修改。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    field(title: kind == .suggestion ? "建议内容（必填）" : "问题说明（必填）", prompt: kind.descriptionPrompt, text: $description, height: 90)
                    if kind == .issue {
                        field(title: "复现步骤", prompt: "例如：1. 打开… 2. 选择 Print To PDF… 3. 点击打印…", text: $steps, height: 70)
                        field(title: "期望结果", prompt: "你原本希望发生什么？", text: $expectation, height: 55)
                    }

                    Toggle("附上系统环境和近期诊断日志", isOn: $includeDiagnostics)
                    Text("诊断不包含 PDF 内容，会隐去用户目录和用户名；错误信息仍可能含有文档名。发送前可在下方检查。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    DisclosureGroup("预览诊断报告") {
                        Group {
                            if isGenerating {
                                HStack { ProgressView().controlSize(.small); Text("正在收集诊断信息…") }
                            } else {
                                ScrollView {
                                    Text(diagnosticReport)
                                        .font(.caption.monospaced())
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .frame(height: 180)
                            }
                        }
                        .padding(.top, 8)
                    }

                    if !statusMessage.isEmpty {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(24)
            }

            Divider()
            HStack {
                Button("复制全部内容", action: copyAll)
                    .disabled(isGenerating)
                if includeDiagnostics {
                    Button("导出诊断报告…", action: exportReport)
                        .disabled(isGenerating)
                }
                Spacer()
                Button("取消", action: onClose)
                Button(includeDiagnostics ? "打开邮件并附加报告" : "打开邮件", action: send)
                    .buttonStyle(.borderedProminent)
                    .disabled(isGenerating || description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: kind) {
            let outputFolder = model.outputFolder
            let launchAtLogin = model.launchAtLogin
            let printerInstalled = model.printerInstalled
            let report = await Task.detached(priority: .utility) {
                DiagnosticReporter.generate(
                    outputFolder: outputFolder,
                    launchAtLogin: launchAtLogin,
                    printerInstalled: printerInstalled
                )
            }.value
            diagnosticReport = report
            isGenerating = false
            DiagnosticLogger.record("feedback.report.generated", details: ["kind": kind.rawValue])
        }
    }

    private func field(title: String, prompt: String, text: Binding<String>, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline)
            ZStack(alignment: .topLeading) {
                TextEditor(text: text)
                    .font(.body)
                    .frame(height: height)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.25)))
                if text.wrappedValue.isEmpty {
                    Text(prompt)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private var mailBody: String {
        FeedbackEmail.body(
            kind: kind,
            description: description,
            steps: steps,
            expectation: expectation,
            diagnosticsAttached: includeDiagnostics
        )
    }

    private func send() {
        do {
            var items: [Any] = [mailBody]
            if includeDiagnostics {
                let reportDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(
                    at: reportDirectory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                let reportURL = reportDirectory.appendingPathComponent("Print-To-PDF-Diagnostic.txt")
                try diagnosticReport.write(to: reportURL, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: reportURL.path)
                items.append(reportURL as NSURL)
            }
            guard let service = NSSharingService(named: .composeEmail) else {
                openMailFallback()
                return
            }
            service.recipients = [FeedbackEmail.recipient]
            service.subject = FeedbackEmail.subject(kind: kind)
            mailService = service
            service.perform(withItems: items)
            statusMessage = "已请求系统邮件 App 创建邮件。请检查收件人、正文和附件，然后手动发送。"
            DiagnosticLogger.record("feedback.mail.requested", details: ["kind": kind.rawValue, "diagnostics": includeDiagnostics ? "yes" : "no"])
        } catch {
            statusMessage = "无法准备反馈邮件：\(error.localizedDescription)。可使用“复制全部内容”手动发送。"
        }
    }

    private func openMailFallback() {
        copyAll()
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = FeedbackEmail.recipient
        components.queryItems = [
            URLQueryItem(name: "subject", value: FeedbackEmail.subject(kind: kind)),
            URLQueryItem(name: "body", value: "请在此处粘贴已复制的反馈内容和诊断报告。")
        ]
        if let url = components.url {
            NSWorkspace.shared.open(url)
        }
        statusMessage = "无法直接创建带附件的邮件，全部内容已复制。请在打开的邮件中粘贴，或导出诊断报告后作为附件发送。"
    }

    private func copyAll() {
        let fullText = mailBody + (includeDiagnostics ? "\n【诊断报告全文】\n\(diagnosticReport)\n" : "")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(fullText, forType: .string)
        statusMessage = "反馈内容和诊断信息已复制，可粘贴到任意邮件客户端。"
    }

    private func exportReport() {
        let panel = NSSavePanel()
        panel.title = "导出诊断报告"
        panel.nameFieldStringValue = "Print-To-PDF-Diagnostic.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try diagnosticReport.write(to: url, atomically: true, encoding: .utf8)
            statusMessage = "诊断报告已导出。"
        } catch {
            statusMessage = "无法导出诊断报告：\(error.localizedDescription)"
        }
    }
}
