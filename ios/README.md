# SkiTAK iPhone app

A native app that joins a SkiTAK server as a TAK client, so its users appear
in the same live group as people on iTAK and ATAK.

What it does today:

- **Map** with a choice of base maps, plus pistes and lifts, slope angle and ski
  touring routes
- **3D**: a button raises the UK, and the mountains around Tignes and the Milky
  Way. The heights are in the app, so only the map pictures need a signal
- **Your group**, live, including people on iTAK and ATAK, and any SOS they send
- **Team chat and shared points**, to a team, its instructors or one person
  (admins can also write to everyone), working with iTAK,
  TAK Aware and the website. Points have the same
  icons in each. The last 7 days stay on the phone, to read without signal
- **Routes**: draw one by tapping the map or open a GPX file, and keep it to yourself,
  share it with people or teams, or make it public, which means everyone on your
  server. They stay on the phone, to see without signal, and export as GPX (needs the
  matching server)
- **Height and slope** of any point you tap, in France and in Piedmont, Italy
- **Avalanche bulletin** for the Italian side of the Milky Way, in English, with
  its dates. For Tignes and Val d'Isère it links to Météo-France for now
- **Measured snow depth** from official stations in each ski area, with the time of
  each reading
- **Mountain forecast**, with the new snow expected, for each ski area and any point you tap, at that height
- **Joins from an invite link**, tapped or pasted, and stores its own certificate in the Keychain
- **Shares position**, including with the screen locked, and can be paused
- **Queues without signal**: positions, messages and SOS are saved and sent on reconnecting, with their original times
- **SOS** to the group, with a clear "not sent yet" state until the server confirms it, and a cancel button
- **Get help**, behind the SOS button: call 112, and your position and height to read out, without signal
- **Clear someone's SOS** for everyone once they are OK: for instructors of their teams and admins (needs the matching server)
- **Guide dashboard**: a link that opens it in Safari, for administrators

- **A piste map in the app** for Tignes and the Milky Way, which shows wherever
  the others can't load

Other maps, a tapped point's height and other people's positions need a signal. The last
bulletin, snow readings and forecast for each ski area are kept. Maps saved for other areas, push-to-talk
and alerts pushed from the server are not built yet.

## Put it on your iPhone

You need a Mac with Xcode 16 or later, and an iPhone on iOS 17 or later. A free
Apple ID is enough to try it on your own phone. Sharing it through TestFlight
needs a paid Apple developer account.

1. Install [Homebrew](https://brew.sh) if the Mac doesn't have it. Then, in
   Terminal, download the code and open the project:

   ```bash
   brew install xcodegen
   git clone https://github.com/Sheer-elbow/SkiTAK.git
   cd SkiTAK/ios
   xcodegen generate
   open SkiTAK.xcodeproj
   ```

2. In Xcode, select the **SkiTAK** target, open **Signing & Capabilities** and
   choose your **Team**. If Xcode says the bundle identifier is taken, change
   `io.skitak.app` to something of your own.
3. Connect the iPhone, choose it at the top of the window, and press Run. The
   phone asks you to turn on Developer Mode, and to trust your Apple ID under
   Settings > General > VPN & Device Management, the first time.
4. On the SkiTAK dashboard's **Teams** page, press **Invite** beside your name in
   a team, then **Copy link**. The QR codes on the Clients page are for other TAK apps
   and don't work here.
5. Paste that `https://…/join/…` link into the app. Allow location access and
   keep Precise Location on.

An invite works once and lasts 24 hours. A phone that joins from the Teams page
keeps its access. One that joins with a session's invite loses it when the session
ends. The invite page's **Open in SkiTAK
App** button needs a server running the version of `join.py` in this repository;
pasting the link works with older servers too.

With a free Apple ID, Xcode has to reinstall the app every 7 days. To update it,
run `git pull` and `xcodegen generate` in `SkiTAK/ios`, then choose your Team again.

## Send it to TestFlight

Needs a paid Apple developer account, and Xcode 26 or later. Apple doesn't review
builds for internal testers (people added to your App Store Connect account).

1. In Xcode, choose your paid Team, and **Any iOS Device** at the top of the window.
2. Choose **Product > Archive**, then **Distribute App > TestFlight Internal Only**.
   The first time, Xcode offers to create the app in App Store Connect. Each
   upload needs a higher build number (`CURRENT_PROJECT_VERSION` in `project.yml`).
3. In [App Store Connect](https://appstoreconnect.apple.com/apps), open the app's
   **TestFlight** tab, make an internal group and add the build and the people.

`PrivacyInfo.xcprivacy` tells Apple what the app sends and why. Keep it in step
with what `CoTBuilder` puts in its events.

## How it fits together

| Part | Job |
|---|---|
| `App/AppModel` | Ties location, connection, chat and SOS together |
| `DeepLink/` | Reads invite links, confirms the server, fetches the certificate |
| `App/MapScreen` | The main screen: the map and everything on top of it |
| `Map/` | Map sources (`MapLayers`), the MapLibre view, height and slope (`Terrain`) |
| `Group/` | Reads other people's positions and SOS from the server's events |
| `Group/ShareStore` | Messages and shared points. Who gets them is up to the server (`server/skitak/sharing.py`) |
| `Group/RouteStore` | Routes. Who can see each one is up to the server (`server/skitak/routes.py`) |
| `Map/RouteLine` | Reads and writes GPX files, and shortens long ones. The website does the same (`dashboard/src/lib/routes.ts`) |
| `Location/` | GPS, which fixes to send (`SendPolicy`), CoT messages (`CoTBuilder`) |
| `Network/CoTClient` | TLS connection to port 8089, reconnecting, sending in order |
| `Network/EventQueue` | Unsent events, saved to disk; SOS first, then messages, neither ever dropped |

The map is drawn by [MapLibre Native](https://github.com/maplibre/maplibre-native),
which Xcode downloads the first time you open the project. Its layers match the
web dashboard's (`dashboard/src/components/map/mapLayers.ts`); change both
together. Heights come straight from IGN, France's mapping agency, and from
Regione Piemonte for Italy, with no key.

MapLibre Native can't draw 3D ground on iPhones yet. `Map/Map3DView` shows
MapLibre's web version instead, from files in `Resources/map3d`: `maplibre-gl.js`
and `.css` are copied from the version the dashboard uses, so copy them again when
that is updated. The page can reach only the map services and its own files. When
an iPhone release has 3D ground, both can go. The heights are in
`dashboard/public/heights`, shared with the website and made by
`ios/tools/map-heights.py`. Outside them, the ground is flat.

The avalanche bulletin comes straight from AINEVA, Italy's avalanche service, and
forecasts from Open-Meteo, which is free for non-commercial use. Neither needs a
key. Météo-France's bulletin does, and its open archive is a day late.

Snow depths are measured, not modelled: Météo-France's stations (Open Licence 2.0, one
file a year, remade each morning) and Arpa Piemonte's (CC BY 4.0, hourly). Neither
needs a key, and the app asks for fixed stations, so it doesn't send a position.

The piste map is a file in the app, drawn by `ios/tools/piste-map.py` from
OpenStreetMap's data and the heights above. It is as old as its last drawing, so
run that again each autumn.

Slope shading for the Milky Way (Via Lattea) area is a file in the app, made
from Piedmont's height survey by `ios/tools/italian-slopes.py`. The web dashboard
doesn't have it. Close to the border it overlaps the French layer, so colours
there look stronger.

The server takes a connection's identity from its first event, so the client
always sends a position (or a "no fix yet" event) before an SOS.

## Tests

CI builds the app for iPhone and runs the tests in the simulator on every pull
request. To run the connection tests yourself:

```bash
python3 ios/test-server.py /tmp/skitak-test &
TEST_RUNNER_SKITAK_TEST_PAYLOAD=/tmp/skitak-test/payload.json \
  xcodebuild test -project ios/SkiTAK.xcodeproj -scheme SkiTAK \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

Changes to the app also get a recorded walkthrough in the simulator: look for
**walkthrough** under Artifacts on the "iPhone app walkthrough" run.

Locked-screen tracking and battery use can only be checked on a real iPhone.

## Known limits

- Someone appears on the map when their phone next reports, which takes up to
  30 seconds after you join.
- New messages arrive only while the app is sharing or open. Any missed are
  collected when it next connects.
- iTAK and TAK Aware can't choose a team: what they send to All Chat Rooms goes
  to every team the sender is in.
- 3D uses more battery than the flat map, so the app always starts flat.
- A drawn route is straight lines between the points. It doesn't follow pistes.
- Slope is averaged over 25 m, so short steep steps can be missed.
- Without a signal, positions are kept all day. After about three hours of
  constant movement, every other one is dropped. They go out at 10 a second, the
  newest first. iTAK may show someone jump about until the old ones are sent.
- If iOS or the user closes the app, sharing stops until it is opened again.
