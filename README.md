# Ripple

A simple Flutter web messenger with a local Node.js API. Register with an email address, password and unique username, then search for another username to start a one-to-one conversation.

## Run locally

Install Flutter stable (Dart 3.5 or later), Chrome and Node.js 24.2+.
From a terminal on macOS or Linux run

```sh
git clone https://github.com/sanket082/flutter-messenger.git
cd flutter-messenger
node server/api.mjs
```

Leave the API running. In another terminal in the same project directory run

```sh
flutter pub get
flutter run -d chrome --web-hostname localhost --web-port 7357
```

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

The API test uses a temporary in-memory database. It covers registration, duplicate accounts, login, username search, spoofed sender input, two-way chat, pagination, third-party isolation and logout. The widget test switches between the sign-in and registration forms.

## Scope

This is a local development project. Only the web runner is included. Email addresses serve as login identifiers and are not verified. There is no password recovery, push notification service or end-to-end encryption. The SQLite file contains message text. Keep it private. Before a public deployment, add HTTPS, email verification, abuse controls and database backups.
