//
//  MailSecurityBannerView+iOS.swift
//  swift-rnp
//
//  UIKit implementation of the OpenPGP security banner for iOS. Mirrors the
//  AppKit banner's public API (Signer, EncryptionInfo, fetch action) and
//  presentation so hosts can compile and use the same type on both
//  platforms. The AppKit implementation lives in MailSecurityBannerView.swift.
//

#if os(iOS)
import MailSecurityEngine
import Librnp
import TrustStore
import UIKit

/// Renders the "OpenPGP signature" banner: a branded header, an optional
/// encryption-status line, and one row stack per signer with the signer's
/// trust state and actions.
public final class MailSecurityBannerView: UIView {

    /// One signer row in the banner.
    public struct Signer {
        /// Display name, typically the signer's user ID or fingerprint.
        public let label: String
        /// Decode-time context for trust lookup; `nil` when unavailable.
        public let context: SignerContext?

        public init(label: String, context: SignerContext?) {
            self.label = label
            self.context = context
        }
    }

    /// Outcome of a "Fetch signer key" attempt, reported back to the banner
    /// through the action's completion handler.
    public enum SignerKeyFetchOutcome: Equatable, Sendable {
        /// The key was imported. The host is expected to rebuild the banner
        /// with the re-verified signature status, so the banner itself does
        /// nothing further.
        case success
        /// The fetch failed; the banner shows the message inline and
        /// re-enables the button so the user can retry.
        case failure(String)
    }

    /// Action invoked when the user taps "Fetch signer key" for a signer.
    /// The completion handler must be called on the main thread.
    public typealias SignerKeyFetchAction = (Signer, @escaping (SignerKeyFetchOutcome) -> Void) -> Void

    /// Encryption status of the decoded message, supplied by the handler.
    public struct EncryptionInfo: Equatable, Sendable {
        /// Whether the message was encrypted (and successfully decrypted).
        public let isEncrypted: Bool
        /// Decryption problem reported at decode time, if any.
        public let errorDescription: String?

        public init(isEncrypted: Bool, errorDescription: String? = nil) {
            self.isEncrypted = isEncrypted
            self.errorDescription = errorDescription
        }
    }

    private let signers: [Signer]
    private let trustStore: TrustStore?
    private let encryption: EncryptionInfo?
    private let onFetchSignerKey: SignerKeyFetchAction?
    /// Failure messages from the most recent fetch attempt per signer,
    /// keyed by `fetchIdentifier`; shown inline under the signer's buttons.
    private var fetchFailures: [String: String] = [:]
    private let stack = UIStackView()

    public init(
        signers: [Signer],
        trustStore: TrustStore?,
        encryption: EncryptionInfo? = nil,
        onFetchSignerKey: SignerKeyFetchAction? = nil
    ) {
        self.signers = signers
        self.trustStore = trustStore
        self.encryption = encryption
        self.onFetchSignerKey = onFetchSignerKey
        super.init(frame: .zero)
        setUpViews()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - View construction

    private func setUpViews() {
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
        populate()
    }

    private func populate() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let header = headerRow
        stack.addArrangedSubview(header)

        if let encryptionSection {
            stack.addArrangedSubview(encryptionSection)
            stack.addArrangedSubview(makeSeparator())
        }
        for row in signerRows {
            stack.addArrangedSubview(row)
        }
    }

    /// Rebuilds the banner content, e.g. after a "Mark as Verified" action
    /// changed the trust state.
    private func refreshContent() {
        populate()
    }

    private var headerRow: UIView {
        let icon = makeSymbolView(
            name: "lock.shield.fill",
            color: BannerBrand.primary,
            pointSize: 15,
            weight: .semibold
        )
        let title = makeLabel("OpenPGP signature", font: .boldSystemFont(ofSize: UIFont.systemFontSize))
        return makeHorizontalRow([icon, title], alignment: .center)
    }

    private var encryptionSection: UIView? {
        guard let encryption else { return nil }

        let icon = makeSymbolView(
            name: encryption.isEncrypted ? "lock.fill" : "lock.open",
            color: encryption.isEncrypted ? BannerBrand.primary : .secondaryLabel,
            pointSize: 12,
            weight: .medium
        )
        let statusLabel = makeLabel(
            encryption.isEncrypted ? "Encrypted message" : "This message was not encrypted",
            font: .systemFont(ofSize: UIFont.systemFontSize, weight: .medium)
        )
        if !encryption.isEncrypted {
            statusLabel.textColor = .secondaryLabel
        }
        statusLabel.accessibilityIdentifier = "rnp.banner.encryption-status"

        var textRows: [UIView] = [statusLabel]
        if encryption.isEncrypted {
            let detail = makeLabel(
                "This message was protected with OpenPGP and decrypted by RNP.",
                font: .systemFont(ofSize: UIFont.smallSystemFontSize),
                color: .secondaryLabel
            )
            textRows.append(detail)
        }
        if let error = encryption.errorDescription, !error.isEmpty {
            let errorLabel = makeLabel(
                "Decryption problem: \(error)",
                font: .systemFont(ofSize: UIFont.smallSystemFontSize),
                color: BannerBrand.critical
            )
            textRows.append(errorLabel)
        }

        let textStack = makeVerticalStack(textRows, spacing: 3)
        let row = makeHorizontalRow([icon, textStack], alignment: .top)
        row.isAccessibilityElement = false
        row.accessibilityLabel = statusLabel.text
        return row
    }

    private func makeSeparator() -> UIView {
        let separator = UIView()
        separator.backgroundColor = .separator
        separator.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return separator
    }

    private var signerRows: [UIView] {
        guard !signers.isEmpty else {
            return [makeLabel("No valid signatures found on this message.")]
        }
        return signers.map { row(for: $0) }
    }

    private func row(for signer: Signer) -> UIView {
        let status = signer.context.flatMap { RnpSignatureStatus(rawValue: $0.status) } ?? .unknown
        let model: SignerTrustViewModel
        var trust: TrustState?
        if let trustStore {
            if let fingerprint = signer.context?.fingerprint {
                trust = trustStore.state(forFpr: fingerprint)
            } else {
                trust = .unverified
            }
            let invalidReason = signer.context?.invalidReason.flatMap(InvalidSignatureReason.init(rawValue:))
            model = mapSignerTrust(
                status: status,
                trust: trust ?? .unverified,
                keyExpiration: signer.context?.keyExpiration,
                invalidReason: invalidReason
            )
        } else {
            model = SignerTrustViewModel(
                label: "Trust state unavailable",
                detail: "Trust information cannot be loaded while the keyring is unavailable.",
                intent: .caution,
                reviewDeepLink: false
            )
        }

        let intentColor = color(for: model.intent)
        let icon = makeSymbolView(
            name: symbolName(for: model.intent),
            color: intentColor,
            pointSize: 13,
            weight: .semibold
        )

        let nameLabel = makeLabel(signer.label, font: .systemFont(ofSize: UIFont.systemFontSize, weight: .medium))
        let trustLabel = makeLabel(model.label, font: .boldSystemFont(ofSize: UIFont.smallSystemFontSize), color: intentColor)
        let detailLabel = makeLabel(
            model.detail,
            font: .systemFont(ofSize: UIFont.smallSystemFontSize),
            color: .secondaryLabel
        )

        var rows: [UIView] = [nameLabel, trustLabel, detailLabel]

        let buttons = actionButtons(for: signer, model: model, trust: trust)
        if !buttons.isEmpty {
            let buttonRow = UIStackView(arrangedSubviews: buttons)
            buttonRow.axis = .horizontal
            buttonRow.alignment = .center
            buttonRow.spacing = 8
            rows.append(buttonRow)
        }

        if let identifier = fetchIdentifier(for: signer), let message = fetchFailures[identifier] {
            let errorLabel = makeLabel(
                message,
                font: .systemFont(ofSize: UIFont.smallSystemFontSize),
                color: BannerBrand.critical
            )
            errorLabel.accessibilityIdentifier = "rnp.banner.fetch-error.\(identifier)"
            rows.append(errorLabel)
        }

        let textStack = makeVerticalStack(rows, spacing: 3)
        textStack.setCustomSpacing(6, after: detailLabel)
        let rowStack = makeHorizontalRow([icon, textStack], alignment: .top)
        rowStack.accessibilityLabel = "\(signer.label): \(model.label)"
        return rowStack
    }

    // MARK: - Actions

    private func actionButtons(for signer: Signer, model: SignerTrustViewModel, trust: TrustState?) -> [UIButton] {
        var buttons: [UIButton] = []

        let status = signer.context.flatMap { RnpSignatureStatus(rawValue: $0.status) } ?? .unknown
        let fingerprint = signer.context?.fingerprint.flatMap { $0.isEmpty ? nil : $0 }

        let keyFetchable = status == .signerUnknown || (status == .invalid && fingerprint == nil)
        if keyFetchable, onFetchSignerKey != nil, let identifier = fetchIdentifier(for: signer) {
            let fetch = makeButton(
                title: "Fetch signer key",
                identifier: "rnp.banner.fetch-signer-key.\(identifier)",
                handler: { [weak self] button in
                    self?.fetchSignerKey(signer: signer, identifier: identifier, button: button)
                }
            )
            fetch.accessibilityHint = "Looks up the signer's public key on public keyservers and imports it."
            buttons.append(fetch)
        }

        if let fingerprint {
            if model.reviewDeepLink {
                let link = makeButton(
                    title: "View Key in RNP",
                    identifier: "rnp.banner.view-key.\(fingerprint)",
                    handler: { _ in
                        guard let url = URL(string: "rnpmail://review/\(fingerprint)") else { return }
                        UIApplication.shared.open(url)
                    }
                )
                link.accessibilityHint = "Opens the key detail in the RNP app."
                buttons.append(link)
            }

            let copy = makeButton(
                title: "Copy Fingerprint",
                identifier: "rnp.banner.copy-fingerprint.\(fingerprint)",
                handler: { button in
                    UIPasteboard.general.string = fingerprint
                    button.setTitle("Copied", for: .normal)
                    button.isEnabled = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak button] in
                        button?.setTitle("Copy Fingerprint", for: .normal)
                        button?.isEnabled = true
                    }
                }
            )
            copy.accessibilityHint = "Copies the signer's key fingerprint to the clipboard."
            buttons.append(copy)

            if trustStore != nil, trust == .unverified {
                let verify = makeButton(
                    title: "Mark as Verified",
                    identifier: "rnp.banner.mark-verified.\(fingerprint)",
                    handler: { [weak self] _ in
                        guard let self, let trustStore = self.trustStore,
                              (try? trustStore.markVerified(fingerprint: fingerprint)) != nil
                        else {
                            return
                        }
                        self.refreshContent()
                    }
                )
                verify.accessibilityHint = "Confirms that you verified this key's fingerprint and marks the key as verified."
                buttons.append(verify)
            }
        }

        if status == .invalid {
            let identifier = reportIdentifier(for: signer)
            let report = makeButton(
                title: "Report Issue",
                identifier: "rnp.banner.report-issue.\(identifier)",
                handler: { _ in
                    guard let url = Self.reportIssueURL(for: signer) else { return }
                    UIApplication.shared.open(url)
                }
            )
            report.accessibilityHint = "Opens a pre-filled issue report in your browser."
            buttons.append(report)
        }

        return buttons
    }

    private func fetchSignerKey(signer: Signer, identifier: String, button: UIButton) {
        guard let onFetchSignerKey else { return }
        fetchFailures.removeValue(forKey: identifier)
        button.isEnabled = false
        button.setTitle("Fetching…", for: .normal)
        onFetchSignerKey(signer) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .success:
                // The host rebuilds the banner with the re-verified status.
                break
            case let .failure(message):
                self.fetchFailures[identifier] = message
                self.refreshContent()
            }
        }
    }

    private func symbolName(for intent: SignerTrustIntent) -> String {
        switch intent {
        case .positive:
            return "checkmark.shield.fill"
        case .neutral:
            return "questionmark.shield"
        case .caution:
            return "exclamationmark.shield.fill"
        case .critical:
            return "xmark.shield.fill"
        }
    }

    private func color(for intent: SignerTrustIntent) -> UIColor {
        switch intent {
        case .positive:
            return BannerBrand.verified
        case .neutral:
            return BannerBrand.unverified
        case .caution:
            return BannerBrand.unverified
        case .critical:
            return BannerBrand.critical
        }
    }

    /// Identifier used to fetch a signer's key: the fingerprint when known,
    /// otherwise the signer's email address.
    private func fetchIdentifier(for signer: Signer) -> String? {
        if let fingerprint = signer.context?.fingerprint, !fingerprint.isEmpty {
            return fingerprint
        }
        if let email = signer.context?.email, !email.isEmpty {
            return email
        }
        return nil
    }

    /// Identifier for the "Report Issue" button: the fingerprint when
    /// known, otherwise the signer label.
    private func reportIdentifier(for signer: Signer) -> String {
        if let fingerprint = signer.context?.fingerprint, !fingerprint.isEmpty {
            return fingerprint
        }
        return signer.label
    }

    /// Pre-filled GitHub issue URL for the "Report Issue" action of an
    /// invalid signature, carrying the verification status and failure
    /// reason so the report is actionable without the user having to
    /// describe them.
    static func reportIssueURL(for signer: Signer) -> URL? {
        let status = signer.context.flatMap { RnpSignatureStatus(rawValue: $0.status) } ?? .unknown
        var components = URLComponents(
            string: "https://github.com/rnpgp/rnp-mailapp-extension/issues/new"
        )
        components?.queryItems = [
            URLQueryItem(name: "title", value: "Invalid OpenPGP signature in Apple Mail"),
            URLQueryItem(name: "body", value: """
            ## What happened

            Mail showed an "Invalid signature" warning for a message.

            - Signer: \(signer.label)
            - Signature status: \(status.rawValue)
            - Failure reason: \(signer.context?.invalidReason ?? "unknown")
            - Signer key fingerprint: \(signer.context?.fingerprint ?? "unknown")

            ## What you expected

            The signature to verify.

            ## Additional context

            (Screenshots, whether the sender recently changed or revoked their key, etc.)
            """),
        ]
        return components?.url
    }

    // MARK: - Building blocks

    private func makeSymbolView(
        name: String,
        color: UIColor,
        pointSize: CGFloat,
        weight: UIImage.SymbolWeight
    ) -> UIImageView {
        let configuration = UIImage.SymbolConfiguration(hierarchicalColor: color)
            .applying(UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight))
        let imageView = UIImageView(image: UIImage(systemName: name, withConfiguration: configuration))
        imageView.setContentHuggingPriority(.required, for: .horizontal)
        imageView.isAccessibilityElement = false
        return imageView
    }

    private func makeLabel(
        _ text: String,
        font: UIFont = .systemFont(ofSize: UIFont.systemFontSize),
        color: UIColor = .label
    ) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = font
        label.textColor = color
        label.numberOfLines = 0
        return label
    }

    private func makeVerticalStack(_ views: [UIView], spacing: CGFloat) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    private func makeHorizontalRow(_ views: [UIView], alignment: UIStackView.Alignment) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .horizontal
        stack.alignment = alignment
        stack.spacing = 8
        return stack
    }

    private func makeButton(
        title: String,
        identifier: String,
        handler: @escaping (UIButton) -> Void
    ) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: UIFont.smallSystemFontSize)
        button.accessibilityIdentifier = identifier
        button.addAction(
            UIAction { action in
                guard let sender = action.sender as? UIButton else { return }
                handler(sender)
            },
            for: .touchUpInside
        )
        return button
    }
}

// MARK: - Brand palette

/// RNP brand colors for the UIKit banner, mirroring `RnpBrand` in the
/// SwiftUI design system (`Sources/RnpMailUI/DesignSystem.swift`).
enum BannerBrand {
    /// Primary brand blue (#1A7BEC): header glyph, links, encryption tint.
    static let primary = UIColor(red: 0x1A / 255, green: 0x7B / 255, blue: 0xEC / 255, alpha: 1)

    /// Verified trust state (light/dark aware).
    static let verified = dynamic(light: (0x05, 0xA3, 0x77), dark: (0x2F, 0xD3, 0x9A))
    /// Unverified keys and caution states (light/dark aware).
    static let unverified = dynamic(light: (0xC2, 0x41, 0x0C), dark: (0xF5, 0xA6, 0x23))
    /// Critical states: key problems, invalid signatures (light/dark aware).
    static let critical = dynamic(light: (0xD9, 0x2D, 0x20), dark: (0xFF, 0x5A, 0x52))

    private static func dynamic(
        light: (UInt8, UInt8, UInt8),
        dark: (UInt8, UInt8, UInt8)
    ) -> UIColor {
        UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let rgb = isDark ? dark : light
            return UIColor(
                red: CGFloat(rgb.0) / 255,
                green: CGFloat(rgb.1) / 255,
                blue: CGFloat(rgb.2) / 255,
                alpha: 1
            )
        }
    }
}
#endif
