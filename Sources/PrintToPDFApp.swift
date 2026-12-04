import AppKit
import Darwin
import SwiftUI

enum AppInfo {
    static var shortVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? L10n.string("app.unknown_version")
    }

    static var displayVersion: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? shortVersion : "\(shortVersion) (\(build))"
    }

    static var releaseDate: String {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "PrintToPDFReleaseDate") as? String else {
            return L10n.string("app.unknown")
        }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withFullDate]
        guard let date = parser.date(from: value) else { return value }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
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
    private static let mainWindowTitle = "Print To PDF"

    private var statusItem: NSStatusItem?
    private var mainWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        DispatchQueue.main.async {
            self.mainWindow = Self.findMainWindow(in: NSApp.windows)
            self.mainWindow?.isReleasedWhenClosed = false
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
        item.button?.toolTip = L10n.string("status.open_app")
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        statusItem = item
    }

    @objc private func statusItemClicked() {
        DiagnosticLogger.record("status_item.clicked")
        showMainWindow()
    }

    static func findMainWindow(in windows: [NSWindow]) -> NSWindow? {
        windows.first { $0.title == mainWindowTitle }
    }

    @objc func showMainWindow() {
        let window = mainWindow ?? Self.findMainWindow(in: NSApp.windows)
        mainWindow = window
        if let window {
            window.isReleasedWhenClosed = false
            window.canHide = false
            if NSApp.isHidden { NSApp.unhide(nil) }
            window.makeKeyAndOrderFront(nil)
            // Activation can be refused, so the window must also be ordered in front on its own.
            window.orderFrontRegardless()
        } else {
            DiagnosticLogger.record("window.show_failed", details: ["window_count": String(NSApp.windows.count)])
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct MainView: View {
    @ObservedObject var model: AppModel
    @StateObject private var purchases = PurchaseManager.shared
    @StateObject private var quota = UsageQuota.shared

    var body: some View {
        VStack(spacing: 0) {
            TabView {
                SettingsView(model: model, purchases: purchases, quota: quota)
                    .tabItem { Label(L10n.string("tab.settings"), systemImage: "gearshape") }
                FileConversionView(model: model, purchases: purchases, quota: quota)
                    .tabItem { Label(L10n.string("tab.conversion"), systemImage: "doc.badge.arrow.up") }
                FeedbackView(model: model)
                    .tabItem { Label(L10n.string("tab.feedback"), systemImage: "bubble.left.and.bubble.right") }
            }

            Divider()
            HStack {
                Spacer()
                Button(L10n.string("app.quit")) { NSApp.terminate(nil) }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }
            .padding(24)
        }
        .onAppear {
            purchases.start()
            model.refreshPrinterStatus()
        }
        .sheet(isPresented: $model.showingMembership) {
            MembershipSheetView(purchases: purchases, quota: quota)
        }
    }
}

private struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var purchases: PurchaseManager
    @ObservedObject var quota: UsageQuota

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        Label(L10n.string("settings.save_location"), systemImage: "folder.fill")
                            .font(.headline)
                        Text(model.outputFolder?.path ?? L10n.string("settings.no_folder"))
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .foregroundStyle(model.outputFolder == nil ? .secondary : .primary)
                        HStack {
                            Button(L10n.string("settings.choose_folder")) { model.chooseOutputFolder() }
                            Button(L10n.string("settings.open")) { model.openOutputFolder() }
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
                            Text(L10n.string(model.printerInstalled ? "settings.printer_installed" : "settings.printer_not_installed"))
                                .font(.headline)
                        }
                        Text(model.statusMessage)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if model.isBusy { ProgressView().controlSize(.small) }
                        HStack {
                            Button(L10n.string(model.printerInstalled ? "settings.reinstall" : "settings.install")) {
                                model.installPrinter()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.isBusy || model.outputFolder == nil)
                            Button(L10n.string("settings.uninstall")) { model.uninstallPrinter() }
                                .disabled(model.isBusy || !model.printerInstalled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                GroupBox {
                    Toggle(L10n.string("settings.launch_at_login"), isOn: Binding(
                        get: { model.launchAtLogin },
                        set: { model.setLaunchAtLogin($0) }
                    ))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                MembershipSettingsView(purchases: purchases, quota: quota)

                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        Label(L10n.string("settings.about"), systemImage: "info.circle.fill")
                            .font(.headline)
                        LabeledContent(L10n.string("settings.version"), value: AppInfo.displayVersion)
                        LabeledContent(L10n.string("settings.release_date"), value: AppInfo.releaseDate)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                Text(L10n.string("settings.print_instructions"))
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
    @ObservedObject var purchases: PurchaseManager
    @ObservedObject var quota: UsageQuota

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            GroupBox {
                VStack(spacing: 12) {
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.down.doc.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(.blue)
                    Text(L10n.string("conversion.drop_files"))
                        .font(.headline)
                    Text(L10n.string("conversion.supported_formats"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if model.isConvertingDocuments {
                        ProgressView().controlSize(.small)
                    }
                    if model.documentConversionHasError {
                        conversionStatus(icon: "exclamationmark.triangle.fill", color: .red)
                    } else if model.documentConversionLimitReached {
                        conversionStatus(icon: "crown.fill", color: .orange)
                    } else if model.documentConversionSucceeded {
                        conversionStatus(icon: "checkmark.circle.fill", color: .green)
                    } else {
                        Text(model.documentConversionMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button(L10n.string("conversion.choose_files")) { model.chooseDocuments() }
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

            VStack(alignment: .leading, spacing: 10) {
                MembershipStatusView(purchases: purchases, quota: quota) { model.showMembership() }
                VStack(alignment: .leading, spacing: 6) {
                    Label(L10n.string("settings.save_location"), systemImage: "folder")
                        .font(.headline)
                    Text(model.outputFolder?.path ?? L10n.string("conversion.no_folder"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Text(L10n.string("conversion.location_note"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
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
