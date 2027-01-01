# Lossless Transfer

Flutter app for Windows and Android that streams files between devices over the
local network and verifies each one with SHA-256.

## Setup

Needs Flutter 3.44 or newer.

1. Create the platform folders in a new, empty location:

       flutter create --org com.example --platforms=android,windows lossless_transfer

2. Copy `pubspec.yaml`, `lib/`, `test/` and
   `android/app/src/main/AndroidManifest.xml` from this package over it.
   Delete the generated `test/widget_test.dart`.
3. In `android/app/build.gradle.kts`, set `compileSdk = 37`.
4. Run:

       flutter pub get
       flutter analyze
       flutter test
       flutter run -d windows
       flutter run -d <android-device-id>      (see: flutter devices)

Release builds: `flutter build windows` (ship the whole
`build/windows/x64/runner/Release` folder) and `flutter build apk --release`.
The generated project signs release APKs with the debug key; set up your own
signing key before distributing.

## Windows

- Install Visual Studio with the "Desktop development with C++" workload.
- Turn on Developer Mode (`start ms-settings:developers`) for plugin symlinks.
- When Windows Firewall asks on first start, allow the app on Private networks.
- Set the hotspot or USB connection to Private: Settings > Network & internet >
  Wi-Fi (or Ethernet) > the connection > Network profile type > Private.
- If no prompt appeared, add rules in an administrator PowerShell:

      New-NetFirewallRule -DisplayName "Lossless Transfer" -Direction Inbound -Protocol TCP -LocalPort 8080 -Action Allow -Profile Private
      New-NetFirewallRule -DisplayName "Lossless Transfer discovery" -Direction Inbound -Protocol UDP -LocalPort 8081 -Action Allow -Profile Private

## Android

- On first use, grant local network access and "All files access".
- Choose a folder in internal storage, for example a new folder in Download.
- Keep the app in the foreground with the screen on during transfers. There is
  no background service, so Android may pause or stop a transfer.
- Google Play restricts `MANAGE_EXTERNAL_STORAGE`; installing the APK directly
  is unaffected.

## Connecting

Start the receiver on one device, then type its IP on the other and send.

| Mode | Steps | IP to type |
|---|---|---|
| Same Wi-Fi | Join both to one network (not a guest network that isolates clients) | Shown on the receiver |
| Phone hotspot | Turn on the hotspot, connect the laptop | Shown on the receiver. To send to the phone, the laptop's default gateway (`ipconfig`) also works |
| USB tethering | Plug in, then enable USB tethering on the phone | The receiver's address marked USB |
| ADB, laptop to phone | `adb forward tcp:18080 tcp:8080` | `127.0.0.1:18080` on the laptop |
| ADB, phone to laptop | `adb reverse tcp:8080 tcp:8080` | `127.0.0.1` on the phone |

ADB needs USB debugging enabled. Hotspot addresses vary by phone, so do not
assume `192.168.43.1`. The connection type label is a best guess from interface
names and addresses.

## What "Verified Lossless" means

The sender hashes the file, the receiver hashes what it writes, and the file is
kept only if they match. Uploads go to a temporary `.part` file first.

The comparison covers the bytes the app was given. Android can remove location
data from photos before an app sees them. If GPS data matters, pick the photo
through the file browser view (not a gallery or Photos view) and check one
received file. Android also copies picked files into app cache before sending,
so you need that much free space on the phone.

The file's modified time is restored where the system allows. Other filesystem
attributes are not transferred.

## Security

Traffic is plain HTTP and is not encrypted. The PIN stops casual uploads but can
be sniffed or guessed (there is no attempt limit). Use networks you trust, and
stop the receiver when you finish.
