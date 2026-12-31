# Mainfo

[繁體中文](README.zh-TW.md)

See what is happening on your modded Minecraft server from your phone, and talk to the people on it. Mainfo is a mod for the server and an app for the phone. You host it yourself, and players do not need to install anything in their game.

> **NOT AN OFFICIAL MINECRAFT PRODUCT. NOT APPROVED BY OR ASSOCIATED WITH MOJANG OR MICROSOFT.**

Mainfo is in development and has no release yet.

## Planned for the first release

- A timeline of joins, deaths, advancements and chat
- Public chat and `/msg` between the phone and the game
- The BlueMap of the server, with the players on it
- The quests of FTB Quests, laid out like in the game, with the progress of your team
- A leaderboard of who has played the longest, without the time they were AFK
- Notifications while the app is closed, from the app itself or through [Bark](https://bark.day.app)
- A widget with who is online and what happened last
- A demo that works without a server
- NeoForge 1.21.1 servers and iPhones with iOS 18 or later

Forge 1.18.2, Forge 1.20.1, Fabric 1.20.1 and Android come later.

## Player heads

The app and its widget download the heads of players from [MCHeads](https://mc-heads.net), a third-party website. The website sees the IP address of the phone and which skins are asked for. It does not get player names, UUIDs or the address of your server.

## Map

Install [BlueMap](https://bluemap.bluecolored.de) on the server and accept its download in `config/bluemap/core.conf`. Mainfo finds it at `http://127.0.0.1:8100`. If BlueMap uses another port, set `bluemap-url` in `config/mainfo.properties`. Leave it empty (`bluemap-url=`) to turn the map off.

BlueMap has no login of its own. Set this in `config/bluemap/webserver.conf`, so that the map can only be opened through Mainfo:

```conf
ip: "127.0.0.1"
```

Opening the map and zooming in once downloads about 10 to 13 MB.

## Quests

The quests work with FTB Quests and FTB Teams on the server, without any setup. They are only for reading: rewards are taken in the game.

- Each phone gets the progress of the team of its player, also while nobody is in the game. Quests that the game still hides from the player are not sent to the phone.
- When somebody finishes a quest, everybody sees it on the timeline, with the name of the player if the server can tell who it was. Quests the game can hide are left out, and when a team finishes many at once only the first 10 appear.
- A server does not have the pictures and Chinese names of items of Minecraft itself. Without them the app shows the first letter and the English name. To get them, set this in `config/mainfo.properties`:

  ```properties
  minecraft-assets=download
  ```

  By writing `download` you agree to the [Minecraft EULA](https://aka.ms/MinecraftEULA). Mainfo then downloads them from Mojang into `mainfo/assets/` on the server, about 30 MB. If BlueMap has downloaded the same game file already, Mainfo uses that one.

## Leaderboard

The three who have played the longest in the last 30 days stand in the room to the left of the living room. Tap them for the lists of today, this week, this month and all time, each with the first 100 players and yourself. Everybody who has paired a phone can see them. Banned players, those not on the whitelist and those with less than a minute are left out.

- Places go by the time at the controls. Time spent AFK is shown beside it, but does not count. In the list of all time, the time from before Mainfo counted is added.
- A player is AFK after 5 minutes without turning the view, using an open chest or another container, switching the hotbar slot, chatting or running a command. All of those minutes then become AFK time. Walking and holding down a mouse button do not count as playing, as flowing water or a weight on the button does the same. So reading a book, sorting your own inventory or a long ride in a minecart can turn into AFK time. While riding anything, turning the view only counts up and down. Messages from the app do not count.
- To change the 5 minutes, set `afk-minutes` in `config/mainfo.properties`, from 1 to 1440, and restart the server. Time that has been counted stays as it is.
- Time from before Mainfo counted, or while it was not installed, is taken from the statistics of the game. It is only in the list of all time, in a color of its own, and includes AFK time, which the game does not tell apart.
- `/leaderboard time_played` of FTB Essentials shows other numbers: it counts all time on the server, AFK or not.

A day starts at midnight and a week on Monday, in the time zone of the server. In Docker that is often UTC, where a day starts at 8 in the morning in Taiwan. To change it, start the server with a Java option like `-Duser.timezone=Asia/Taipei`.

The times are kept in `mainfo/playtime.json` until you delete it, and go on in a new world. To start over with a new world, stop the server and delete the file. If you keep the world, the time in its statistics comes back as time from before.

## What the owner of the server can read

Mainfo keeps its data in the folder `mainfo/` of the server, as plain text. Whoever can open the files of the server can read the timeline, and also the private messages of which the sender or the receiver has paired a phone. The app shows a private message only to those two. Both are deleted after 30 days, or what `retention-days` in `config/mainfo.properties` says.

The folder also has how long each player was playing and AFK, by day for the last 400 days. This is not deleted with the others.

## Notifications

Open the notifications with the bell in the room to the right of the living room. The app shows the one way that works with your server:

| | Notifications of the iPhone | Bark |
|---|---|---|
| Works with | an app from TestFlight, on a server with a push key of the Apple developer account that uploaded it | every app and server |
| Reply from the notification | yes | no |
| Who can read the text on the way | nobody | whoever runs the Bark server |

Nothing is sent while the player is in the game.

### Notifications of the iPhone

They need a key of the Apple developer account that signed the app. A key of another account does not work, and the unsigned IPA always uses Bark.

1. On [developer.apple.com](https://developer.apple.com/account/resources/authkeys/list), add a key with Apple Push Notifications service (APNs). Configure it as Production and Team Scoped. It can only be downloaded once.
2. Put the `.p8` file on the server, in a place where only the account that runs the server can read it.
3. Set these in `config/mainfo.properties` and restart the server. The Key ID is in the name of the file, and the Team ID is under Membership details of your account. Write a path of Windows with `/`.

   ```properties
   apns-key-file=C:/keys/AuthKey_ABCDE12345.p8
   apns-key-id=ABCDE12345
   apns-team-id=ABCDE12345
   ```

   If you have built the app with your own bundle ID, set `apns-topic` to it as well. A build you upload to TestFlight yourself also needs `MAINFO_PUSH_ENVIRONMENT = production` in `ios/Config/Mainfo.xcconfig`, which the scripts for Xcode Cloud set. Leave it empty for an app that Xcode puts on your phone, and use Bark there. The scripts for Xcode Cloud also check the bundle IDs and Keychain groups of the app and its two extensions. So change `APP_ID`, `NOTICE_ID` and `WIDGET_ID` in `ios/ci_scripts/check_ipa.py` too, and in `ios/project.yml` the first Keychain group of each of the three, which has to be its bundle ID. Then run `xcodegen generate` in `ios/` and commit the files it changes.
4. Turn on the notifications in the app.

**Never put the `.p8` file into a modpack, a world download or anything else that players get.** With it anybody can send notifications in the name of your app. If it gets out, revoke it on the same page and make a new one.

- The text is encrypted between your server and the phone. Apple sees when a notification is sent, how large it is and to which phone, but not the names or the text.
- While a phone is off or has no connection, Apple keeps only one notification for it, usually the last, and none for longer than a day. The timeline in the app is complete either way.
- The phone downloads the head shown on a notification from MCHeads, like the app does.
- If the file or one of the settings is wrong, the server says why in its log and offers Bark only. If Apple refuses the key, as with a wrong ID or a revoked key, the test in the app fails and the reason is in the log. If `apns-topic` or `apns-environment` is valid but not that of the app, the app offers Bark only and the log says nothing.

### Bark

[Bark](https://bark.day.app) is a free app that shows notifications sent to its own address. Follow the steps in Mainfo to set it up.

- Notifications are not end-to-end encrypted. Whoever runs the Bark server can read all of it: the name of your server, the names and UUIDs of players, and the text, including private messages. By default that is the public server `api.day.app`.
- Bark downloads the head shown on a notification from MCHeads, which sees the IP address of the phone.
- Your own Bark server works too. It needs an `https://` address on the public internet and cannot be in a subfolder: `https://bark.example.com/<key>` works, `https://example.com/bark/<key>` does not. The address must not lead to an IP address of the Minecraft server itself.
- Resetting the key in Bark stops the notifications too.

### Stopping them without the app

Run `/mainfo devices` in the game and revoke the phone with `/mainfo devices revoke <id>`.

## Widget

The widget shows who is online and what happened last: deaths, advancements, finished quests, and the server starting or stopping. Chat and private messages are never on it. It needs an app from TestFlight or one you have built yourself, as the unsigned IPA has no widget.

1. Open the app once after installing or updating it, so that the widget knows your servers.
2. Touch and hold the background of the Home Screen, tap the Edit button at the top, then Add Widget, and look for Mainfo. There is a small and a medium one.
3. The widget shows the same server as the app. For another one, touch and hold the widget, tap Edit Widget and choose the server.

### When it updates

- **By itself.** It asks for an update every 30 minutes. iOS decides when it gets one: Apple speaks of 40 to 70 a day for a widget that is looked at often.
- **With the app.** Whenever you open or leave it.
- **When something changes on the server.** This needs iOS 26 or later and what the [notifications of the iPhone](#notifications-of-the-iphone) need: an app from TestFlight and the push key on the server. The notifications themselves can be off. The server then asks Apple to update the widget when a player joins, leaves, dies, earns an advancement or finishes a quest, and when the server starts. That is at most once every 5 minutes, and once more when the server stops. Apple learns which phone to wake, but not what has changed. If the widget is already there when you add the key or update the mod, it can take 6 hours or longer before this starts.

Apple does not promise that such an update arrives, or when. There is a [report](https://github.com/simonbs/AppleFeedback/tree/main/FB24662058) from a beta of iOS 27 that a widget which is on the screen at that moment often changes only after the phone was locked and unlocked.

A server that crashes or loses its connection cannot tell anybody, so the widget finds out only when it next asks. If nothing answers at all, not even a proxy in front of the server, the widget usually keeps what it showed at first. It shows the server as offline if there is still no answer 10 minutes or more later.

## Building

The mod needs Java 17 or later to start Gradle. Gradle downloads the Java 21 it compiles with.

```sh
./gradlew build
```

[`protocol/`](protocol/README.md) describes how the app and the mod talk to each other.

## License

[MIT](LICENSE)
