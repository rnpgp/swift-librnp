//
//  PaperKeyPrintView.swift
//  RnpMailUI
//
//  Printable layout for the paper-key backup. Uses NSPrintOperation
//  to produce a standard Mac print dialog. The layout includes:
//  - header with fingerprint, algorithm, date
//  - the hex body in monospaced columns
//  - QR codes for machine-readable scanning
//  - instructions for restoration
//

import MailSecurityEngine
import SwiftUI
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// View formatted for printing the paper-key backup. The caller
/// passes the paper-key text (from KeyManager.exportPaperKey) and
/// the view renders it in a printable layout with hex + QR codes.
public struct PaperKeyPrintView: View {
    public let paperKeyText: String
    public let fingerprint: String

    public init(paperKeyText: String, fingerprint: String) {
        self.paperKeyText = paperKeyText
        self.fingerprint = fingerprint
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("RNP Paper-Key Backup")
                .font(.title.bold())

            Text("Fingerprint: \(fingerprint)")
                .font(.headline)
                .accessibilityIdentifier("paperkey-print.fingerprint")

            Text("Instructions")
                .font(.headline)
            Text(instructions)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            Text("Secret-key data (hex):")
                .font(.headline)
            ScrollView {
                Text(paperKeyText)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 300)

            let qrChunks = QRCodeGenerator.chunkForQR(paperKeyText)
            if !qrChunks.isEmpty {
                Divider()
                Text("QR codes (scan with a phone camera):")
                    .font(.headline)
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        ForEach(qrChunks.indices, id: \.self) { index in
                            if let qr = QRCodeGenerator.generate(from: qrChunks[index], scale: 8) {
                                Image(rnpImage: qr)
                                    .interpolation(.none)
                                    .accessibilityLabel("QR code \(index + 1) of \(qrChunks.count)")
                            }
                        }
                    }
                }
                .frame(maxHeight: 160)
            }
        }
        .padding(40)
        .frame(width: 612, height: 792) // US Letter at 72dpi
    }

    private var instructions: String {
        """
        Store this page in a safe, offline location. Anyone with this paper \
        and your keyring passphrase can read your encrypted mail.

        To restore: open the RNP app → Settings → Restore from backup → \
        paste or type the hex text below. Or use the upstream paperkey tool: \
        paperkey --restore < this-text | gpg --import
        """
    }
}

/// Helper that presents the system print dialog for a paper-key.
#if os(macOS)
public enum PaperKeyPrinter {
    /// Presents `NSPrintOperation` for the given paper-key text.
    /// The caller ensures the keyring's secret export has already
    /// produced the text via `KeyManager.exportPaperKey`.
    public static func print(paperKeyText: String, fingerprint: String) {
        let view = PaperKeyPrintView(
            paperKeyText: paperKeyText,
            fingerprint: fingerprint
        )
        let hosting = NSHostingView(rootView: view)
        let printOperation = NSPrintOperation(view: hosting)
        printOperation.run()
    }
}
#else
public enum PaperKeyPrinter {
    /// Presents the system print sheet with the fingerprint and paper-key
    /// text. The QR layout of `PaperKeyPrintView` is SwiftUI-only; the
    /// print formatter carries the human-readable content so the key can
    /// still be printed on iOS.
    public static func print(paperKeyText: String, fingerprint: String) {
        Task { @MainActor in
            presentPrintController(paperKeyText: paperKeyText, fingerprint: fingerprint)
        }
    }

    @MainActor
    private static func presentPrintController(paperKeyText: String, fingerprint: String) {
        let markup = """
        <html><body>
        <h1>RNP Paper-Key Backup</h1>
        <p><b>Instructions</b></p>
        <p>Store this page in a safe, offline location. Anyone with this paper and \
        your keyring passphrase can read your encrypted mail.</p>
        <p><b>Fingerprint:</b> \(escapeHTML(fingerprint))</p>
        <p><b>Secret-key data (hex):</b></p>
        <pre style="font-family: monospace;">\(escapeHTML(paperKeyText))</pre>
        </body></html>
        """
        let controller = UIPrintInteractionController.shared
        controller.printFormatter = UIMarkupTextPrintFormatter(markupText: markup)
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
           let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first
        {
            controller.present(
                from: window.bounds,
                in: window,
                animated: true,
                completionHandler: nil
            )
        } else {
            controller.present(animated: true, completionHandler: nil)
        }
    }

    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
#endif
