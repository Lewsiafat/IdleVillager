<p align="center"><a href="README.md">English</a> | 繁體中文</p>

# IdleVillager

<p align="center"><strong>Agent 在等你，而你在別的視窗。</strong><br>
IdleVillager 是 <a href="https://herdr.dev">Herdr</a> 的 plugin，把 Herdr 裡每個 AI Agent 的狀態放上 macOS 選單列，切到哪個 App 都看得到。</p>

<p align="center"><img src="docs/images/hero.gif" alt="在別的視窗工作時，從選單列看到有 Agent 在等核准，點開清單再點一下就跳回 Herdr 對應的 pane" width="800"></p>

我用 Herdr 同時跑好幾個 Agent。交代完工作，我就切去別的視窗忙其他事。

問題是 Herdr 一被別的視窗蓋住，裡面發生什麼事我就看不到了。等我想起來切回去，才發現有個 Agent 早就停下來等我核准，不知道等多久了。其他幾個做完了，也沒人理。

玩過《世紀帝國》的人應該很熟這個場面：村民砍完樹就站在原地發呆，你忙著打仗根本沒發現。還好畫面角落有一顆閒置村民按鈕，告訴你有幾個村民沒事做，按下去鏡頭就跳到他身上。

IdleVillager 把這顆按鈕搬到 macOS 選單列。選單列不管你切到哪個 App 都在，所以 Agent 的狀況隨時瞄得到。

## 用起來是這樣

**先看數量。** 選單列上是幾個小圖示配數字：幾個在工作、幾個在等你、幾個閒著。有 Agent 開始等你核准的時候，選單列會亮大約三秒，沒有音效，也不跳通知。

**再看是誰。** 點開來是一份清單，照 Workspace、Tab、Pane 分好，要你處理的排在前面。每個 Agent 是一個小村民：工作中的在敲榔頭，等你的舉著手，閒著的躺平睡覺。

**點一下回去。** 點清單裡任何一列，就會切回 Herdr 並跳到那個 pane，不用自己一個個 tab 翻。

<p align="center"><img src="docs/images/popover.png" alt="IdleVillager 的清單：三個 Workspace 裡有等待核准、工作中、完成與閒置的 Agent" width="460"></p>

https://github.com/user-attachments/assets/998ebc78-3a11-4942-b151-3117eeec1519

## 幾件我比較堅持的事

- 狀態分六種：Working、Needs Approval、Done、Idle、Error、Unknown。做完（Done）和閒置（Idle）分開算。
- 判斷不出來就寫 Unknown。Agent 很久沒輸出不代表它閒著，這種事我不想用猜的。
- Herdr 斷線就顯示斷線，不會顯示 0 個 Agent 讓你以為大家都收工了。
- 全部在你的電腦上跑，沒有帳號，沒有雲端。只讀 session 的狀態，不讀對話內容。
- 每個狀態都同時有圖示和數字，不用靠顏色分辨。
- 介面有英文和繁體中文（沒有簡體中文），預設是英文。要換的話打開設定視窗，在「Appearance」區段的「Language」選「繁體中文」，馬上生效。

## 安裝

IdleVillager 是一個 Herdr plugin。安裝時會在你的電腦上從原始碼建置 App，所以不用處理 macOS 擋未簽章 App 的問題。

你需要：

- macOS 14 以上。
- Herdr 0.9.5 以上，並且正在使用 Herdr TUI。
- Xcode Command Line Tools（提供 Swift 6 編譯器）。還沒裝的話，執行 `xcode-select --install`。

安裝：

```sh
herdr plugin install Lewsiafat/IdleVillager
```

Herdr 會先給你看 plugin 的內容並請你確認，接著建置 App，大約一到兩分鐘。建置完 IdleVillager 會自己打開，之後每次 Herdr server 啟動也會跟著打開。關掉之後想再開，執行：

```sh
herdr plugin action invoke launch --plugin idlevillager
```

更新與移除：

```sh
herdr plugin update idlevillager
herdr plugin uninstall idlevillager
```

更新會重新建置，完成後自動關掉舊版、打開新版；就算你更新前已經把 App 關了，更新完也會再打開。

移除之前，如果你有啟用 Claude Code statusline 額度來源，請先打開「設定… → 用量」按「還原 Claude statusline」，讓 `~/.claude/settings.json` 放回原本的 `statusLine` 設定（原本沒有設定時會將 `statusLine` 移除）。若已經先移除了 App，可以從 `~/Library/Application Support/IdleVillager/` 內的備份檔手動還原 `~/.claude/settings.json`，再刪除該目錄。

移除 plugin 不會關掉正在執行的 App，請從選單列清單底部的「結束 IdleVillager」關閉（英文介面是 Quit IdleVillager）。Herdr 移除 plugin 時會留下安裝檔案，位置在 `~/.config/herdr/plugins/github-installations/`。

裝好後在選單列找不到圖示，通常是位置不夠：有瀏海的 MacBook 會把放不下的選單列圖示藏起來，而且不會告訴你。按住 ⌘ 把不常用的圖示拖出選單列，騰出位置。

## 用量面板

清單旁邊會多一塊用量面板，顯示你的 AI 額度用了多少。它跟清單一起打開、一起關閉，而且會開在清單比較有空間的那一側，不會擠到 Agent 清單。

額度是跟著帳號走的，不屬於單一 Session，所以面板是依來源和模型群組各列一行：

- **Claude Code**：今日 token 來自 Claude Code 的本機 Session 紀錄。5 小時和週已用百分比需要多一個步驟：IdleVillager 會在第一次啟動時，或在「設定… → 用量」問你一次，可不可以在 Claude Code 的 statusline 前面加一個小小的包裝腳本。這個腳本只存額度百分比和重置時間，然後照原樣執行你原本的 statusline 指令。隨時可以按「還原 Claude statusline」改回來。這兩個數字只有 Pro、Max、Ultra 方案才有，而且要等某個 Claude Code Session 收到回應之後才會出現。
- **agy（Antigravity CLI）**：透過 `agy usage --json` 讀取 Gemini 與 Claude / GPT 兩組的 5 小時和週額度。
- **Codex**：今日 token 和額度都來自 Codex 的本機 Session 紀錄。依方案不同，額度會是 5 小時、週或 30 天。

每個額度是一條 20 格的進度條，一格 5%，顏色從綠色漸漸變成黃色（65%）再變成紅色（85% 以上），旁邊同時寫出百分比。用了 0% 的額度不顯示；某個來源的額度全部都是 0% 時，整列都不顯示。拿不到數字的時候，會寫 Unknown 並附上原因，不會顯示 0%。

IdleVillager 只讀 token 數、百分比和重置時間，不讀你的對話、Prompt、API Key 或登入憑證。它到底讀了哪些檔案和欄位，寫在 [`docs/10-usage-privacy.md`](docs/10-usage-privacy.md)。

## 設定

打開選單列的清單，按底部的「設定…」，或是在清單開著的時候按 ⌘ 加逗號。改了馬上生效，下次開 App 也會記得。

介面預設是英文，那顆按鈕會寫 Settings…。下面的選項名稱用的是繁體中文介面的寫法；想換成中文，在「Appearance」區段的「Language」選「繁體中文」。

<p align="center"><img src="docs/images/settings.zh-TW.png" alt="IdleVillager 的設定視窗：最上面是選單列預覽，下面分成選單列、清單與提醒、外觀三組選項" width="420"></p>

設定分成「一般」、「用量」、「外觀」三個分頁。「一般」最上面的「選單列預覽」會用示範資料，照你現在的設定畫出選單列的樣子。

**選單列**

- **選單列模式**：預設是「數量模式」，每種狀態一個圖示配一個數字。「少量角色模式」會改成每個 Agent 畫一個小村民，不過只在 Agent 不超過三個的時候；四個以上就回到數量模式，免得選單列被塞滿。
- **固定顯示數量為 0 的類別**：預設關閉，沒有 Agent 的狀態不會出現在選單列。打開之後，Working、Needs Approval、Idle 三種就算是 0 也會一直顯示。
- **顯示完成小計數**：預設關閉。這時做完的 Agent 只會在選單列尾端用一個小圓點提示，Error 和 Unknown 也共用這個圓點。打開之後 Done 會有自己的數字。

**清單與提醒**

- **排序規則**：預設是「依優先度」，最需要你的排最上面，順序是 Needs Approval、Error、Done、Working、Idle、Unknown。「依 Workspace 名稱」讓 Workspace 和 Tab 照名稱排，同一個 Tab 裡的 Agent 還是照優先度。「固定順序」則是不管狀態怎麼變，每一列都留在原位。
- **播放角色動畫**：預設開啟。關掉之後小村民只擺固定的姿勢，不會動，和 macOS 開了「減少動態效果」時一樣。
- **低干擾提醒**：預設開啟。就是多一個 Agent 開始等你核准時，選單列亮起來的那三秒。關掉之後選單列就不會亮。

**用量**

- **顯示用量**：預設開啟。關掉之後完全不顯示用量面板。
- **在選單列顯示用量摘要**：預設關閉。打開之後，會在 Agent 數量旁邊顯示最急的那一個 5 小時已用百分比。
- **資料來源**：Claude Code、agy、Codex 可以各自開關。
- **更新間隔**：1 到 15 分鐘，預設 5 分鐘。
- **Claude Code statusline**：啟用或還原[用量面板](#用量面板)提到的包裝腳本。

**外觀**

- **語言**：English（預設）或繁體中文。
- **清單使用半透明背景**：預設關閉。打開之後，清單會透出模糊的桌面和後方視窗。如果 macOS 的系統設定開了「降低透明度」，清單會維持不透明。

## 最近更新

[v0.4.0](https://github.com/Lewsiafat/IdleVillager/releases/tag/v0.4.0)（2026-12-11）新增[用量面板](#用量面板)，在清單旁邊顯示 Claude Code、agy、Codex 的 5 小時、週或 30 天額度與今日 token，設定也改成三個分頁。[v0.3.4](https://github.com/Lewsiafat/IdleVillager/releases/tag/v0.3.4)（2026-11-20）重寫了這份 README，切換介面語言時也會保留清單的 Tab 收合狀態。前一版 [v0.3.3](https://github.com/Lewsiafat/IdleVillager/releases/tag/v0.3.3)（2026-11-14）修掉一個當機問題：清單打開過之後，只要有 Agent 的狀態改變，App 可能整個當掉並從選單列消失。v0.3.2 特別容易遇到，還在用的話建議更新。每一版改了什麼都記在 [`CHANGELOG.md`](CHANGELOG.md)。

## 商標

名稱來自《世紀帝國》的閒置村民提示。IdleVillager 不隸屬或代表遊戲官方。

本 repo 不附帶第三方品牌標誌或其他品牌素材。Claude、Codex、Gemini 的官方標誌需依各自的來源、版本及使用條款另行取得。放置位置見 [`Sources/IdleVillagerApp/Resources/Brands/README.md`](Sources/IdleVillagerApp/Resources/Brands/README.md)。沒有放入標誌時，角色會自動改用 Generic 小村民。
