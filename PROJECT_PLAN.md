# Puzzle League - Technical and Functional Project Plan

> **Status updated: 16 December 2026**
>
> This document records the implemented functionality, configuration, run commands, testing status, and pending release work.

## Current implementation status

### Completed

- Flutter Android app created for Cheritech.
- Android package/application ID: `com.cheritech.puzzleleague`.
- iOS bundle ID prepared: `com.cheritech.puzzleleague`.
- Solo Play with Android system image picker, local-only personal images, original-image preview, classic 3x3 puzzle, solvable shuffle, timer, moves and completion screen.
- League create/join flow with six-digit code, anonymous Firebase player session, lobby, host-only start, synchronized countdown, shared game state and leaderboard.
- Required player username setup: players sign in anonymously, choose a unique 3–10 character alphanumeric username before entering Solo Play or League Competition, and are identified by that username in league lobbies and leaderboards.
- Username ownership is enforced server-side with the `setUsername` callable function, `users/{uid}` profile records and a case-insensitive `usernames/{usernameKey}` reservation record. A username cannot be changed after it is set.
- Username setup applies to every player, including the league host, and is requested only when the signed-in player has no saved username.
- Firebase Cloud Functions deployed in `us-central1` on Node.js 22: `getUserProfile`, `setUsername`, `createLeague`, `joinLeague`, `startLeague`, `submitLeagueResult`.
- Flutter league operations use callable Cloud Functions instead of direct client writes for authoritative data.
- Firestore rules deployed: clients can read live game data but cannot directly edit leagues, games, results or points.
- Server-side idempotent league result submission and points ledger/account update.
- AdMob Android app, banner unit and interstitial unit configured.
- Admin image-library backend added: Firebase Console/Storage upload, published puzzle metadata, publish/unpublish callable functions, published-puzzle listing, Firestore rules and Storage rules.
- Puzzle gameplay includes View Image and Reshuffle controls. Reshuffle changes only the board layout; it does not increase or reset the move count, and the timer continues.
- Solo Play will not start until a personal image has been selected, and the selected image is displayed in the image preview area before the puzzle begins.
- League clients listen for other players' completed results and automatically open the leaderboard when another player finishes.
- Solo Play and League Competition use the classic 3x3 mode.
- Firebase Functions validate league sizes as 2 or 3. Invalid sizes and state errors are presented in popup dialogs instead of persistent inline error text.
- Home and league setup screens now use colorful gradient surfaces, rounded elevated cards and stronger visual hierarchy.
- The complete player-facing UI now uses a playful theme with a soft multi-color background, rounded game cards, celebratory league code and countdown surfaces, colorful puzzle statistics, and a framed puzzle board across Home, Solo Play, League Setup, Lobby, Countdown, Game and Leaderboard screens.
- The post-game leaderboard is a participant dashboard showing every lobby participant, completed/waiting status, rank, completion time, move count and points.
- League start countdown is capped at 5 seconds in the client and scheduled for 5 seconds by the backend.
- Solo and League completion, including development Force Complete, can show an interstitial at the completion break.
- Banner ads reserve a bottom area, including gameplay. Interstitials are used at natural breaks, not during active puzzle play.
- `flutter analyze`, `flutter test`, debug APK build, release APK build, emulator installation and launch have passed during development validation.

### In progress

- Final visual QA of the redesigned colorful screens on the Android emulator and physical phones.
- Final visual QA of the classic 3x3 flow and popup error states on Android emulator and physical phones.
- Firebase Storage image workflow is deployed and functional: upload images directly under `puzzleLibrary/`; the backend uses a published metadata record or the newest image file. The mobile app has read-only access.

### Pending before release

- Server does not yet validate the full player move sequence against a canonical starting board; it currently receives time and move count.
- Complete configurable placement points/ranking schedule is pending; current league completion award is 10 points.
- Solo game history/points persistence, profiles, final result/rematch flow and account screens are pending.
- Firebase App Check, custom admin claims, consent/privacy flow, rate limits and full integration tests are pending.
- iOS Firebase/AdMob setup and physical-device testing are pending.

## Quick technical configuration

| Item | Value |
|---|---|
| Company | Cheritech |
| Product | Puzzle League |
| Firebase project | `puzzle-league-cheritech` |
| Android package | `com.cheritech.puzzleleague` |
| iOS bundle ID | `com.cheritech.puzzleleague` |
| Firebase plan | Blaze; required for deployed Cloud Functions |
| Firestore database | `(default)`, `nam5` |
| Firebase login used for deployment | `navyaprojects756@gmail.com` |
| Cloud Functions region/runtime | `us-central1` / Node.js 22 |
| Supported puzzle size | 3x3 |
| League countdown | 5 seconds after the shared image is loaded |
| Latest release APK | `build/app/outputs/flutter-apk/app-release.apk` |

### Firebase files

- `lib/firebase_options.dart`: generated Flutter Firebase options.
- `android/app/google-services.json`: Android Firebase configuration.
- `firebase.json`: Firebase deployment configuration.
- `firestore.rules`: deployed Firestore security rules.
- `functions/index.js`: deployed callable backend.
- `functions/package.json`: backend dependencies and runtime.

### Player identification

- The app creates an anonymous Firebase Authentication session for a new player.
- Before opening either game mode, the app prompts for a username if one has not been saved.
- Usernames must contain only letters and numbers and be 3–10 characters long.
- Username comparisons are case-insensitive for uniqueness, while the entered casing is retained for display.
- The backend verifies the saved username on league create/join requests; clients cannot supply an arbitrary display name.
- League player documents store both `username` and `displayName`, and the username is shown in lobby and leaderboard views.

### AdMob IDs

- Android App ID: `ca-app-pub-1576323496454556~2661544003`
- Live banner: `ca-app-pub-1576323496454556/9247133655`
- Live interstitial: `ca-app-pub-1576323496454556/9070592577`
- Android manifest: `android/app/src/main/AndroidManifest.xml`.
- Ad code: `lib/main.dart`.
- Android emulator builds use Google test IDs; physical Android devices use the live Cheritech IDs. Detection fails safe to test IDs.
- Interstitial ads appear after Solo and League completion, including the development Force Complete action; never during active puzzle movement.

### Active Cloud Functions

```text
getUserProfile       callable / ACTIVE / us-central1 / nodejs22
setUsername          callable / ACTIVE / us-central1 / nodejs22
createLeague       callable / ACTIVE / us-central1 / nodejs22
joinLeague         callable / ACTIVE / us-central1 / nodejs22
startLeague        callable / ACTIVE / us-central1 / nodejs22
submitLeagueResult callable / ACTIVE / us-central1 / nodejs22
```

### Current Firestore paths

```text
users/{userId}
  username
  usernameKey
  createdAt
  updatedAt

usernames/{usernameKey}
  uid
  username
  createdAt

leagues/{leagueId}
leagues/{leagueId}/players/{userId}
games/{leagueId}
games/{leagueId}/results/{userId}
pointsAccounts/{userId}
pointsLedger/{leagueId}_{userId}
```

## Current functional specification

### Solo Play

- The player selects a local image and uses the classic 3x3 board.
- Personal image bytes remain on the device and are never uploaded to Firebase.
- The game generates a solvable shuffled board, tracks elapsed time and moves, and supports original-image preview and reshuffle.
- Completion shows the result and may show an interstitial advertisement at the completion break.

### League Competition

- The host creates a classic 3x3 league; the grid size is stored as 3 in Firestore.
- Players join using a six-digit code and a unique saved username.
- All participants receive the same published Firebase Storage image and synchronized backend start time.
- The shared image is loaded before the countdown. A five-second countdown displays the complete image in a square frame, then the selected-size puzzle board appears immediately.
- When one player completes the puzzle, other players receive a completion message. After the completion break and interstitial ad flow, the leaderboard opens.
- The leaderboard shows participant status, rank, completion time, moves and points.

### Error and validation behavior

- Backend validation allows only grid size 3.
- League creation, join, start and Firebase state errors are shown in modal popup dialogs with an OK action.
- Personal-image selection errors and gameplay notices use transient in-app messaging where appropriate.

## Current technical specification

- Flutter/Dart mobile application with Android package `com.cheritech.puzzleleague`.
- Firebase Anonymous Authentication identifies players; username ownership is reserved server-side using `users/{uid}` and `usernames/{usernameKey}`.
- Firestore stores league configuration, participants, game timing, results and points ledger data.
- Firebase Storage stores published shared league images under the puzzle-library workflow. Solo images are local-only.
- Callable Cloud Functions run on Node.js 22 in `us-central1`: `getUserProfile`, `setUsername`, `createLeague`, `joinLeague`, `startLeague`, `submitLeagueResult`, `publishPuzzle`, `setPuzzlePublished` and `listPublishedPuzzles`.
- Firestore and Storage rules restrict client writes; authoritative league operations use callable functions.
- Google Mobile Ads provides a bottom banner and completion-break interstitials.
- The current release artifact is `build/app/outputs/flutter-apk/app-release.apk`.

## Run, deploy and test commands

Run from `E:\Navya Projects\LeagueGames`. Flutter is installed at `C:\src\flutter`, so the full path is used when Flutter is not on PATH.

```powershell
& 'C:\src\flutter\bin\flutter.bat' pub get
& 'C:\src\flutter\bin\flutter.bat' analyze
& 'C:\src\flutter\bin\flutter.bat' test
& 'C:\src\flutter\bin\flutter.bat' build apk --debug
& 'C:\src\flutter\bin\flutter.bat' build apk --release
```

Deploy Firebase changes:

```powershell
firebase use puzzle-league-cheritech
firebase deploy --only firestore:rules --project puzzle-league-cheritech
firebase deploy --only functions --project puzzle-league-cheritech
firebase functions:list --project puzzle-league-cheritech
```

Latest APK:

```text
build/app/outputs/flutter-apk/app-debug.apk
```

Install on a connected Android emulator/device:

```powershell
& "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe" install -r build\app\outputs\flutter-apk\app-debug.apk
```

## Release checklist

Before public release, complete:

- Complete Global Admin image-library governance: thumbnails/resizing, licensing audit records, formal admin role workflow and host image-selection UI.
- Canonical server puzzle configuration and validation of actual legal moves/server completion.
- Full placement points, Solo points/history, profiles, rematch and disconnect handling.
- App Check, rate limiting, Storage rules and custom admin claims.
- Privacy policy, terms, account deletion and applicable ad consent.
- AdMob app review/setup and controlled release ad testing.
- Signed Android AAB and Play Console declarations.
- iOS Firebase/AdMob configuration and device testing.

---
## Original product requirements and future design
Puzzle League is a multiplayer image-sliding puzzle game for Android and iOS. It supports two modes:
1. Solo Play: A player selects a personal image from their device and solves the puzzle independently.
2. League Competition: A host creates a league and selects a puzzle from the image library published by the Global Admin. Other players join using a league code. All players receive the same puzzle configuration and compete on a shared leaderboard.
Players earn in-app points after completed games. In the first release, points are for in-app scoring, progress and achievements only. There is no points purchase, transfer, cash withdrawal, coupon redemption or other external-value redemption feature in this release.
Working project details
- Product name: Puzzle League
- Company name: Cheritech
- Working project folder name: LeagueGames
- Flutter project name: puzzle_league
- Android package: com.cheritech.puzzleleague
- iOS bundle ID: com.cheritech.puzzleleague
Proposed technology
- Flutter: Android and iOS application
- Firebase Authentication: anonymous player sessions, username setup and future guest-account upgrade
- Cloud Firestore: users, image catalogue metadata, leagues, players, games, results and points ledger
- Firebase Storage: Global Admin-approved league puzzle images only
- Firebase Cloud Functions: username registration, secure league creation, game timing, result validation, points calculation and leaderboard updates
- Firebase Cloud Messaging: optional game and league notifications
- Google AdMob: banner and interstitial advertisements only
- Local device storage/cache: personal Solo Play images and locally processed puzzle state
- Optional Flutter Web admin portal: Global Admin image-library management and game configuration
Game modes
1. Solo Play - personal image
1. Player selects Solo Play.
2. If the player has not already set one, the app prompts for a unique username. The username is used to identify the player in multiplayer features.
3. Player chooses an image using the Android/iOS system photo picker.
4. The image is processed locally on the device.
5. Player uses the classic 3x3 mode.
6. The app generates a solvable shuffled puzzle.
7. The player solves the puzzle; timer and move count are tracked.
8. The app displays the result and awards the configured in-app points.
Personal image privacy rules
- Personal images are processed locally and are not uploaded to Firebase Storage.
- The app should use the operating system photo picker instead of requesting broad access to the complete photo library wherever possible.
- The original image must not be included in analytics, crash reports or game-result submissions.
- The player can remove the selected image or cached copy from the app.
- Solo Play images are not visible to league members or other users.

Solo Play data retention
- Maintain the player's Solo Play account data, game history, puzzle size, completion status, time, move count, points, achievements and statistics.
- Do not store the personal image, image binary, image thumbnail or any uploaded copy of the image in Firebase.
- Solo game records may store only the puzzle and result metadata needed for history, scoring, validation and progress tracking.
2. League Competition - Global Admin image library
1. Global Admin uploads and publishes images to the approved puzzle library.
2. Each player signs in anonymously and chooses a unique username before playing.
3. Host creates a league.
4. Host selects an available published image from the library; the host cannot upload a custom league image.
5. Host selects puzzle size and an allowed points schedule.
6. Other players join using a six-digit league code; their usernames identify them in the lobby.
7. Players see the selected puzzle and points schedule in the lobby.
8. Host starts the competition.
9. Cloud Functions establishes the official server start time and game configuration.
10. All players receive the same image, tile arrangement and start time.
11. Each player solves the puzzle locally.
12. The app submits the result and available move-validation data.
13. The backend validates results, awards points and updates the leaderboard.
Image-library ownership and permissions
Global Admin
- Uploads original or properly licensed images.
- Adds image title, category, difficulty, attribution/licence details and publication status.
- Can publish, unpublish or archive images.
- Is the only role allowed to upload or replace league-library images.
League Host
- Can browse and select published library images.
- Cannot upload, replace or edit library images.
- Must select the image before the league game starts.
- Cannot change the image or points schedule after the match is locked/started.
Players
- Can use their own local-device image in Solo Play.
- Cannot upload a personal image into the shared league image library.
- Cannot make their Solo Play image visible to other players.
Main screens
1. Welcome and login
2. Home
3. Solo Play - image selection
4. Solo Play - puzzle settings
5. Create league
6. Join league
7. League lobby
8. Approved image library selection (host)
9. Countdown
10. Puzzle game
11. Live leaderboard
12. Final results
13. Points summary and transaction history
14. Profile and game history
15. Settings, privacy policy and ad preferences
First release scope
Core gameplay
- Create and join leagues
- Six-digit league code
- Global Admin-managed league image library
- Host selects an approved image; no host image upload
- Solo Play with personal images selected from the device
- Classic 3x3 puzzle mode
- Solvable puzzle shuffle
- Synchronized league countdown
- Timer and move counter
- Local puzzle movement for responsive gameplay
- Completion result submission
- Live and final leaderboards
- Clearly display the final leaderboard and points summary after each completed league game.
- Rematch option
Points in the first release
- Every eligible completed Solo Play game can earn in-app points according to a Global Admin-configured Solo Play schedule.
- League participants earn points according to the league points schedule selected by the host from Global Admin-approved options.
- Points are only for in-app scoring, progress, achievements and leaderboard display.
- The application has no money, wallet, payment, purchase, cash, coupon, gift-card or redemption functionality.
- The host must select the points schedule before the game starts; it is visible to all players before they join or mark themselves ready.
- The schedule is locked when the game starts and cannot be changed during or after the match.
- The backend calculates and awards points. The Flutter client cannot directly edit point balances.
- Each game result can award points only once.
- Abandoned, invalid or duplicate submissions do not earn points.
- Add reasonable daily/weekly anti-abuse limits and server-side checks for repeated farming.
- Points are non-purchasable, non-transferable and have no cash value in this release.
- No cash, coupon, gift-card or other external redemption flow is included in the first release.
- No points-related money or redemption feature is planned for this release.
Advertising
- Keep a bottom banner ad area visible on screens where banner ads are enabled, including the game screen, without covering puzzle tiles or controls.
- Show full-screen interstitial ads only at natural breaks, such as after completed-game results or before joining a league.
- Never show a full-screen ad during a puzzle, countdown, active match or player action.
- Do not show an interstitial after every tap or every consecutive navigation action; use a sensible frequency cap.
- Reserve a stable bottom ad area so content does not shift when an ad loads.
- Clearly distinguish ads from app controls and content.
- Use Google-provided test ad unit IDs during development and testing.
Points and leaderboard rules
League points
- Global Admin configures allowed point schedules or ranges.
- Host chooses one permitted schedule before the match starts.
- Example schedule (illustrative only): completion points plus placement bonuses for first, second and third place.
- All players can inspect the schedule before joining/starting.
- Backend uses validated completion status, completion time and the published tie-break rule to calculate rankings.
- Recommended ranking order: completed players first; shortest validated completion time; then fewest moves. Define any further tie-break rule before release.
Solo Play points
- Global Admin configures points by puzzle size/difficulty and completion rules.
- Points are awarded only after a valid completed game result is accepted.
- Solo Play points are for in-app progression only in the first release.
- Repeated-play limits should be configurable to reduce automated farming.
Points ledger
Maintain an append-only transaction record for every award or reversal. Never allow the client to submit an arbitrary new balance.
Suggested Firebase data model
users/{userId}
  displayName
  emailVerified
  accountStatus
  createdAt
  updatedAt

puzzleLibrary/{puzzleId}
  title
  category
  difficulty
  storagePath
  thumbnailPath
  isPublished
  uploadedByAdminId
  licenceType
  attribution
  createdAt
  updatedAt

leagues/{leagueId}
  leagueCode
  hostUserId
  status
  puzzleId
  gridSize
  pointsScheduleId
  scheduledStartAt
  createdAt

leagues/{leagueId}/players/{userId}
  displayName
  joinedAt
  readyStatus
  participationStatus

games/{gameId}
  leagueId
  puzzleId
  gridSize
  shuffleAlgorithmVersion
  startingBoard
  status
  officialStartAt
  deadlineAt
  createdAt

games/{gameId}/results/{userId}
  completionStatus
  serverReceivedAt
  submittedMoveSequence
  moveCount
  validatedCompletionTimeMs
  validationStatus
  rank
  pointsAwarded

soloGames/{gameId}
  userId
  gridSize
  shuffleAlgorithmVersion
  startingBoard
  status
  resultReceivedAt
  moveCount
  validationStatus
  pointsAwarded

pointsAccounts/{userId}
  totalEarned
  totalAdjusted
  availableInAppPoints
  updatedAt

pointsLedger/{transactionId}
  userId
  gameId
  mode
  transactionType
  pointsDelta
  reason
  idempotencyKey
  createdAt

adminAuditLogs/{logId}
  adminUserId
  action
  targetId
  createdAt
The pointsAccounts collection is an in-app score/progression record only. It is not a cash wallet or redeemable balance in the first release.
Suggested Cloud Functions
- getUserProfile: return the signed-in player's saved username.
- setUsername: validate and reserve a unique player username.
- createLeague: create a league and generate a unique six-digit code.
- joinLeague: validate code, status and membership limits.
- publishPuzzle: Global Admin-only image-library publishing.
- scheduleGame: freeze the puzzle, grid size, points schedule and server start time.
- startGame: set official server-controlled game state.
- submitLeagueResult: accept and validate a player's league result.
- submitSoloResult: validate a Solo Play result and calculate in-app points.
- awardPoints: create a unique points-ledger transaction and update the account atomically.
- updateLeaderboard: compute rankings from validated results.
- finishGame: close the game and publish final results.
- deleteAccount: process account and associated data deletion according to the retention policy.
Important technical rules
Puzzle correctness
- Shuffle must always produce a solvable sliding puzzle.
- Prefer generating a canonical starting-board permutation on the backend for league games.
- Store the shuffle algorithm version and starting board so every client uses exactly the same configuration.
- Validate submitted moves against legal tile transitions and confirm the final board is solved.
- For Solo Play, generate and validate the local puzzle using the same versioned puzzle engine.
Timing and offline behaviour
- Official league start time comes from Cloud Functions/server time, not the player's device clock.
- Preload the approved image and puzzle configuration before the countdown.
- Tile movement and rendering run locally for smooth interaction.
- A client-reported completion time is not fully trustworthy, especially when the device is offline.
- For ranked league results, require a timely server submission or mark delayed/offline results as pending/unranked until the backend can assess them. Clearly define disconnect handling before launch.
- Offline Solo Play can be supported, but results synced later should not be treated as fully time-verified competitive rankings.
Image processing
- Resize and compress Global Admin library images before upload.
- Store a thumbnail and a game-resolution image.
- Use stable puzzle IDs and Storage paths rather than writing image binaries into Firestore.
- Do not upload Solo Play personal images to Firebase in the first release.
Security
- Use Firebase App Check.
- Enforce Firestore Security Rules and Storage Rules.
- Use Firebase custom claims or an equivalent secure role mechanism for Global Admin permissions.
- Only Global Admin can write to the published puzzle library and its Storage paths.
- League hosts can read the published catalogue and write only permitted league settings before the game locks.
- Players cannot write points balances, official start times, validated results or leaderboard ranks directly.
- Use Cloud Functions and Firestore transactions for result validation, points awards and idempotency.
- Apply rate limits to league-code attempts, joins and result submissions.
Privacy and publishing considerations
- The app is not designed for children; declare the actual target age groups accurately in Google Play Console and complete the content-rating questionnaire honestly.
- Publish a privacy policy and terms of use.
- Provide an in-app account deletion path and the required external deletion resource.
- Explain what account, game, analytics and advertising data is collected and why.
- Use the operating-system photo picker for personal Solo Play images wherever possible; do not request broad photo-library access without a genuine need.
- Obtain and retain permission/licensing evidence for every Global Admin-published image.
- Complete Google Play ads declarations and applicable AdMob consent/privacy requirements.
- Do not advertise points as cash-equivalent or redeemable in the first release.
- Reassess laws, tax and store policies before adding any voucher, gift-card, cash or other external-value redemption feature.
Cost approach
- No separate application server will be maintained.
- Firebase can be started on an eligible plan, but usage, billing limits and required paid features must be reviewed before launch.
- Cloud Functions, Storage, Firestore reads/writes, authentication, messaging and bandwidth can generate charges as usage grows.
- AdMob integration is for displaying advertisements only; no in-app financial feature is provided.
- Google Play and Apple developer registration fees and account requirements must be checked at release time.
Planned development phases
Phase 1: Local puzzle prototype
- Personal image selection through system photo picker
- Local image processing and slicing
- Solvable shuffle
- Tile movement
- Timer and move counter
- Solo result screen
Phase 2: Firebase and Global Admin image library
- Authentication and guest-account upgrade
- Firebase project setup and security rules
- Global Admin roles and protected admin portal
- Admin image upload, compression, metadata and publishing
- Host catalogue browsing and image selection
Phase 3: Multiplayer foundation
- Create and join league
- Six-digit league code
- League lobby and ready status
- Host controls
- League points schedule selection and locking
- Firestore data model
Phase 4: Competition system
- Backend-controlled synchronized start
- Canonical solvable puzzle configuration
- Secure result submission and validation
- Live/final leaderboard
- Points ledger and awards
- Rematch
- Disconnect and delayed-submission handling
Phase 5: Advertising and release
- AdMob banner and interstitial integration
- Privacy/advertising consent flow as applicable
- Analytics and crash reporting
- Security, performance and device testing
- Google Play and Apple App Store preparation
Official implementation references
- Google Play Developer Program Policies: https://support.google.com/googleplay/android-developer/answer/18265346
- Google Play target audience and app content: https://support.google.com/googleplay/android-developer/answer/9867159
- AdMob banner ad guidance: https://support.google.com/admob/answer/6128877
- AdMob discouraged banner implementations: https://support.google.com/admob/answer/6275345
- AdMob interstitial guidance: https://support.google.com/admob/answer/6066980
- AdMob recommended interstitial implementations: https://support.google.com/admob/answer/6201350
- Flutter Google Mobile Ads setup: https://developers.google.com/admob/flutter/quick-start
- Android photo picker and permission minimisation: https://developer.android.com/privacy-and-security/minimize-permission-requests
- Apple Photos picker: https://developer.apple.com/documentation/PhotosUI/PHPickerViewController
