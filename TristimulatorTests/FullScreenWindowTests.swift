//
//  FullScreenWindowTests.swift
//  TristimulatorTests
//
//  A window entering or leaving full screen must only change its own document.
//

import Testing
import AppKit
import SwiftUI
@testable import Tristimulator

@Suite("Full screen is per window", .serialized)
@MainActor
struct FullScreenWindowTests {

    private func makeWindow(for document: ImageDocument) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .resizable, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: DocumentContentView(document: document, fileURL: nil))
        window.orderBack(nil)
        return window
    }

    /// Posts `name` for `window` until `condition` holds. The view learns its host
    /// window asynchronously, so the first post can arrive too early.
    private func post(_ name: Notification.Name, for window: NSWindow,
                      until condition: () -> Bool) async throws {
        for _ in 0..<100 {
            NotificationCenter.default.post(name: name, object: window)
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("\(name.rawValue) never reached the window's own document")
    }

    @Test func notificationsOnlyAffectTheirOwnWindow() async throws {
        let first = ImageDocument(), second = ImageDocument()
        let firstWindow = makeWindow(for: first), secondWindow = makeWindow(for: second)
        defer {
            firstWindow.close()
            secondWindow.close()
        }
        let entered = NSWindow.didEnterFullScreenNotification
        let exited = NSWindow.didExitFullScreenNotification

        try await post(entered, for: firstWindow) { first.isFullScreen }
        #expect(!second.isFullScreen)

        // Both views are now known to be listening.
        try await post(entered, for: secondWindow) { second.isFullScreen }
        try await post(exited, for: firstWindow) { !first.isFullScreen }
        #expect(second.isFullScreen)

        try await post(exited, for: secondWindow) { !second.isFullScreen }
        try await post(entered, for: firstWindow) { first.isFullScreen }
        #expect(!second.isFullScreen)
        #expect(secondWindow.backgroundColor != .black)

        try await post(exited, for: firstWindow) { !first.isFullScreen }
    }
}
