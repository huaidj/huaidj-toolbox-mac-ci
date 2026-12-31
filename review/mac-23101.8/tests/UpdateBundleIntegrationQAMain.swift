import Foundation

@main
struct UpdateBundleIntegrationQAMain {
    static func main() {
        print("=== macOS update gate real-bundle integration QA ===")
        do {
            try runBundleIntegrationTests()
        } catch {
            print("UNCAUGHT_ERROR: \(error)")
            print("SUMMARY: checks=\(qaPassed + qaFailed.count) passed=\(qaPassed) failed=\(qaFailed.count)")
            exit(2)
        }
        print("SUMMARY: checks=\(qaPassed + qaFailed.count) passed=\(qaPassed) failed=\(qaFailed.count)")
        exit(qaFailed.isEmpty ? 0 : 1)
    }
}
