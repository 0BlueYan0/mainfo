# Mainfo

[English](README.md)

用手機看模組包 Minecraft 伺服器剛才發生了什麼事，並跟裡面的人對話。Mainfo 由伺服器模組與手機 App 組成，由你自己架設，玩家的遊戲不用另外安裝任何東西。

> **NOT AN OFFICIAL MINECRAFT PRODUCT. NOT APPROVED BY OR ASSOCIATED WITH MOJANG OR MICROSOFT.**
>
> 這不是 Minecraft 官方產品，未經 Mojang 或 Microsoft 核准，也與他們沒有關聯。

Mainfo 還在開發，目前沒有可以下載的版本。

## 第一版預計有的功能

- 上線、死亡、成就與聊天的時間軸
- 手機與遊戲之間的公開聊天與 `/msg`
- 伺服器的 BlueMap 地圖與玩家位置
- FTB Quests 的任務書與自己隊伍的進度，排列跟遊戲裡一樣
- 誰玩最久的排行榜，掛機的時間另外算
- App 關著時也收得到通知，由 App 自己顯示，或透過 [Bark](https://bark.day.app)
- 桌面小工具，顯示誰在線與最近發生的事
- 沒有伺服器也能看的示範
- 支援 NeoForge 1.21.1 伺服器與 iOS 18 以上的 iPhone

Forge 1.18.2、Forge 1.20.1、Fabric 1.20.1 與 Android 之後再加。

## 玩家頭像

App 與小工具從第三方網站 [MCHeads](https://mc-heads.net) 下載玩家的頭像。這個網站看得到手機的 IP 位址與查了哪些外觀，不會收到玩家名稱、UUID 或你的伺服器網址。

## 地圖

在伺服器安裝 [BlueMap](https://bluemap.bluecolored.de)，並在 `config/bluemap/core.conf` 同意它下載檔案。Mainfo 預設從 `http://127.0.0.1:8100` 讀地圖。BlueMap 用別的埠時，改 `config/mainfo.properties` 的 `bluemap-url`。留空（`bluemap-url=`）就關掉地圖。

BlueMap 沒有登入功能。在 `config/bluemap/webserver.conf` 設定下面這一行，地圖就只能從 Mainfo 打開：

```conf
ip: "127.0.0.1"
```

打開地圖並靠近一次大約下載 10 到 13 MB。

## 任務

伺服器裝了 FTB Quests 與 FTB Teams 就能用，不用另外設定。任務頁只能看，獎勵要在遊戲裡領。

- 每支手機拿到的是那位玩家所屬隊伍的進度，沒有人在遊戲裡時也看得到。遊戲還不讓玩家看到的任務不會送到手機。
- 有人完成任務時，所有人的動態都會出現那個任務，伺服器分得出是誰完成的才有玩家名稱。遊戲可能隱藏的任務不會出現，同一隊一次完成很多個時只出現前 10 個。
- 伺服器上沒有 Minecraft 原版物品的圖與中文名稱，沒有的時候 App 顯示名稱的第一個字與英文名稱。想要的話，在 `config/mainfo.properties` 設定：

  ```properties
  minecraft-assets=download
  ```

  寫上 `download` 代表你同意 [Minecraft 的使用者授權合約](https://aka.ms/MinecraftEULA)。Mainfo 會從 Mojang 下載到伺服器的 `mainfo/assets/`，大約 30 MB。BlueMap 已經下載過同一份遊戲檔時就直接用那一份。

## 排行榜

最近 30 天玩最久的三個人站在客廳左邊的房間。點一下看今天、本週、本月與全部的名單，每份列前 100 名與你自己，配對過手機的人都看得到。被封鎖的、不在白名單的與不滿 1 分鐘的人不列。

- 名次照有在操作的時間排。掛機的時間會顯示在旁邊，不算進名次。「全部」的名次還會加上 Mainfo 開始計時以前的時數。
- 連續 5 分鐘沒有轉視角、操作打開的箱子這類容器、換快捷欄、聊天或下指令就算掛機，而且這 5 分鐘也一起改算掛機。走動與按住滑鼠不算有在操作，因為水流和壓著滑鼠的東西也做得到。所以看書、整理自己的背包或坐很久的礦車可能會被算成掛機。坐在船、礦車或坐騎上時，轉視角只有上下看才算。從 App 送的訊息不算有在操作。
- 5 分鐘可以改 `config/mainfo.properties` 的 `afk-minutes`，範圍是 1 到 1440，改完要重開伺服器。已經算好的時間不會變。
- Mainfo 開始計時以前與沒有安裝期間的時數取自遊戲的統計，只出現在「全部」，用另一種顏色標出。遊戲沒有記掛機，所以這一段包含掛機的時間。
- FTB Essentials 的 `/leaderboard time_played` 數字會不一樣，它算的是在伺服器上的全部時間，包含掛機。

一天從半夜 12 點開始，一週從週一開始，照伺服器的時區。Docker 常常是 UTC，那樣一天會從台灣早上 8 點開始。要改的話，在啟動伺服器的 Java 選項加上 `-Duser.timezone=Asia/Taipei`。

時間存在 `mainfo/playtime.json`，不刪就一直留著，換新世界也會接著累積。換新世界時想歸零，就關掉伺服器再刪掉這個檔。沒有換世界的話，統計裡的時數會變成以前的時數再出現。

## 服主看得到什麼

Mainfo 的資料以純文字存在伺服器的 `mainfo/` 資料夾。能打開伺服器檔案的人看得到時間軸，也看得到私訊，只要傳送或接收的其中一方配對過手機。App 只把私訊顯示給這兩個人。兩者都在 30 天後刪除，天數可以改 `config/mainfo.properties` 的 `retention-days`。

資料夾裡也有每個玩家在玩與掛機的時間，最近 400 天逐日分開，不會跟上面兩種一起刪除。

## 通知

點客廳右邊那個房間的鈴鐺打開通知設定。App 只顯示你的伺服器能用的那一種：

| | iPhone 通知 | Bark |
|---|---|---|
| 能用的條件 | App 來自 TestFlight，而且伺服器放了上傳它的 Apple 開發者帳號的推播金鑰 | 所有 App 與伺服器 |
| 在通知上回覆 | 可以 | 不行 |
| 傳送途中誰看得到內容 | 沒有人 | 架設 Bark 伺服器的人 |

玩家在遊戲裡時不會送通知。

### iPhone 通知

需要簽署這個 App 的 Apple 開發者帳號的金鑰。別的帳號的金鑰不能用，未簽署的 IPA 一律用 Bark。

1. 在 [developer.apple.com](https://developer.apple.com/account/resources/authkeys/list) 新增一把金鑰，勾選 Apple Push Notifications service (APNs)，設定成 Production 與 Team Scoped。金鑰只能下載一次。
2. 把 `.p8` 檔放到伺服器上，位置要只有執行伺服器的帳號讀得到。
3. 在 `config/mainfo.properties` 設定下面三項，再重開伺服器。Key ID 在檔名裡，Team ID 在帳號的 Membership details。Windows 的路徑用 `/`。

   ```properties
   apns-key-file=C:/keys/AuthKey_ABCDE12345.p8
   apns-key-id=ABCDE12345
   apns-team-id=ABCDE12345
   ```

   自己建置 App 而且換過 Bundle ID 的話，`apns-topic` 也要改成一樣的。自己上傳到 TestFlight 時還要在 `ios/Config/Mainfo.xcconfig` 設定 `MAINFO_PUSH_ENVIRONMENT = production`，用 Xcode Cloud 的話腳本會設好。用 Xcode 直接裝到手機的 App 就留空，改用 Bark。Xcode Cloud 的腳本也會檢查 App 與兩個擴充的 Bundle ID 與鑰匙圈群組，所以 `ios/ci_scripts/check_ipa.py` 裡的 `APP_ID`、`NOTICE_ID` 與 `WIDGET_ID` 也要改，`ios/project.yml` 裡三者各自的第一個鑰匙圈群組也要改成自己的 Bundle ID。改完在 `ios/` 執行 `xcodegen generate`，把它改到的檔一起 commit。
4. 在 App 裡開啟通知。

**不要把 `.p8` 檔放進模組包、世界下載檔或任何玩家拿得到的東西。** 拿到的人可以用你的 App 的名義送通知。外流的話，在同一個網頁撤銷，再建一把新的。

- 內容從你的伺服器到手機全程加密。Apple 看得到送出的時間、大小與送到哪支手機，看不到名稱與內容。
- 手機關機或沒有網路時，Apple 只替它留一則通知，通常是最後一則，最多留一天。App 裡的動態不受影響，仍然完整。
- 通知上的頭像由手機從 MCHeads 下載，跟 App 一樣。
- 檔案或設定寫錯時，伺服器會在 log 寫原因，並且只提供 Bark。Apple 拒絕金鑰時（例如 ID 打錯、金鑰已撤銷），App 的測試通知會失敗，原因在伺服器的 log。`apns-topic` 或 `apns-environment` 格式正確但跟 App 的不同時，App 只提供 Bark，log 不會寫。

### Bark

[Bark](https://bark.day.app) 是免費的 App，會顯示送到它專屬網址的通知。照 Mainfo 畫面上的步驟設定。

- 通知沒有端對端加密。架設 Bark 伺服器的人看得到全部內容，包含你的伺服器名稱、玩家名稱與 UUID、訊息文字與私訊。預設是公用伺服器 `api.day.app`。
- 通知上的頭像由 Bark 從 MCHeads 下載，這個網站看得到手機的 IP 位址。
- 也可以用自己架的 Bark。它要有公開網路上的 `https://` 網址，而且不能放在子路徑，`https://bark.example.com/<金鑰>` 可以，`https://example.com/bark/<金鑰>` 不行。網址也不能指向 Minecraft 伺服器自己的 IP 位址。
- 在 Bark 重設金鑰也能停掉通知。

### 不用 App 停掉通知

在遊戲裡用 `/mainfo devices` 找到那支手機，再用 `/mainfo devices revoke <id>` 撤銷。

## 小工具

小工具顯示誰在線，以及最近發生的死亡、成就、任務完成與伺服器開關。聊天與私訊不會出現在上面。App 要來自 TestFlight 或自己建置，未簽署的 IPA 沒有小工具。

1. 安裝或更新 App 之後先打開一次，小工具才知道你有哪些伺服器。
2. 按住主畫面的空白處，點最上方的「編輯」按鈕，再點「加入小工具」，找到 Mainfo。有小與中兩種大小。
3. 小工具顯示的伺服器跟 App 一樣。要看別台的話，按住小工具，點「編輯小工具」再選伺服器。

### 什麼時候更新

- **定時更新。** 小工具每 30 分鐘要求更新一次，什麼時候真的更新由 iOS 決定。Apple 的說法是常看的小工具一天約 40 到 70 次。
- **打開或離開 App 時。**
- **伺服器有變化時。** 手機要 iOS 26 以上，其他條件跟 [iPhone 通知](#iphone-通知)一樣，App 要來自 TestFlight，伺服器要放推播金鑰。通知本身可以不開。有玩家上線、離線、死亡、得到成就或完成任務，以及伺服器啟動時，伺服器會請 Apple 更新小工具，最快 5 分鐘一次，伺服器關閉時再多一次。Apple 知道要叫醒哪支手機，不知道發生了什麼事。先放了小工具，之後才放金鑰或更新模組的話，可能要等 6 小時以上才會開始。

Apple 不保證這種更新送得到，也不保證多快。有人[回報](https://github.com/simonbs/AppleFeedback/tree/main/FB24662058) iOS 27 的測試版，當下正顯示在螢幕上的小工具常常要等手機鎖定再解鎖才會變。

伺服器當掉或斷線時沒辦法通知任何人，小工具要等下一次更新才會知道。完全沒有回應時（連伺服器前面的代理都沒有回應），小工具通常會先保留原本的畫面，10 分鐘以上之後還是沒有回應才顯示離線。

## 建置

啟動 Gradle 需要 Java 17 以上，編譯用的 Java 21 由 Gradle 下載。

```sh
./gradlew build
```

App 與模組之間的通訊格式寫在 [`protocol/`](protocol/README.md)。

## 授權

[MIT](LICENSE)
