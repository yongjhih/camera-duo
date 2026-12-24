# Camera Duo Devcontainer

This devcontainer provides a ready-to-use Linux development environment for:

- **Swift 5.10 (`CameraDuoCore`)**: Build and run unit tests with LLVM coverage (`swift test --enable-code-coverage`).
- **Node.js 22**: Generate GitHub Pages coverage reports via `covpages` and verify MCP Pages via `ai-proxy doctor`.
- **VS Code Integration**: Pre-installed `sswg.swift-lang` and `ryanluker.vscode-coverage-gutters`.

## Quick Commands Inside the Container

```bash
# 1. Run Swift unit tests
swift test

# 2. Export LCOV coverage and rebuild docs/covpages
./scripts/coverage.sh

# 3. Preview docs/ (landing page, covpages, mcp.html)
npx serve docs -l 8080

# 4. Verify MCP Pages compliance
npx ai-proxy doctor --dir docs
```

> **Note on iOS / SwiftUI builds**: Compiling `CameraDuo.xcodeproj` and signing `.ipa` packages for iPhone 15 Pro requires macOS + Xcode 15.3+ (or Xcode 16+ for Route A iOS 18 APIs). All core stereo optics, MV-HEVC metadata, storage budgeting, and session state logic in `CameraDuoCore` builds and tests natively in this Linux devcontainer.
