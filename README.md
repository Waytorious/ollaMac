# OllaMac

A native macOS (Monterey 12 – Sequoia 15) GUI wrapper for [Ollama](https://ollama.com), focused on speed and everyday simplicity.

## Goals & Principles

- **Effortless Chat Experience:** Start chatting with local models immediately—no cockpit of overwhelming sliders or JSON configuration.
- **Native macOS Stack:** Built with Swift, SwiftUI, AppKit, C11, and C++20 for fast startup, low memory overhead, and smooth streaming.
- **Universal Binary:** Native `arm64` (Apple Silicon) and `x86_64` (Intel) support targeting macOS `12.0+`.
- **Light & Dark Themes:** Strict adherence to Apple Human Interface Guidelines across macOS 12–15.
- **Strict Lifecycle Ownership:** Launches Ollama on app start and cleanly terminates all Ollama processes on quit.

## Prerequisites

- macOS 12.0 (Monterey) or newer
- Xcode Command Line Tools (`xcode-select --install`) or Xcode
- [Ollama](https://ollama.com) installed locally

## Build Commands

```bash
make build      # Compile debug build via SwiftPM
make test       # Run unit tests
make app        # Build native single-arch .app bundle in dist/OllaMac.app
make universal  # Build arm64 + x86_64 Universal .app bundle and verify macOS 12.0+ slices
make dmg        # Build Universal .app and package dist/OllaMac.dmg
make clean      # Remove build and dist outputs
```

## Versioning

OllaMac uses an `X.X` version format: the first number tracks major feature releases, and the second number tracks minor updates and bug fixes.
