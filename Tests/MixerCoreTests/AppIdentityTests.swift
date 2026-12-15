import Foundation
import Testing
@testable import MixerCore

struct AppIdentityTests {
    @Test func helperProcessesBelongToTheirApp() {
        let identity = AppIdentityResolver.resolve(
            path: "/Applications/Safari.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper",
            responsiblePath: nil
        )
        #expect(identity.bundlePath == "/Applications/Safari.app")
    }

    @Test func servicesBelongToTheAppThatLaunchedThem() {
        let service = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU"
        let identity = AppIdentityResolver.resolve(path: service, responsiblePath: "/Applications/Safari.app/Contents/MacOS/Safari")
        #expect(identity.bundlePath == "/Applications/Safari.app")

        let tool = AppIdentityResolver.resolve(path: "/opt/homebrew/bin/sox", responsiblePath: "/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal")
        #expect(tool == AppIdentity(key: "process:sox", name: "sox", bundlePath: nil))

        let orphan = AppIdentityResolver.resolve(path: service, responsiblePath: nil)
        #expect(orphan.key == "process:com.apple.WebKit.GPU")
    }

    @Test func appWithoutABundleIdentifierIsKeyedByPath() {
        let identity = AppIdentityResolver.resolve(path: "/Nowhere/Foo.app/Contents/MacOS/Foo", responsiblePath: nil)
        #expect(identity == AppIdentity(key: "app:/Nowhere/Foo.app", name: "Foo", bundlePath: "/Nowhere/Foo.app"))
    }

    @Test func callDaemonIsFaceTime() {
        #expect(AppIdentityResolver.resolve(path: "/usr/libexec/avconferenced", responsiblePath: nil) == AppIdentityResolver.faceTime)
    }
}
