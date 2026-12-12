# Twin Penguin Rush — online room server

`relay.dart` is the server for **Play with a friend**. One player taps
**CREATE ROOM** and gets a 5-letter code. The friend taps **JOIN ROOM** and types
the code. The host picks the map and taps **START RACE**. Each phone controls
its own penguin: the host is the cyan (left) penguin, the friend is the orange
(right) one.

The server only creates rooms and passes small messages between the two
phones. Both phones run the same race from a shared random seed and a
synchronised clock, so the server never simulates anything. One small server
can host thousands of rooms. It uses only Dart's built-in libraries.

## Run it on this PC (testing / same Wi-Fi)

```
dart run server/relay.dart          # listens on port 8787
```

* Phones on the **same Wi-Fi** as the PC: on the room screen tap **SERVER** and
  enter `ws://<PC Wi-Fi IP>:8787` (for example `ws://10.135.141.226:8787`).
  Windows may ask to allow Dart through the firewall: allow it for private networks.
* A phone on USB: run `adb reverse tcp:8787 tcp:8787` and keep the default
  `ws://127.0.0.1:8787`.

## Put it online (play from anywhere)

Any host that runs a Docker container or a Dart program works. Use **wss://**
(TLS) in the app when the host gives you https.

* **Render.com / Railway / Fly.io:** create a new web service from this
  `server/` folder. The included `Dockerfile` builds a small native binary. The
  service reads `$PORT` automatically.
* **Any VPS:** `dart compile exe server/relay.dart -o relay`, then run `./relay`
  (put it behind a reverse proxy such as Caddy or nginx for TLS).

Then point the app at it, either:

* **at build time:**
  `flutter build apk --release --dart-define=TPR_RELAY_URL=wss://your-server.example.com`
* **or in the app:** room screen → **SERVER** → type the address. It is saved on the phone.

A plain `GET /` on the server answers `Twin Penguin Rush relay OK (N rooms)`,
which you can use as a health check.

## Protocol (for reference)

JSON over WebSocket. Client → server: `create`, `join {code}`, `leave`,
`ping {c}`. Server → client: `created {code}`, `joined {code}`, `peer`,
`peerLeft {host?}`, `error {msg}`, `pong {c, s}`. Game messages are passed to
the other player unchanged: `start {seed, map, at}`, `in {s, a}`,
`crash`, `food {id, v}`, `pause {s}`, `pauseAck {s}`, `resume {at}`, `rematch`.

Limits: 4 KB per message, 400 messages per second per player. Rooms idle for
3 hours are removed.
