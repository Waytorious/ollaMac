import Testing
@testable import OllamaKit

@Test func diagnosticsBridge() {
    let diagnostics = OllamaKitDiagnostics.current()
    #expect(diagnostics.procABIVersion == 1)
    #expect(diagnostics.coreStreamABIVersion == 1)
    #expect(diagnostics.cppStandard >= 202002)
    #expect(!diagnostics.sqliteVersion.isEmpty)
    #expect(diagnostics.sqliteVersion.hasPrefix("3."))
}
