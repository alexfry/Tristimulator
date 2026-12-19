//
//  TristimulatoriOSApp.swift
//  TristimulatoriOS
//

import SwiftUI

@main
struct TristimulatoriOSApp: App {
    @State private var engine = IOSImageEngine()

    var body: some Scene {
        WindowGroup {
            IOSContentView(engine: engine)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    Task {
                        await engine.loadImage(from: url)
                    }
                }
        }
    }
}
