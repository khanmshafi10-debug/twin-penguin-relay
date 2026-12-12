// Twin Penguin Rush — online room relay.
//
// A tiny WebSocket server: one friend creates a room (gets a 5-letter code),
// the other joins with the code, and from then on the server just passes the
// game messages between the two phones. The game itself runs on both phones
// from a shared seed, so the server never simulates anything.
//
// Run:     dart run server/relay.dart [port]        (default 8787, or $PORT)
// Deploy:  see server/README.md (Dockerfile included). Uses only dart: libraries.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// Room codes avoid look-alike characters (no I, L, O, 0, 1).
const roomAlphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';

/// Message types the relay passes from one player to the other.
const forwardedTypes = {
  'in', 'crash', 'food', 'pause', 'pauseAck', 'resume', 'start', 'rematch', 'skin', 'bye',
};

class Room {
  final String code;
  WebSocket? host;
  WebSocket? guest;
  Object? hostSkin;
  DateTime touched = DateTime.now();

  Room(this.code);
}

class RelayServer {
  final Map<String, Room> rooms = {};
  final Map<WebSocket, Room> _roomOf = {};
  final Random _rng = Random.secure();
  HttpServer? _http;
  Timer? _sweeper;

  int get port => _http?.port ?? 0;

  Future<void> start({int port = 8787, InternetAddress? address}) async {
    if (address != null) {
      _http = await HttpServer.bind(address, port);
    } else {
      // Dual stack, so "localhost" works whether it means IPv4 or IPv6; hosts
      // without IPv6 (some containers) fall back to IPv4.
      try {
        _http = await HttpServer.bind(InternetAddress.anyIPv6, port, v6Only: false);
      } on SocketException {
        _http = await HttpServer.bind(InternetAddress.anyIPv4, port);
      }
    }
    _sweeper = Timer.periodic(const Duration(minutes: 5), (_) => sweep());
    _http!.listen(_onRequest, onError: (_) {});
  }

  Future<void> stop() async {
    _sweeper?.cancel();
    for (final r in rooms.values.toList()) {
      await r.host?.close();
      await r.guest?.close();
    }
    rooms.clear();
    _roomOf.clear();
    await _http?.close(force: true);
  }

  Future<void> _onRequest(HttpRequest req) async {
    try {
      if (WebSocketTransformer.isUpgradeRequest(req)) {
        final ws = await WebSocketTransformer.upgrade(req);
        ws.pingInterval = const Duration(seconds: 15);
        _serve(ws);
        return;
      }
      // Plain HTTP: health check for hosting platforms.
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.text
        ..write('Twin Penguin Rush relay OK (${rooms.length} rooms)');
      await req.response.close();
    } catch (_) {
      // A broken handshake must never take the server down.
    }
  }

  void _serve(WebSocket ws) {
    var count = 0;
    var windowStart = DateTime.now();
    ws.listen(
      (data) {
        if (data is! String || data.length > 4096) return;
        // Flood guard: at most 400 messages a second per player.
        final now = DateTime.now();
        if (now.difference(windowStart).inMilliseconds >= 1000) {
          windowStart = now;
          count = 0;
        }
        if (++count > 400) return;
        Object? decoded;
        try {
          decoded = jsonDecode(data);
        } catch (_) {
          return;
        }
        if (decoded is Map<String, dynamic>) _handle(ws, decoded);
      },
      onDone: () => _leave(ws),
      onError: (_) => _leave(ws),
      cancelOnError: true,
    );
  }

  void _send(WebSocket? ws, Map<String, Object?> m) {
    if (ws != null && ws.readyState == WebSocket.open) ws.add(jsonEncode(m));
  }

  String _newCode() {
    String code;
    do {
      code = List.generate(5, (_) => roomAlphabet[_rng.nextInt(roomAlphabet.length)]).join();
    } while (rooms.containsKey(code));
    return code;
  }

  void _handle(WebSocket ws, Map<String, dynamic> m) {
    final type = m['t'];
    switch (type) {
      case 'ping':
        // Clock sync: echo the client's time with the server's.
        _send(ws, {'t': 'pong', 'c': m['c'], 's': DateTime.now().millisecondsSinceEpoch});
        return;
      case 'create':
        _leave(ws);
        final room = Room(_newCode())
          ..host = ws
          ..hostSkin = m['skin'];
        rooms[room.code] = room;
        _roomOf[ws] = room;
        _send(ws, {'t': 'created', 'code': room.code});
        return;
      case 'join':
        final code = (m['code'] ?? '').toString().toUpperCase().trim();
        final room = rooms[code];
        if (room == null || room.host == null) {
          _send(ws, {'t': 'error', 'msg': 'Room not found. Check the code.'});
          return;
        }
        if (identical(room.host, ws)) {
          _send(ws, {'t': 'error', 'msg': 'You are the host of this room.'});
          return;
        }
        if (room.guest != null && !identical(room.guest, ws)) {
          _send(ws, {'t': 'error', 'msg': 'This room is already full.'});
          return;
        }
        if (!identical(_roomOf[ws], room)) _leave(ws);
        room
          ..guest = ws
          ..touched = DateTime.now();
        _roomOf[ws] = room;
        _send(ws, {'t': 'joined', 'code': code, 'skin': room.hostSkin});
        _send(room.host, {'t': 'peer', 'skin': m['skin']});
        return;
      case 'leave':
        _leave(ws);
        return;
    }
    if (type is String && forwardedTypes.contains(type)) {
      final room = _roomOf[ws];
      if (room == null) return;
      room.touched = DateTime.now();
      _send(identical(ws, room.host) ? room.guest : room.host, m);
    }
  }

  void _leave(WebSocket ws) {
    final room = _roomOf.remove(ws);
    if (room == null) return;
    if (identical(room.host, ws)) {
      // Host gone: the room closes and the guest is told.
      final guest = room.guest;
      if (guest != null) {
        _roomOf.remove(guest);
        _send(guest, {'t': 'peerLeft', 'host': true});
      }
      rooms.remove(room.code);
    } else if (identical(room.guest, ws)) {
      room.guest = null;
      _send(room.host, {'t': 'peerLeft'});
    }
  }

  /// Drop rooms nobody has used for three hours.
  void sweep() {
    final cutoff = DateTime.now().subtract(const Duration(hours: 3));
    for (final room in rooms.values.where((r) => r.touched.isBefore(cutoff)).toList()) {
      for (final ws in [room.host, room.guest]) {
        if (ws != null) {
          _roomOf.remove(ws);
          ws.close();
        }
      }
      rooms.remove(room.code);
    }
  }
}

Future<void> main(List<String> args) async {
  final port = int.tryParse(Platform.environment['PORT'] ?? '') ??
      (args.isNotEmpty ? int.tryParse(args.first) : null) ??
      8787;
  final server = RelayServer();
  await server.start(port: port);
  stdout.writeln('Twin Penguin Rush relay listening on port ${server.port}');
}
