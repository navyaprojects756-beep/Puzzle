# Puzzle League

Puzzle League is a Flutter image-sliding puzzle game by Cheritech. It supports private Solo Play and synchronized multiplayer League Competition using Firebase.

## Current functionality

- Solo Play with a local device image selected through the system image picker.
- Solo puzzle size: classic 3×3.
- League puzzle size: classic 3×3.
- Solvable shuffle, timer, move counter, original-image preview and reshuffle.
- Multiplayer league creation and joining with a six-digit code.
- Anonymous Firebase player sessions with unique 3–10 character alphanumeric usernames.
- Host-controlled league start with a synchronized five-second countdown.
- Shared Firebase puzzle images for all players in a league.
- Completion notices, interstitial ad break and participant leaderboard.
- Colorful responsive UI for Home, Solo Play, League setup, Lobby, Game and Leaderboard screens.

## Technical specification

| Area | Implementation |
|---|---|
| Mobile framework | Flutter/Dart |
| Android package | `com.cheritech.puzzleleague` |
| iOS bundle ID | `com.cheritech.puzzleleague` |
| Authentication | Firebase Anonymous Authentication |
| Database | Cloud Firestore |
| Image storage | Firebase Storage for published league images; personal Solo images remain local |
| Backend | Firebase callable Cloud Functions, Node.js 22, `us-central1` |
| Advertising | Google Mobile Ads banner and interstitial ads |
| Firebase project | `puzzle-league-cheritech` |
| Main source | `lib/main.dart` |
| Backend source | `functions/index.js` |

## Functional specification

### Solo Play

1. The player uses the classic 3×3 puzzle.
2. The player selects an image from the device gallery.
3. The image is kept on the device and is not uploaded to Firebase.
4. The app creates a solvable shuffled board using the selected size.
5. The player can view the original image, reshuffle the board and track time/moves.
6. On completion, the app shows the result and may display an interstitial ad at the natural completion break.

### League Competition

1. The host creates a classic 3×3 league.
2. Players join with the six-digit league code and their saved username.
3. The host starts the league after the shared puzzle image is available.
4. All players receive the same Firebase image and official start time.
5. The app shows the complete image during the five-second countdown, then immediately shows the selected-size puzzle board.
6. When a player completes the puzzle, other participants receive a completion notice.
7. After the completion break and ad flow, participants are taken to the leaderboard.

## Important project paths

- Flutter app: [lib/main.dart](lib/main.dart)
- Firebase Functions: [functions/index.js](functions/index.js)
- Firestore rules: [firestore.rules](firestore.rules)
- Storage rules: [storage.rules](storage.rules)
- Android launcher icons: `android/app/src/main/res/mipmap-*/ic_launcher.png`
- Debug APK: `build/app/outputs/flutter-apk/app-debug.apk`
- Release APK: `build/app/outputs/flutter-apk/app-release.apk`

## Development commands

Run from `E:\Navya Projects\LeagueGames`:

```powershell
& 'C:\src\flutter\bin\flutter.bat' pub get
& 'C:\src\flutter\bin\flutter.bat' analyze
& 'C:\src\flutter\bin\flutter.bat' test
& 'C:\src\flutter\bin\flutter.bat' run -d emulator-5554
```

Build APKs:

```powershell
& 'C:\src\flutter\bin\flutter.bat' build apk --debug
& 'C:\src\flutter\bin\flutter.bat' build apk --release
```

Deploy Firebase Functions:

```powershell
firebase deploy --only functions --project puzzle-league-cheritech
```

Do not commit or push changes automatically. Review the working tree before publishing changes.
