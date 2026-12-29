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
- Notifications while the app is closed, from the app itself or through [Bark](https://bark.day.app)
- A demo that works without a server
- NeoForge 1.21.1 servers and iPhones with iOS 18 or later

Forge 1.18.2, Forge 1.20.1, Fabric 1.20.1 and Android come later.

## Player heads

The app downloads the heads of players from [MCHeads](https://mc-heads.net), a third-party website. The website sees the IP address of the phone and which skins are asked for. It does not get player names, UUIDs or the address of your server.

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

## What the owner of the server can read

Mainfo keeps its data in the folder `mainfo/` of the server, as plain text. Whoever can open the files of the server can read the timeline, and also the private messages of which the sender or the receiver has paired a phone. The app shows a private message only to those two. Both are deleted after 30 days, or what `retention-days` in `config/mainfo.properties` says.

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

   If you have built the app with your own bundle ID, set `apns-topic` to it as well. A build you upload to TestFlight yourself also needs `MAINFO_PUSH_ENVIRONMENT = production` in `ios/Config/Mainfo.xcconfig`, which the scripts for Xcode Cloud set. Leave it empty for an app that Xcode puts on your phone, and use Bark there. The scripts for Xcode Cloud also check the bundle IDs of the app and its extension, so change `APP_ID` and `NOTICE_ID` in `ios/ci_scripts/check_ipa.py` too.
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

## Building

The mod needs Java 17 or later to start Gradle. Gradle downloads the Java 21 it compiles with.

```sh
./gradlew build
```

[`protocol/`](protocol/README.md) describes how the app and the mod talk to each other.

## License

[MIT](LICENSE)
