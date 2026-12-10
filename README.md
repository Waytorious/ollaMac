# OllaMac

A native macOS GUI for [Ollama](https://ollama.com).

## Features

- Clean conversation interface with Light and Dark appearance support
- Built-in model search, download progress with speed & ETA, unload, and delete
- Full Ollama runtime and generation controls in Settings (`⌘,`)
- Multimodal support for photos, videos, PDFs, code, and text files with Quick Look previews
- Rich Markdown, syntax-highlighted code blocks, and LaTeX math rendering
- Message replies, text selection quoting, full-text search (`⌘F`), and Markdown export (`⇧⌘E`)
- Automatic local Ollama startup on launch and clean teardown on quit
- Universal Binary for Apple Silicon and Intel Macs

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
