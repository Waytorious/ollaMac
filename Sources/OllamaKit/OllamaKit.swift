import Foundation
import COllamaProc
import COllamaStore
import CoreStream

/// Snapshot of runtime diagnostics across the C, C++, and SQLite subsystems.
public struct OllamaKitDiagnostics: Equatable, Sendable {
    public let procABIVersion: Int
    public let sqliteVersion: String
    public let coreStreamABIVersion: Int
    public let cppStandard: UInt

    public init(
        procABIVersion: Int,
        sqliteVersion: String,
        coreStreamABIVersion: Int,
        cppStandard: UInt
    ) {
        self.procABIVersion = procABIVersion
        self.sqliteVersion = sqliteVersion
        self.coreStreamABIVersion = coreStreamABIVersion
        self.cppStandard = cppStandard
    }

    public static func current() -> OllamaKitDiagnostics {
        let sqliteVer = String(cString: ollamac_store_sqlite_version())
        return OllamaKitDiagnostics(
            procABIVersion: Int(ollamac_proc_abi_version()),
            sqliteVersion: sqliteVer,
            coreStreamABIVersion: Int(ollamac_core_stream_abi_version()),
            cppStandard: UInt(ollamac_core_stream_cpp_standard())
        )
    }
}
