//
//  OnboardingViewTests.swift
//  swift-rnp
//
//  Render tests for the onboarding UI. These run without a host app so they
//  work in CI unsigned builds.
//

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
import SwiftUI
import XCTest
@testable import RnpMailUI
import MailSecurityEngine

final class OnboardingViewTests: CIBaseTestCase {
    #if canImport(AppKit)
    private func assertViewRenders<Content: View>(_ view: Content) {
        let host = NSHostingController(rootView: view)
        host.loadView()
        XCTAssertNotNil(host.view)
        XCTAssertTrue(host.view is NSView)
    }
    #else
    private func assertViewRenders<Content: View>(_ view: Content) {
        let host = UIHostingController(rootView: view)
        host.loadViewIfNeeded()
        XCTAssertNotNil(host.view)
        XCTAssertTrue(host.view is UIView)
    }
    #endif

    func testOnboardingViewRenders() throws {
        let view = OnboardingView(
            isPresented: .constant(true),
            onGenerate: { _, _, _, _, _ in
                .success(OnboardingGenerationResult(
                    userID: "Test <test@example.com>",
                    fingerprint: "ABCD1234",
                    revocationCertificateURL: URL(fileURLWithPath: "/tmp/rev.asc")
                ))
            },
            onImport: { _ in .success([]) }
        )

        assertViewRenders(view)
    }

    func testGenerateKeyFormRenders() {
        let view = GenerateKeyForm(
            viewModel: OnboardingViewModel(),
            onGenerate: {},
            onBack: {}
        )

        assertViewRenders(view)
    }

    func testOnboardingViewModelAdvancesToGenerateForm() {
        let model = OnboardingViewModel()
        XCTAssertEqual(model.currentStep, .welcome)
        model.continueFromWelcome()
        XCTAssertEqual(model.currentStep, .createOrImport)
        model.chooseCreate()
        XCTAssertEqual(model.currentStep, .generateForm)
        XCTAssertEqual(model.algorithm, .ed25519)
        XCTAssertTrue(model.useTouchID)
    }
}
