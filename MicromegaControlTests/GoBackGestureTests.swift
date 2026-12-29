import SwiftUI
import XCTest
@testable import MicromegaControl

/// VoiceOver's "back" (draw a Z with two fingers) leaves an archive from
/// whatever is focused in it, asked the way `MagicTapTests` does.
@MainActor
final class GoBackGestureTests: XCTestCase {
    private let vm = DeviceViewModel(device: Device(name: "Test", location: DemoAmplifier.location))

    override func setUp() async throws {
        // SwiftUI only builds its accessibility elements while something uses them.
        let library = try XCTUnwrap(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW))
        let symbol = try XCTUnwrap(dlsym(library, "_AXSSetAutomationEnabled"))
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(1)
        vm.connection = .connected
    }

    func testRadioArchive() async throws {
        try await assertGoesBack(from: "Ö1", in: RadioView(vm: vm, played: {}))
    }

    func testTVArchive() async throws {
        try await assertGoesBack(from: "3sat", in: TVView(vm: vm, played: {}))
    }

    private func assertGoesBack(from link: String, in view: some View) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        // "Previous Day" and the rows below the day. Not the day picker and the
        // disabled "Next Day": the system does not pass the action on to them.
        for index in [0, 3, 4] {
            // The last one: on TV a live row can have the same name.
            let archive = try await element(in: window) { $0.accessibilityLabel == link }
            XCTAssertTrue(archive.accessibilityActivate())
            let navigation = try await navigationController(in: window, depth: 2)
            try await Task.sleep(for: .milliseconds(700))
            let focused = elements(in: window)[index]
            let label = focused.accessibilityLabel ?? "-"
            XCTAssertTrue(escape(from: focused), "\(link): \(label)")
            try await Task.sleep(for: .milliseconds(700))
            XCTAssertEqual(navigation.viewControllers.count, 1, "\(link): \(label)")
            navigation.popToRootViewController(animated: false)
            try await Task.sleep(for: .milliseconds(300))
        }
    }

    private func element(in window: UIWindow, where matches: (NSObject) -> Bool) async throws -> NSObject {
        for _ in 0..<50 {
            if let found = elements(in: window).last(where: matches) { return found }
            try await Task.sleep(for: .milliseconds(100))
        }
        return try XCTUnwrap(nil, "element not found")
    }

    private func navigationController(in window: UIWindow, depth: Int) async throws -> UINavigationController {
        func find(_ view: UIView) -> UINavigationController? {
            if let found = view.next as? UINavigationController { return found }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        for _ in 0..<50 {
            if let found = find(window), found.viewControllers.count == depth { return found }
            try await Task.sleep(for: .milliseconds(100))
        }
        return try XCTUnwrap(nil, "no navigation of depth \(depth)")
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

    private func escape(from element: NSObject) -> Bool {
        var current: NSObject? = element
        while let object = current {
            if object.accessibilityPerformEscape() { return true }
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
