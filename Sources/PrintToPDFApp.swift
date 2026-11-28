import AppKit
import Darwin
import SwiftUI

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
                .frame(width: 560, height: 600)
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
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "printer.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Print To PDF").font(.largeTitle.bold())
                    Text("在任何 App 中打印，自动保存为 PDF")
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

            Toggle("登录 Mac 时自动启动", isOn: Binding(
                get: { model.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            ))

            HStack {
                Button("功能建议") { FeedbackWindowController.shared.show(kind: .suggestion, model: model) }
                Button("故障反馈") { FeedbackWindowController.shared.show(kind: .issue, model: model) }
                Spacer()
                Button("退出 Print To PDF") { NSApp.terminate(nil) }
            }

            Divider()
            Text("使用方法：在任意 App 的打印窗口中选择“Print To PDF”。关闭此窗口后，可点击菜单栏打印机图标重新打开，后台仍会自动处理打印任务。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .onAppear { model.refreshPrinterStatus() }
    }
}
