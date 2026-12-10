import AppKit
import COllamaProc

atexit {
    _ = ollamac_proc_terminate_all_ollama(2000, 0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    app.run()
}
