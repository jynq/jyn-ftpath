# FTPath

[English](README.md) | **Polski**

Natywny klient SFTP dla macOS napisany w Swift i SwiftUI.

## Instalacja

Wymaga macOS 14+ i Xcode.

```bash
git clone https://github.com/jynq/jyn-ftpath.git
cd jyn-ftpath
open App/*.xcodeproj
```

Wybierz swój zespół w Signing & Capabilities i naciśnij Run.

## Testy

```bash
swift test
Scripts/test-in-sandbox.sh   # testy na tymczasowym lokalnym serwerze SSH
```

Logika jest podzielona na pakiety Swift w `Sources` (domena, lokalny i SFTP system plików, bezpieczeństwo); aplikacja jest w `App`.
