import AppKit
import Darwin
import SwiftUI

enum AppInfo {
    static var shortVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知版本"
    }

    static var displayVersion: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? shortVersion : "\(shortVersion) (\(build))"
    }

    static var releaseDate: String {
        Bundle.main.object(forInfoDictionaryKey: "PrintToPDFReleaseDate") as? String ?? "未知"
    }
}

@main
struct PrintToPDFApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared

    init() {
        if CommandLine.arguments.contains("--self-test") {
            ProductSelfTest.run()
            Darwin.exit(0)
        }
    }

    var body: some Scene {
        Window("Print To PDF", id: "main") {
            MainView(model: model)
                .frame(width: 680, height: 600)
        }
        .windowResizability(.contentSize)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        DispatchQueue.main.async {
            if CommandLine.arguments.contains("--background") {
                NSApp.windows.forEach { $0.close() }
            } else {
                self.showMainWindow()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "printer.fill", accessibilityDescription: "Print To PDF")
        item.button?.toolTip = "打开 Print To PDF"
        item.button?.target = self
        item.button?.action = #selector(showMainWindow)
        statusItem = item
    }

    @objc func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.title == "Print To PDF" }) {
            window.isReleasedWhenClosed = false
            window.makeKeyAndOrderFront(nil)
        }
    }
}

struct MainView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            TabView {
                SettingsView(model: model)
                    .tabItem { Label("设置", systemImage: "gearshape") }
                FileConversionView(model: model)
                    .tabItem { Label("文件转换", systemImage: "doc.badge.arrow.up") }
                FeedbackTabView(model: model)
                    .tabItem { Label("建议与反馈", systemImage: "bubble.left.and.bubble.right") }
            }

            Divider()
            HStack {
                Spacer()
                Button("退出 Print To PDF") { NSApp.terminate(nil) }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }
            .padding(24)
        }
        .onAppear { model.refreshPrinterStatus() }
    }
}

private struct SettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("设置").font(.largeTitle.bold())
                        Text("管理 PDF 保存位置、虚拟打印机和启动方式")
                            .foregroundStyle(.secondary)
                    }
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("PDF 保存位置", systemImage: "folder.fill")
                            .font(.headline)
                        Text(model.outputFolder?.path ?? "尚未选择文件夹")
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .foregroundStyle(model.outputFolder == nil ? .secondary : .primary)
                        HStack {
                            Button("选择文件夹…") { model.chooseOutputFolder() }
                            Button("打开") { model.openOutputFolder() }
                                .disabled(model.outputFolder == nil)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Circle()
                                .fill(model.printerInstalled ? Color.green : Color.orange)
                                .frame(width: 9, height: 9)
                            Text(model.printerInstalled ? "虚拟打印机已安装" : "虚拟打印机未安装")
                                .font(.headline)
                        }
                        Text(model.statusMessage)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if model.isBusy { ProgressView().controlSize(.small) }
                        HStack {
                            Button(model.printerInstalled ? "修复或重新安装" : "安装虚拟打印机") {
                                model.installPrinter()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.isBusy || model.outputFolder == nil)
                            Button("卸载打印机") { model.uninstallPrinter() }
                                .disabled(model.isBusy || !model.printerInstalled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                GroupBox {
                    Toggle("登录 Mac 时自动启动", isOn: Binding(
                        get: { model.launchAtLogin },
                        set: { model.setLaunchAtLogin($0) }
                    ))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("关于 Print To PDF", systemImage: "info.circle.fill")
                            .font(.headline)
                        LabeledContent("版本号", value: AppInfo.displayVersion)
                        LabeledContent("发布时间", value: AppInfo.releaseDate)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                Text("在任意 App 的打印窗口中选择“Print To PDF”，即可将打印结果保存到上述文件夹。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
        }
    }
}

private struct FileConversionView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "doc.badge.arrow.up")
                    .font(.system(size: 32))
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 4) {
                    Text("文件转换").font(.largeTitle.bold())
                    Text("无需安装虚拟打印机，直接把文档或图片转换为 PDF")
                        .foregroundStyle(.secondary)
                }
            }

            GroupBox {
                VStack(spacing: 12) {
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.down.doc.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(.blue)
                    Text("把文件拖到这里，直接转换为 PDF")
                        .font(.headline)
                    Text("DOC/DOCX、ODT、RTF、TXT、MD、CSV 和常见图片")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if model.isConvertingDocuments {
                        ProgressView().controlSize(.small)
                    }
                    if model.documentConversionHasError {
                        conversionStatus(icon: "exclamationmark.triangle.fill", color: .red)
                    } else if model.documentConversionSucceeded {
                        conversionStatus(icon: "checkmark.circle.fill", color: .green)
                    } else {
                        Text(model.documentConversionMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("选择文件…") { model.chooseDocuments() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.isConvertingDocuments || model.outputFolder == nil)
                    Spacer(minLength: 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.blue.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(
                            model.documentConversionHasError
                                ? Color.red.opacity(0.7)
                                : model.documentConversionSucceeded ? Color.green.opacity(0.7) : Color.blue.opacity(0.5),
                            style: StrokeStyle(lineWidth: 1.5, dash: [6])
                        )
                )
                .onDrop(of: ["public.file-url"], isTargeted: nil) { providers in
                    model.convertDroppedFiles(providers)
                    return true
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 6) {
                Label("PDF 保存位置", systemImage: "folder")
                    .font(.headline)
                Text(model.outputFolder?.path ?? "尚未选择文件夹，请先在“设置”页选择。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Text("可在“设置”页更改保存位置；转换后会保留原文件。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(24)
    }

    private func conversionStatus(icon: String, color: Color) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: icon)
            Text(model.documentConversionMessage)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(color.opacity(0.12))
        )
    }
}

private struct FeedbackKindTabBar: View {
    @Binding var selection: FeedbackKind

    var body: some View {
        HStack(spacing: 0) {
            ForEach(FeedbackKind.allCases) { kind in
                let isSelected = selection == kind
                Button {
                    selection = kind
                } label: {
                    VStack(spacing: 8) {
                        Label(
                            kind.title,
                            systemImage: kind == .suggestion ? "lightbulb" : "wrench.and.screwdriver"
                        )
                        .font(.body.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        .frame(maxWidth: .infinity)
                        Rectangle()
                            .fill(isSelected ? Color.accentColor : Color.clear)
                            .frame(height: 2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .frame(width: 320)
        .background(alignment: .bottom) {
            Divider()
        }
    }
}

private struct FeedbackTabView: View {
    @ObservedObject var model: AppModel
    @State private var kind: FeedbackKind = .suggestion

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("建议与反馈").font(.largeTitle.bold())
                        Text("告诉我们你的使用感受或遇到的问题")
                            .foregroundStyle(.secondary)
                    }
                }
                FeedbackKindTabBar(selection: $kind)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)

            FeedbackView(kind: kind, model: model)
        }
    }
}
