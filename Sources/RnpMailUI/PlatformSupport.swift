//
//  PlatformSupport.swift
//  RnpMailUI
//
//  Cross-platform helpers for the AppKit/UIKit differences in the SwiftUI
//  views: the native image type, semantic system colors and the pasteboard.
//

import SwiftUI
#if canImport(AppKit)
import AppKit
public typealias RnpPlatformImage = NSImage
#elseif canImport(UIKit)
import UIKit
public typealias RnpPlatformImage = UIImage
#endif

public extension Image {
    /// Creates a SwiftUI image from `RnpPlatformImage` (`NSImage` on macOS,
    /// `UIImage` on iOS).
    init(rnpImage: RnpPlatformImage) {
        #if canImport(AppKit)
        self.init(nsImage: rnpImage)
        #else
        self.init(uiImage: rnpImage)
        #endif
    }
}

/// Semantic colors matching the platform's system palette.
public enum RnpSurface {
    /// Separator lines and borders.
    public static var separator: Color {
        #if canImport(AppKit)
        Color(nsColor: .separatorColor)
        #else
        Color(uiColor: .separator)
        #endif
    }

    /// Background behind text and code panels.
    public static var textBackground: Color {
        #if canImport(AppKit)
        Color(nsColor: .textBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }

    /// Background behind text fields and search controls.
    public static var controlBackground: Color {
        #if canImport(AppKit)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(uiColor: .secondarySystemBackground)
        #endif
    }

    /// Tertiary label color, used for dimmed decorative glyphs.
    public static var tertiaryLabel: Color {
        #if canImport(AppKit)
        Color(nsColor: .tertiaryLabelColor)
        #else
        Color(uiColor: .tertiaryLabel)
        #endif
    }

    /// Quaternary label color, used for the dimmest decorative glyphs.
    public static var quaternaryLabel: Color {
        #if canImport(AppKit)
        Color(nsColor: .quaternaryLabelColor)
        #else
        Color(uiColor: .quaternaryLabel)
        #endif
    }
}

/// Clipboard helper shared by the SwiftUI views.
public enum RnpClipboard {
    /// Replaces the general pasteboard contents with `text`.
    public static func copy(_ text: String) {
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

public extension View {
    /// Radio-group picker style on macOS; inline list on iOS, where
    /// `RadioGroupPickerStyle` is unavailable.
    @ViewBuilder
    func rnpRadioGroupPickerStyle() -> some View {
        #if canImport(AppKit)
        pickerStyle(.radioGroup)
        #else
        pickerStyle(.inline)
        #endif
    }
}
