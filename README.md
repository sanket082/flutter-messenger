# Ripple

A simple Flutter web messenger with a local Node.js API. Register with a unique username and password, then search for another username to start a one-to-one conversation.

## Android test APK

In GitHub Actions, open **Portable Android APK**, choose a successful run and download **Ripple-Android**. Extract `Ripple.apk`. It bundles the Flutter web release in Android System WebView for Android 8.0 or later. Use an up-to-date WebView. The Node API, database and uploaded media stay on the server. The app does not need a separate Flutter web server.

For a USB test on Windows, start `node server/api.mjs` in the project folder after installing dependencies. Use the default `WEB_ORIGIN` of `http://localhost:7357`. Connect an Android phone with USB debugging enabled and authorize your PC. In PowerShell, from the folder containing the extracted APK, run:

```powershell
$adb = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"
& $adb install .\Ripple.apk
& $adb reverse tcp:8787 tcp:8787
```

Open Ripple and choose **Connect** with the default address. Repeat the reverse command after reconnecting. For independent use without USB, enter a trusted HTTPS API base URL including any API path. Its server must allow the app origin `http://localhost:7357` for HTTP and WebSocket requests. The app serves this origin internally from bundled assets. The current API allows a single origin. Press Android Back to change servers. Sign out before switching servers on a shared device.

Use **My profile → Back up chat key** on your original browser before switching. Restore it in the app after signing in. Back up newly created keys before uninstalling.

### Android notifications

Update and restart the Node API for new message and attachment alerts. After signing in with your chat key unlocked, select **Enable** and allow notifications when Android prompts. Press Android Back and select **Notifications** to change this later. Android system settings let you silence the messages and calls channels separately.

Press Home to minimize Ripple. While connected, Ripple shows a low-priority connection status and sends private alerts for new messages, attachments, incoming calls and missed calls. Tap to reopen Ripple. Answer or decline in the app. Foreground use suppresses these alerts. Notification text excludes senders and message contents.

Live alerts use the authenticated socket and a foreground messaging service. Sign-out, **Back → Exit**, removing the task or force-stopping the app stops delivery. Android power management, a disconnected USB tunnel or loss of network can interrupt delivery. There is no offline push or replay. Messages and call history remain available when you reconnect.

The build uses JDK 17, Android platform and build tools 35, and Flutter stable. See `.github/workflows/apk.yml` and `portable/build.sh`. CI generates a disposable test signing key per build. Future test builds signed with another key require uninstalling the previous build, which removes its local data. For repeatable upgrades, build privately with a stable single-key keystore via `RIPPLE_KEYSTORE` and `RIPPLE_PASSWORD`, and increase the manifest version code. Keep credentials out of Git.

## Staying signed in

Sign in once after deploying the updated API and web app. Reopening the same site in the same browser profile restores your account and previously unlocked chats. The app validates the session with the API first. Choose **Retry** if the server is temporarily offline. Each browser profile remembers one login per API endpoint. Use separate profiles to test two accounts. Use the same hostname and port on each visit.

Ripple uses IndexedDB and a non-exportable Web Crypto key to encrypt the session token and unlocked chat key locally. It does not save your password. Anyone with access to that profile or code running on this site can use the session. Only stay signed in on trusted devices. **Sign out** removes the saved login and revokes the server session when online. Other devices keep their own sessions. Account deletion invalidates all sessions. Clearing browser data or closing a private session can remove local keys. Save your chat key backup first.

## Stories

Open **My profile → Add story**, choose a photo (JPEG, PNG or WebP up to 8 MiB) or video (MP4 or WebM up to 25 MiB), and optionally add a caption. Select up to 500 people from existing chats with registered keys. The selection starts empty. **Post for me only** keeps it private. Repeat to add more items, each with its own audience and 24-hour lifetime.

Open a story circle above the inbox to watch. A colored ring marks unseen items. Photos advance after six seconds and videos start muted when the browser permits it. Use the arrows to navigate. Open **My story** to see who viewed each item or delete it early. Opening a story sends a view receipt to the author. Blocking in either direction removes access to previous stories, even after unblocking.

Deploy both the API and web build together. Startup adds the stories and story_access tables automatically. The browser encrypts the media and caption with a fresh key and wraps that key separately for each viewer and the author. The API sees membership, times, sizes and view receipts. Stories use the same device backup and contact verification as chat. The server rejects expired reads immediately and removes expired rows on startup and every minute. Account deletion also removes the author's stories and the account's access records. Expiration cannot erase screenshots, downloaded copies or database backups.

## End-to-end encryption

Deploy the updated API and web app together over HTTPS (localhost works for development). Sign in on each account to register its public key. Sending stays disabled until both accounts have keys. Older clients cannot send plaintext messages to this API.

1. **Save a backup immediately.** In **My profile → Back up chat key**, copy the password-protected string into a password manager. Keep it private. Never paste it into chat or send it to the server.
2. **On another browser**, sign in, open **My profile → Restore chat key** and enter that backup and your account password. The browser decrypts it locally. Each browser profile and site origin has separate storage. Losing all browser copies and the backup permanently locks you out of encrypted chats. There is no server reset or recovery.
3. **Verify your contact.** Tap the lock in a chat. Compare the entire safety number in person or over a trusted call before sending sensitive information. The app remembers the first public key for that contact in this browser and blocks sending if it changes. Verify again after restoring on a new device.

New texts, captions, filenames and file contents are encrypted in the sending browser. The inbox shows a generic preview. Open the conversation to read messages. Older messages and files remain readable and unencrypted. Sign-out clears the active key from the app and leaves the password-wrapped key in browser storage. Account deletion removes it from the current browser. Clear site data separately on other devices.

### Security limits

- The API sees accounts, profile pictures, participants, timestamps, attachment presence, sizes, and network metadata. Login still sends the password to the API over HTTPS. The key backup must stay off the server. Use strong unique passwords.
- The client uses the Dart cryptography package. It derives a conversation key with X25519 and HKDF-SHA256 and uses AES-256-GCM with random 96-bit nonces and sender/recipient context. Each attachment has a separate random key inside its encrypted message. Browser key backups use PBKDF2-HMAC-SHA256 (600,000 iterations, random salt) and AES-256-GCM.
- Static keys do not provide forward secrecy. A compromised private key can expose earlier conversations. There is no replay protection against a malicious relay, and first contact requires independent verification. A compromised browser or host serving modified web code can access plaintext. This implementation has not received an independent security audit.

## Voice and video calls

After pulling the update, run `npm.cmd ci --ignore-scripts` on Windows or `npm ci --ignore-scripts` on Linux/macOS from the project root. Restart the API and reload the updated Flutter web app on both sides. Do not clear site data without backing up your chat key.

1. Sign in on two devices or browser profiles with different accounts. Both users must have their chat keys unlocked. Open a conversation and select the phone or video camera in its toolbar.
2. The recipient can accept or decline from any screen while the web app is open. A ringtone plays if the browser allows it. The app requests permission to use the microphone and, for video, the camera only after acceptance. Use HTTPS or localhost.
3. During the call, mute or unmute, turn the camera off or on, switch cameras if available, or hang up. Use **Play sound** if the browser blocked autoplay. Switching cameras requires a second accessible camera.
4. Open **Calls** in the inbox toolbar for the 100 most recent calls and their durations. Select an entry to open its chat. A badge counts unseen missed calls, including calls received offline. Browser calls require the site to stay open. See Android notifications for the APK.
5. Blocking prevents calls in both directions. A call rings for 30 seconds. Each user can participate in one call at a time. Signing out of the calling tab, losing the signaling connection or deleting an account ends the call. Deletion also removes associated call records.

### Network setup

Signaling uses a WebSocket at `/calls/socket` under the API URL. For example, `https://chat.example.com/api` needs WebSocket upgrades forwarded from `/api/calls/socket` to `/calls/socket`. Use the same API process and port 8787. Set `WEB_ORIGIN` to the exact website origin with no trailing slash. The call registry lives in one Node.js process.

Local tests use direct WebRTC connections. For callers on different networks, configure your own STUN and TURN service. TURN relays media when direct connections fail. An HTTPS reverse proxy for the app does not provide TURN. Set these environment variables on the **API server only**. Example for PowerShell with Coturn shared-secret authentication:

```powershell
$env:STUN_URL = "stun:turn.example.com:3478"
$env:TURN_URLS = "turn:turn.example.com:3478?transport=udp,turns:turn.example.com:5349?transport=tcp"
$env:TURN_SECRET = "replace-with-your-coturn-shared-secret"
node .\server\api.mjs
```

Use a private service environment file in production. The API issues temporary TURN credentials on acceptance. Keep the shared secret out of Git and the Flutter build. The relay must be reachable on its configured ports. Android Emulator users can reverse ports 7357 and 8787 with ADB to load the app and signaling, but the WebRTC media path still needs direct connectivity or a reachable TURN server.

### Privacy and verification

The browser handles WebRTC media encryption. Ripple authenticates and encrypts invitations, acceptance challenges, session descriptions including DTLS fingerprints, and ICE candidates using the pinned chat keys. Compare the safety number using the lock icon before making sensitive calls. The API sees call participants, type, status and timing. SQLite stores call metadata only. Ripple does not record audio or video. Direct connections can expose network addresses to the other participant.

### Browser test

CI compiles a test-only Dart entry point and uses two Chrome profiles with simulated devices. It verifies connected peer connections, received audio, decoded video, mute, camera toggling, track cleanup, decline and history. The test requires Chrome, Python with Playwright and a free local port 7357. It runs against an in-memory database.

## Run locally

### Windows (PowerShell)

These steps run Ripple in Chrome on Windows. Install Git for Windows, Node.js 24.2 or later, Google Chrome and the Flutter stable SDK. Add the Flutter SDK's `bin` folder to your user `Path`, then open a new PowerShell window.

**1. Check your tools.** Confirm that Chrome appears in the device list.

```powershell
git --version
node --version
flutter --version
flutter devices
```

If PowerShell cannot find a command, check your `Path` and reopen PowerShell. If Chrome is missing, run `flutter doctor -v` and check the Chrome section.

**2. Start the API in the first PowerShell window.** Sign in to GitHub if prompted to access the private repository. Clone only on the first run.

```powershell
Set-Location $HOME
git clone https://github.com/sanket082/flutter-messenger.git
Set-Location "$HOME\flutter-messenger"
npm.cmd ci --ignore-scripts
node .\server\api.mjs
```

Leave this window running. You should see `Ripple API on http://127.0.0.1:8787`.

**3. Start Flutter in a second PowerShell window.**

```powershell
Set-Location "$HOME\flutter-messenger"
flutter pub get
flutter run -d chrome --web-hostname localhost --web-port 7357
```

Chrome should open at http://localhost:7357. Keep this hostname and port so the app matches the API's allowed web origin. If you cloned elsewhere, use that project folder in both windows.

To stop Ripple, press `q` in the Flutter window and `Ctrl+C` in the API window.

### macOS and Linux

Install Flutter stable (Dart 3.5 or later), Chrome and Node.js 24.2+.
From a terminal on macOS or Linux run

```sh
git clone https://github.com/sanket082/flutter-messenger.git
cd flutter-messenger
npm ci --ignore-scripts
node server/api.mjs
```

Leave the API running. In another terminal in the same project directory run

```sh
flutter pub get
flutter run -d chrome --web-hostname localhost --web-port 7357
```

### Try messaging on any platform

Open http://localhost:7357 in a second tab. Select **New to Ripple? Sign up** in each tab and register two different usernames. Search for the other username (with or without @), select the result, send a message and reply in the other tab. Use **Load earlier messages** to page back through longer chats.

## How it works

- Usernames are case-insensitive and use 3–24 ASCII letters, digits or underscores. Prefix search returns up to 25 other users. Sign in with your username and password. Existing accounts can also sign in with their original email address. New accounts do not store an email address.
- The API stores accounts, messages and session records in `ripple.sqlite` in the current working directory. Install the WebSocket dependency with npm ci. Local calls need no cloud project.
- Open chats poll every two seconds. The inbox polls every three seconds when search is empty. History loads in pages of 50.
- Passwords use salted scrypt hashes. A saved browser session stays valid until sign-out, account deletion or server revocation. Older clients and unsaved sessions keep their 24-hour limit.
- The server listens on 127.0.0.1:8787. To use different endpoints set the server's `WEB_ORIGIN` environment variable to the exact Flutter web origin and pass `--dart-define=API_URL=https://your-api.example.org` to Flutter, without a trailing slash.

## Checks

```sh
npm test
flutter analyze
flutter test
flutter build web
```

The API test uses a temporary in-memory database. It covers registration, duplicate accounts, login, username search, spoofed sender input, two-way chat, pagination, third-party isolation and logout. The widget test covers registration and chat controls. The relay integration test starts Node.js and inspects a temporary SQLite database. Run `flutter test --platform chrome test/secure_chat_test.dart` for browser crypto checks.

## Scope

This is a local development project. It includes a Flutter web runner and an Android test package. There is no password recovery or push notification service. The SQLite file contains account metadata and any pre-upgrade plaintext history. Keep it private. Before a public deployment, add HTTPS, abuse controls and database backups.

## Private media storage and upgrades

The API stores files in `ripple.sqlite.media` beside `ripple.sqlite` by default. The `attachments`, `avatars` and `stories` tables contain relative `path` and `bytes` columns. Random .bin filenames keep original names out of the filesystem. Chat attachments and stories retain their encryption. Avatars and older unencrypted uploads remain readable on disk. Keep this directory private and outside the web server's document root. Only the API should serve these files.

**Before upgrading on Windows**, stop the API, close database editors, and run these commands in the existing project directory. The backup command below is for an existing SQLite installation before its first media migration.

```powershell
if (!(Test-Path .\ripple.sqlite)) { throw 'Locate your existing database first.' }
node -e "const {DatabaseSync,backup}=require('node:sqlite'); const db=new DatabaseSync('ripple.sqlite',{readOnly:true}); backup(db,'ripple.sqlite.before-media-'+Date.now()).then(()=>console.log('Backup complete')).finally(()=>db.close())"
if ($LASTEXITCODE -ne 0) { throw 'Backup failed' }
git pull --ff-only
npm.cmd ci --ignore-scripts
node .\server\api.mjs
```

The first startup copies and verifies existing media, including archived attachments and avatars, before dropping each table's binary column. Allow space for the copies and SQLite's temporary journal. Migration can take time. If interrupted, keep the same database and media folder and restart. Completed tables stay migrated. SQLite may retain free pages, so its file size may initially look unchanged.

To use an external SSD, set `$env:MEDIA_DIR = 'D:\RippleMedia'` in PowerShell or `export MEDIA_DIR=/mnt/ssd/ripple-media` on Linux **before starting the API**. Use a dedicated directory per database and one API process. Set the same location every time. To move it later, stop the API and copy the entire existing folder, including the hidden `.ripple-store` marker, before changing the setting. Startup checks that the marker matches the database.

**After upgrading**, stop the API and back up the SQLite database, its WAL and SHM files if present, and the full matching media directory together. Restore them as a set. Do not rely on a database-only backup. Replacing or removing an avatar, deleting an account or story, and story expiration queue the related files for removal after the database change succeeds. Failed removals retry every minute and on restart.

## Photos, videos and documents

Open a chat, select **Attach image, video or document**, choose a file, and optionally add a caption. Press **Send** to upload. Use **Remove attachment** to cancel before sending.

- Send one JPEG, PNG or WebP image up to 8 MiB, or one MP4 or WebM video up to 25 MiB. Tap an image to zoom. Select **Open video** to download it and use the browser's playback controls. Playback depends on browser codec support. The server does not transcode or strip metadata.
- Uploads use authenticated multipart requests. Only the two participants can fetch an attachment by message ID. Chat polling returns metadata, and the app fetches images as they appear and videos on demand.
- Deploy the updated API and Flutter build together. The API creates the attachments table in the existing SQLite database on startup. Keep the same database working directory. Allow at least 26 MiB per request through any reverse proxy.
- The server saves encrypted chat files on disk. Back up the database and media folder together, monitor available disk space and set storage quotas before opening registration to the public. The server enforces an overall ciphertext size limit. It cannot scan or validate encrypted file contents.

- Documents support PDF, Word (.docx), Excel (.xlsx), PowerPoint (.pptx), and UTF-8 TXT or CSV up to 15 MiB each. Select the file, add an optional caption and press **Send**. Select **Download** in the conversation to save a copy. Filenames are sanitized. Format checks do not scan for malware. Only open files from people you trust.

## Profile pictures and blocking

Select your initial or picture in the inbox toolbar to open **My profile**. Choose **Upload picture** or **Change picture**, preview the square crop and select **Save picture**. JPEG, PNG and WebP files up to 8 MiB are supported. The app sends a 320 × 320 PNG. Signed-in users can see pictures in search, the inbox and chats. Choose **Remove picture** to restore your initial.

Open a chat, select **Block user** in the toolbar and confirm. Both people retain the chat history and earlier downloads. Neither can send new messages or attachments or see the other's picture while a block is active. Usernames remain searchable. Unblock from the conversation or under **My profile → Blocked users**. If both users blocked each other, both must unblock before messaging resumes.

Back up the database before upgrading. The API makes the email column optional while preserving existing accounts. It adds the avatars and blocks tables and a nullable filename column to attachments automatically. Deploy the API and rebuilt web client together.

## Delete your account

Open **My profile → Delete account**, enter your current password and select **Delete permanently**. Cancel to keep the account unchanged.

Deletion signs you out on every device. It removes your login, profile picture, blocks and all conversations involving you, including messages and attachments from both participants. The database removes both sent and received messages, attachments, public keys, sessions, profile pictures and block entries from active and associated recovery tables in a single transaction. A database failure rolls back the deletion. After commit, the API removes the associated files and retries failed removals. Other conversations are unaffected. The server keeps a hash of the retired username to prevent reuse. This action cannot be undone in the app. Existing backups and copies people have downloaded can still contain data.

## Windows startup error during the email migration

If an earlier build reports “Invalid account references”, stop the API and close any database editor. In PowerShell, open the folder where you normally start the API. Confirm you see the existing database before proceeding. These commands assume it is in the repository root.

```powershell
Set-Location "$HOME\flutter-messenger"
node -e "const db=new (require('node:sqlite').DatabaseSync)('ripple.sqlite',{readOnly:true}); console.table(db.prepare('PRAGMA foreign_key_check').all().slice(0,20)); db.close()"
node -e "const {DatabaseSync,backup}=require('node:sqlite'); const db=new DatabaseSync('ripple.sqlite',{readOnly:true}); const file='ripple.sqlite.backup-'+Date.now(); backup(db,file).then(()=>console.log('Saved',file)).finally(()=>db.close())"
```

After the backup succeeds, run `git pull --ff-only`, `npm.cmd ci --ignore-scripts` and `node .\server\api.mjs`. Keep the backup private. Do not remove the database, WAL or SHM files.

The legacy upgrade moves records with missing parents into private SQLite tables named `recovery_sessions`, `recovery_messages`, `recovery_attachments`, `recovery_blocks`, `recovery_avatars` or `recovery_identities` as needed. This includes files belonging to a disconnected message. Recovery records are hidden from the app. Account deletion also clears matching recovery records and the files linked to those recovered messages. Files with no parent message cannot be attributed to a user by ID alone and require separate review. The startup log lists counts only. If an unexpected relationship is broken or an archive name is already occupied, the transaction rolls back instead of overwriting anything.
