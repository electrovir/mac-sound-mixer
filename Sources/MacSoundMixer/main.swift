import Foundation
import MixerCore

if CommandLine.arguments.contains(EngineProcess.argument) {
    EngineProcess.runChild()
}
if let index = CommandLine.arguments.firstIndex(of: "--self-test") {
    exit(SelfTest.run(Array(CommandLine.arguments[(index + 1)...])))
}
MixerApp.main()
