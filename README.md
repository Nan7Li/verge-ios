# Verge for iOS

[zzzgydi/verge](https://github.com/zzzgydi/verge) 的非官方 iOS 版本，用 SwiftUI 重寫。
目前是遙控版：連接電腦或路由器上的 Mihomo 控制器，iPhone 自己不走代理。

- 需要 iOS 17 或更新版本，安裝檔沒有簽名，要用簽名工具簽名後安裝。
- 編譯：`xcodegen generate` 後用 Xcode 打開；每次推送也會在 GitHub Actions 編譯。
- 測試：`bash tools/live-test.sh`（macOS，會下載 Mihomo 並在本機回環地址啟動）。
- 翻譯：改 `tools/texts.tsv`，再執行 `node tools/translate.mjs`。

授權為 GPL-3.0-or-later。介面設計、配色和圖示來自 zzzgydi/verge（GPL-3.0-or-later）。
