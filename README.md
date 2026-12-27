# Offline Ticket Sync (MVP)

A Flutter MVP for two ticket sellers on the same Wi-Fi network. One device hosts the local counter server; the other joins using the host's local IP address. Ticket sales are serialized by the host and broadcast to connected sellers over WebSockets.

## MVP features
- Create a counter on one device
- Join from another device using host IP and port `4040`
- Live available/sold ticket counts
- Server-authoritative sales with overselling protection
- Recent sales list
- No internet/cloud backend required (same reachable LAN required)

## Run locally
1. Install Flutter stable and platform tooling.
2. Run `flutter create --platforms=android,ios --project-name offline_sync .` once to generate native runner scaffolding.
3. Run `flutter pub get`.
4. Run `flutter run` on two physical devices connected to the same Wi-Fi.
5. On device 1 choose **Create counter**. Share the displayed IP address and port `4040`.
6. On device 2 choose **Join counter**, enter the host IP, and connect.

Keep the host app open while using the MVP. iOS may require accepting the Local Network permission. Router/client isolation must be disabled for devices to communicate.

## Build Android APK
```bash
flutter pub get
flutter build apk --release
```

APK output: `build/app/outputs/flutter-apk/app-release.apk`.

## Scope and limitations
This is a local-network MVP, not a production ticketing system. The host device is the source of truth and must remain running in the foreground. If the host stops, new sales cannot be accepted until it is restarted. The joining device must reconnect manually after a dropped connection. No authentication, encryption, cloud backup, automatic discovery, or offline sale queue is included.
