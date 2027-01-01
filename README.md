# Verge for iOS

[zzzgydi/verge](https://github.com/zzzgydi/verge) 的非官方 iOS 版本，用 SwiftUI 重寫。Concord 內核直接在 iPhone 上運行，不需要電腦。

- 需要 iOS 17 或更新版本。安裝檔沒有簽名，簽名憑證必須有 Network Extension（Packet Tunnel）權限，並且要保留 `PlugIns`。
- `Sources/App` 是介面，`Sources/Core` 是資料和內核通訊，`Resources/Engine` 處理訂閱、覆寫和腳本，`Tunnel` 是 VPN 擴充功能，用官方的 iOS 函式庫運行 Concord，也負責故障轉移和網絡場景。
- 編譯：`bash tools/concord.sh ios`（需要 Rust 和 Xcode），再 `xcodegen generate`。每次推送也會在 GitHub Actions 編譯。
- 測試：`node --test tools/engine-test.mjs`；其餘在 macOS 執行，不建立 VPN：`host-test.sh` 是擴充功能與內核的協定、抓包和自動切換，`live-test.sh` 是 App 與內核的通訊，`pages-test.sh` 在模擬器打開每一頁。`bench.sh` 量度經過真隧道的記憶體和速度，只適合雲端的機器。
- 翻譯：改 `tools/texts.tsv`，再執行 `node tools/translate.mjs`。

授權為 GPL-3.0-or-later。介面設計、配色和圖示來自 zzzgydi/verge（GPL-3.0-or-later），內核是 [Concord](https://github.com/concord-net/concord)（GPL-3.0），擴充功能的部分做法參考 [FlClash](https://github.com/concord-net/FlClash)（GPL-3.0），地理資料來自 MetaCubeX/meta-rules-dat，YAML 由 js-yaml（MIT）處理。
