# FTPath

**English** | [Polski](README.pl.md)

Native macOS SFTP client written in Swift and SwiftUI.

## Installation

Requires macOS 14+ and Xcode.

```bash
git clone https://github.com/jynq/jyn-ftpath.git
cd jyn-ftpath
open App/*.xcodeproj
```

Choose your team in Signing & Capabilities and press Run.

## Tests

```bash
swift test
Scripts/test-in-sandbox.sh   # tests against a temporary local SSH server
```

The logic is split into Swift packages in `Sources` (domain, local and SFTP file systems, security); the app is in `App`.
