# OllaMac

A native macOS GUI for [Ollama](https://ollama.com).

## Features

- Simple chat interface for local Ollama models
- Native macOS design with Light and Dark themes
- Universal Binary for Apple Silicon and Intel Macs
- Automatic Ollama startup on launch and clean shutdown on quit

## Requirements

- macOS 11.0 or later
- [Ollama](https://ollama.com) installed locally
- Xcode Command Line Tools (`xcode-select --install`) or Xcode to build from source

## Build

```bash
make build      # Compile debug build
make test       # Run test suite
make app        # Build native .app bundle in dist/OllaMac.app
make universal  # Build Universal .app bundle (arm64 + x86_64)
make dmg        # Build Universal .app and package dist/OllaMac.dmg
make clean      # Remove build outputs
```
