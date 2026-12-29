import AVFoundation
import ApplicationServices
import CoreGraphics
import Foundation

/// The grant to read and control other apps. macOS 27.3 took it out of
/// Accessibility into System & App Protection Override, where it can be
/// given for every app or for chosen ones.
enum ControlGrant {
    static var name: String {
        if #available(macOS 27.3, *) { "system override" } else { "accessibility" }
    }

    /// Whether the app may control every app, which typing at the cursor
    /// needs. `prompt` asks macOS for the grant when it is missing.
    static func coversEveryApp(prompt: Bool = false) -> Bool {
        var options: [String: Any] = ["AXTrustedCheckOptionPrompt": prompt]
        if #available(macOS 27.3, *) {
            // The values of kAXTrustedCheckOptionTargetBundleIdentifier and
            // kAXTrustedCheckTargetAllApplications, read from macOS 27.3.1;
            // SDKs before 27.3 do not declare them.
            options["AXTrustedCheckOptionTargetBundleIdentifier"] = "*"
        }
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }
}

/// A grant the app cannot dictate without. Each is switched in System
/// Settings, so the app can only notice it has gone and point there.
enum MissingPermission: CaseIterable {
    case microphone, accessibility

    var name: String {
        switch self {
        case .microphone: "microphone"
        case .accessibility: ControlGrant.name
        }
    }

    /// What stops working without it.
    var consequence: String {
        switch self {
        case .microphone: "type me it can't record"
        case .accessibility: "type me it can't see the \(Shortcuts.fnKeyName) key or type where your cursor is"
        }
    }

    var settingsURL: URL {
        switch self {
        case .microphone: SecureInput.microphoneSettingsURL
        case .accessibility: SecureInput.accessibilitySettingsURL
        }
    }

    @MainActor var granted: Bool {
        switch self {
        case .microphone: MissingPermission.microphoneGranted
        case .accessibility: ControlGrant.coversEveryApp()
        }
    }

    /// The microphone grant as last read. Each read is a TCC request, so it
    /// is read at launch, when the app comes to the front and at each
    /// dictation, not on the 1 s tick that reads the others.
    @MainActor private static var microphoneGranted = readMicrophone()

    private static func readMicrophone() -> Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    @MainActor static func refreshMicrophone() {
        microphoneGranted = readMicrophone()
    }

    /// Whether this build asks for it: the store build posts no keys, so it
    /// never asks for Accessibility.
    var needed: Bool { self != .accessibility || Sandbox.postsKeys }

    /// The first permission that has been taken away, or nil when all hold.
    @MainActor static var first: MissingPermission? { allCases.first { $0.needed && !$0.granted } }
}
