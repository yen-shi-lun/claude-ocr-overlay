# 貢獻指南 Contributing Guide

感謝您願意貢獻！本專案歡迎各種形式的協助。

## 💬 補充翻譯（最常見）

如果發現某段英文沒有翻譯到，或翻譯有誤：

### 方式一：在本地修改後 PR
1. Fork 本專案
2. 編輯 `dictionary/translations-web-ui.txt` 加入新翻譯
3. 執行 `node dictionary/update-dict.js` 重新產生 `ocr-overlay/translations.json`
4. 提交 PR

### 方式二：開 Issue
直接在 GitHub Issues 貼上：
- 英文原句（可附 OCR 截圖）
- 您建議的繁體中文翻譯

## 🐛 回報問題

請開 Issue 並附上：
- 作業系統版本
- PowerShell 版本（`$PSVersionTable.PSVersion`）
- Claude 桌面版本
- 截圖（顯示問題）
- 錯誤訊息（如有）

## 🔧 改進腳本

歡迎改善 `ocr-overlay/claude-ocr-overlay.ps1` 的：
- 翻譯查找邏輯
- OCR 圖示誤判處理
- UI 控制面板
- 效能優化

## 📐 程式碼規範

- PowerShell 腳本必須以 **UTF-8 with BOM** 儲存（避免 5.1 編碼問題）
- 不在原始碼中直接寫死路徑（使用 `$PSScriptRoot` 或動態查詢）
- 翻譯不分大小寫（透過 `OrdinalIgnoreCase` 處理）
- 字典中較長的片語優先（OCR 採最長匹配）

## 🚫 請勿提交

- `ocr-overlay/user-overrides.json`（個人偏好）
- `.archive/`（自動產生的封存）
- 與 Claude 應用程式相關的二進位檔案
- 任何個人資料、API key、認證資訊

## 📜 授權

提交即代表您同意以 MIT 授權釋出您的貢獻。
