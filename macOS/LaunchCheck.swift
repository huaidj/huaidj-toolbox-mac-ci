import Foundation
import AppKit
import CoreGraphics

let target=URL(fileURLWithPath:CommandLine.arguments[1]).standardizedFileURL.resolvingSymlinksInPath()
let identifier="com.huaidj.toolbox.offline"
func apps() -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier:identifier)
       .filter { $0.bundleURL?.standardizedFileURL.resolvingSymlinksInPath()==target && !$0.isTerminated }
}
func waitForLaunchServicesEvent() { RunLoop.current.run(until: Date(timeIntervalSinceNow:0.25)) }
func check() -> Int32 {
    for _ in 0..<65 {
        waitForLaunchServicesEvent()
        let mine=apps()
        if mine.count==1,let app=mine.first,app.isFinishedLaunching {
            let windows=(CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? [])
            var sizes=[String]()
            for v in windows where (v[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == app.processIdentifier {
                guard let bounds=v[kCGWindowBounds as String] as? [String:Any],
                      let width=bounds["Width"] as? NSNumber,let height=bounds["Height"] as? NSNumber,
                      width.intValue>=640,height.intValue>=400 else {continue}
                sizes.append("\(width.intValue)x\(height.intValue)")
            }
            if sizes.count==1 {
                print("main window verified",app.processIdentifier,sizes)
                return app.processIdentifier
            }
        }
    }
    print("no verified main window. matching processes",apps().count)
    exit(1)
}
func launch() throws {
    let p=Process();p.executableURL=URL(fileURLWithPath:"/usr/bin/open");p.arguments=[target.path]
    try p.run();p.waitUntilExit();precondition(p.terminationStatus==0)
}
precondition(NSRunningApplication.runningApplications(withBundleIdentifier:identifier).isEmpty, "Use a clean QA session")
try launch()
let first=check()
try launch()
for _ in 0..<8 {waitForLaunchServicesEvent()}
let second=check()
precondition(first==second)
if let app=apps().first { _=app.terminate() }
for _ in 0..<24 {if apps().isEmpty{break};waitForLaunchServicesEvent()}
precondition(apps().isEmpty)
print("GUI PASS: Finder launch, one main window, same PID after second open, clean exit")
