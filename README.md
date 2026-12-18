# OllaMac

A native macOS GUI for [Ollama](https://ollama.com).

## Features

- Clean conversation interface with Light and Dark appearance support
- Built-in Code mode with file explorer, tabbed syntax-highlighted editor, diff viewer, interactive terminal, and live agent tool cards
- Per-session command approval policies (`Ask`, `Safe`, `Full Auto`), workspace containment, Git status awareness, and one-click pre-edit file revert
- Built-in model search, download progress with speed & ETA, unload, and delete
- Full Ollama runtime, generation, and coding-agent controls in Settings (`⌘,`)
- Multimodal support for photos, videos, PDFs, code, and text files with Quick Look previews
- Real-time Markdown, syntax-highlighted code blocks, collapsible thinking blocks, and LaTeX math rendering
- Toggleable Web Access, message replies, text selection quoting, inline rename, pinned chats, full-text search (`⌘F`), and visual Markdown/HTML export (`⇧⌘E`)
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
