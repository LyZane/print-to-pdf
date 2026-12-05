import AppKit
import SwiftUI

enum FeedbackEmail {
    static let recipient = "lyzane.it@gmail.com"

    static var subject: String {
        L10n.format("feedback.mail.subject", AppInfo.shortVersion)
    }

    static func body(description: String, diagnosticsAttached: Bool) -> String {
        let userSection = L10n.format(
            "feedback.mail.description", description.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        let diagnosticSection = L10n.string(
            diagnosticsAttached ? "feedback.mail.diagnostics_attached" : "feedback.mail.diagnostics_omitted"
        )
        return L10n.format(
            "feedback.mail.body", L10n.string("feedback.mail.user_section"), userSection,
            L10n.string("feedback.mail.analysis_section"), diagnosticSection
        )
    }
}

struct FeedbackView: View {
    @ObservedObject var model: AppModel

    @State private var description = ""
    @State private var includeDiagnostics = true
    @State private var isDiagnosticReportExpanded = false
    @State private var diagnosticReport = ""
    @State private var isGenerating = true
    @State private var statusMessage = ""
    @State private var mailService: NSSharingService?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    field(
                        title: L10n.string("feedback.field.title"),
                        prompt: L10n.string("feedback.field.prompt"),
                        text: $description,
                        height: 140
                    )

                    GroupBox {
                        VStack(alignment: .leading, spacing: 12) {
                            Toggle(L10n.string("feedback.include_diagnostics"), isOn: $includeDiagnostics)
                            Text(L10n.string("feedback.privacy_note"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.leading, 24)

                            if includeDiagnostics {
                                DisclosureGroup(isExpanded: $isDiagnosticReportExpanded) {
                                    Group {
                                        if isGenerating {
                                            HStack(spacing: 8) {
                                                ProgressView().controlSize(.small)
                                                Text(L10n.string("feedback.generating"))
                                            }
                                        } else {
                                            ScrollView {
                                                Text(diagnosticReport)
                                                    .font(.caption.monospaced())
                                                    .textSelection(.enabled)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                            }
                                            .frame(height: 160)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6)
                                            .fill(Color(NSColor.textBackgroundColor))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(Color.secondary.opacity(0.2))
                                    )
                                    .padding(.top, 8)
                                } label: {
                                    Button {
                                        isDiagnosticReportExpanded.toggle()
                                    } label: {
                                        Text(L10n.string("feedback.preview_report"))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                                .font(.callout)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(4)
                    } label: {
                        Label(L10n.string("feedback.diagnostics"), systemImage: "doc.text.magnifyingglass")
                            .font(.headline)
                            .padding(.leading, -10)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Label(L10n.string("feedback.mail_app"), systemImage: "envelope")
                            .font(.headline)
                        Text(L10n.format("feedback.mail_explanation", FeedbackEmail.recipient))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(24)
                .padding(.top, 0)
            }

            Divider()
            if !statusMessage.isEmpty {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
            }
            HStack(spacing: 12) {
                Button(L10n.string("feedback.copy_all"), action: copyAll)
                    .disabled(isGenerating)
                if includeDiagnostics {
                    Button(L10n.string("feedback.export_report"), action: exportReport)
                        .disabled(isGenerating)
                }
                Spacer()
                Button(L10n.string(includeDiagnostics ? "feedback.open_mail_with_report" : "feedback.open_mail"), action: send)
                    .buttonStyle(.borderedProminent)
                    .disabled(isGenerating || description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            let outputFolder = model.outputFolder
            let launchAtLogin = model.launchAtLogin
            let printerInstalled = model.printerInstalled
            let printServerPort = model.printServerPort
            let jobEvents = model.printJobEvents()
            let report = await Task.detached(priority: .utility) {
                DiagnosticReporter.generate(
                    outputFolder: outputFolder,
                    launchAtLogin: launchAtLogin,
                    printerInstalled: printerInstalled,
                    printServerPort: printServerPort,
                    jobEvents: jobEvents
                )
            }.value
            diagnosticReport = report
            isGenerating = false
            DiagnosticLogger.record("feedback.report.generated")
        }
    }

    private func field(title: String, prompt: String, text: Binding<String>, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            ZStack(alignment: .topLeading) {
                TextEditor(text: text)
                    .font(.body)
                    .frame(height: height)
                    .scrollContentBackground(.hidden)
                    .background(Color.clear)
                if text.wrappedValue.isEmpty {
                    Text(prompt)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(NSColor.textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.secondary.opacity(0.25))
            )
        }
    }

    private var mailBody: String {
        FeedbackEmail.body(description: description, diagnosticsAttached: includeDiagnostics)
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
            service.subject = FeedbackEmail.subject
            mailService = service
            service.perform(withItems: items)
            statusMessage = L10n.string("feedback.mail_requested")
            DiagnosticLogger.record("feedback.mail.requested", details: ["diagnostics": includeDiagnostics ? "yes" : "no"])
        } catch {
            statusMessage = L10n.format("feedback.mail_preparation_failed", error.localizedDescription)
        }
    }

    private func openMailFallback() {
        copyAll()
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = FeedbackEmail.recipient
        components.queryItems = [
            URLQueryItem(name: "subject", value: FeedbackEmail.subject),
            URLQueryItem(name: "body", value: L10n.string("feedback.paste_here"))
        ]
        if let url = components.url {
            NSWorkspace.shared.open(url)
        }
        statusMessage = L10n.string("feedback.mail_fallback")
    }

    private func copyAll() {
        let reportSection = includeDiagnostics
            ? L10n.format("feedback.full_report_section", diagnosticReport)
            : ""
        let fullText = mailBody + reportSection
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(fullText, forType: .string)
        statusMessage = L10n.string("feedback.copied")
    }

    private func exportReport() {
        let panel = NSSavePanel()
        panel.title = L10n.string("feedback.export_title")
        panel.nameFieldStringValue = "Print-To-PDF-Diagnostic.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try diagnosticReport.write(to: url, atomically: true, encoding: .utf8)
            statusMessage = L10n.string("feedback.report_exported")
        } catch {
            statusMessage = L10n.format("feedback.export_failed", error.localizedDescription)
        }
    }
}
