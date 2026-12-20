# Ripple

A simple Flutter web messenger with a local Node.js API. Register with an email address, password and unique username, confirm the email address, then search for another username to start a one-to-one conversation.

## Email confirmation

Select **Send code**, enter the six-digit code in the same tab and choose **Confirm and sign in**. A new account becomes searchable only after confirmation. Existing accounts keep their original login. Codes expire after ten minutes or five failed attempts. Request a replacement after 60 seconds. A successful resend invalidates the previous code. Reloading the page or restarting the API requires starting sign-up again.

### Configure real email on Windows, Linux or Raspberry Pi

1. [Verify your sending domain in Resend](https://resend.com/docs/dashboard/domains/introduction) and create a sending API key for that domain.
2. In the project root create a private file named `.env` containing the following settings. Replace both placeholders. Keep credentials on the API server, outside any web root, out of Git and out of Flutter builds.

```dotenv
RESEND_API_KEY=replace_with_your_sending_key
EMAIL_FROM=Ripple <confirm@yourdomain.com>
```

3. Run `node --env-file=.env server/api.mjs` from the project root instead of the local test command below. No npm packages are required. If delivery is unavailable, new registrations stop until email is configured. The API does not return codes to the browser.
4. For the Raspberry Pi service, deploy **both** `server/api.mjs` and `server/mail.mjs` together. Put the settings in a root-owned file at `/etc/ripple.env` with permissions `0600`. Add these lines to the service's `[Service]` section, replacing the example origin with your actual HTTPS site.

```ini
EnvironmentFile=/etc/ripple.env
Environment=NODE_ENV=production
Environment=WEB_ORIGIN=https://chat.yourdomain.com
```

Run `sudo systemctl daemon-reload` and `sudo systemctl restart ripple`. Rebuild and publish the Flutter client with the updated API at the same time. For a single-domain reverse proxy use `flutter build web --dart-define=API_URL=https://chat.yourdomain.com/api`. Pending registrations are held in memory on one API instance. Confirmed accounts and chats remain in SQLite.

## Run locally

The commands below enable **local testing only**. Read the code in the API terminal. No email is sent in this mode. Never enable `RIPPLE_DEV_CODES` on a publicly accessible server. For actual delivery use the real email instructions above.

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
$env:RIPPLE_DEV_CODES = "1"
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
RIPPLE_DEV_CODES=1 node server/api.mjs
```

Leave the API running. In another terminal in the same project directory run

```sh
flutter pub get
flutter run -d chrome --web-hostname localhost --web-port 7357
```

### Try messaging on any platform

Open http://localhost:7357 in a second tab. Select **New to Ripple? Sign up** in each tab and register two different email addresses and usernames. Search for the other username (with or without @), select the result, send a message and reply in the other tab. Use **Load earlier messages** to page back through longer chats.

## How it works

- Usernames are case-insensitive and use 3–24 ASCII letters, digits or underscores. Prefix search returns up to 25 other users. Emails are excluded from search results.
- The API stores accounts, messages and session records in `ripple.sqlite` in the current working directory. No npm packages, API keys or cloud project are required.
- Open chats poll every two seconds. The inbox polls every three seconds when search is empty. History loads in pages of 50.
- Passwords use salted scrypt hashes. The client keeps its bearer token in memory, so reloading requires signing in again. Sessions expire after 24 hours. Sign out revokes the current session when the API is reachable.
- The server listens on 127.0.0.1:8787. To use different endpoints set the server's `WEB_ORIGIN` environment variable to the exact Flutter web origin and pass `--dart-define=API_URL=https://your-api.example.org` to Flutter, without a trailing slash.

## Checks

```sh
node --test server/*.test.mjs
flutter analyze
flutter test
flutter build web
```

The API test uses a temporary in-memory database. It covers registration, duplicate accounts, login, username search, spoofed sender input, two-way chat, pagination, third-party isolation and logout. The tests also cover code expiry, failed attempts, resend, replay, mail errors and the Flutter registration-to-chat flow with a mock API.

## Scope

This is a local development project. Only the web runner is included. New sign-ups require email confirmation when using real delivery. There is no password recovery, push notification service or end-to-end encryption. The SQLite file contains message text. Keep it private. Before a public deployment, add HTTPS, abuse controls and database backups.
