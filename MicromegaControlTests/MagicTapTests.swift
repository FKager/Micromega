import SwiftUI
import XCTest
@testable import MicromegaControl

/// Magic Tap (VoiceOver, double tap with two fingers) plays and pauses. VoiceOver
/// does not run in the simulator, so this asks the elements the way it does:
/// the focused one first, then what contains it.
@MainActor
final class MagicTapTests: XCTestCase {
    private var vm: DeviceViewModel!

    override func setUp() async throws {
        // SwiftUI only builds its accessibility elements while something uses them.
        let library = try XCTUnwrap(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW))
        let symbol = try XCTUnwrap(dlsym(library, "_AXSSetAutomationEnabled"))
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(1)

        vm = DeviceViewModel(device: Device(name: "Test", location: DemoAmplifier.location))
        vm.connection = .connected
        vm.track = TrackInfo(title: "Song", uri: "http://example.invalid/a.mp3")
    }

    /// The player and the tab bar.
    func testControlScreen() async throws {
        try await assertMagicTapEverywhere(DeviceControlView(vm: vm, onDisconnect: {}))
    }

    /// A sheet, so outside the control screen.
    func testSettings() async throws {
        try await assertMagicTapEverywhere(SettingsView(vm: vm, onDisconnect: {}))
    }

    func testNothingToPlay() {
        vm.track = TrackInfo()
        vm.magicTap()
        XCTAssertEqual(vm.transport, .stopped)
    }

    private func assertMagicTapEverywhere(_ view: some View) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        var elements: [NSObject] = []
        for _ in 0..<50 where elements.count < 10 {
            try await Task.sleep(for: .milliseconds(100))
            elements = self.elements(in: window)
        }
        XCTAssertGreaterThanOrEqual(elements.count, 10)
        for element in elements {
            let label = element.accessibilityLabel ?? "-"
            vm.transport = .playing
            XCTAssertTrue(magicTap(on: element), label)
            XCTAssertEqual(vm.transport, .paused, label)
            XCTAssertTrue(magicTap(on: element), label)
            XCTAssertEqual(vm.transport, .playing, label)
        }
    }

    private func elements(in object: NSObject) -> [NSObject] {
        if object.isAccessibilityElement { return [object] }
        var children = object.accessibilityElements as? [NSObject] ?? []
        let count = object.accessibilityElementCount()
        if children.isEmpty, count != NSNotFound, count > 0 {
            children = (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
        }
        if children.isEmpty, let view = object as? UIView { children = view.subviews }
        return children.flatMap { elements(in: $0) }
    }

    private func magicTap(on element: NSObject) -> Bool {
        var current: NSObject? = element
        while let object = current {
            if object.accessibilityPerformMagicTap() { return true }
            if let responder = object as? UIResponder {
                current = responder.next
            } else if object.responds(to: NSSelectorFromString("accessibilityContainer")) {
                current = object.value(forKey: "accessibilityContainer") as? NSObject
            } else {
                current = nil
            }
        }
        return false
    }
}
