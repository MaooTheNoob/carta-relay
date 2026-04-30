import 'dart:convert';
import 'dart:math';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as io;
import 'package:shelf_router/shelf_router.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class Room {
  final String code;
  WebSocketChannel? host;
  final Map<String, WebSocketChannel> players = {};

  Room(this.code);
}

final _rooms = <String, Room>{};
final _rand = Random.secure();
const _chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

String _generateCode() {
  String code;
  do {
    code = List.generate(4, (_) => _chars[_rand.nextInt(_chars.length)]).join();
  } while (_rooms.containsKey(code));
  return code;
}

// Host connects here — gets a room code back
Handler _hostHandler() {
  return webSocketHandler((WebSocketChannel ws) {
    final code = _generateCode();
    final room = Room(code);
    _rooms[code] = room;
    room.host = ws;

    ws.sink.add(jsonEncode({'type': 'ready', 'code': code}));
    print('[relay] Room $code created');

    ws.stream.listen(
      (msg) {
        // Host → targeted player: {"to": "playerId", ...}
        try {
          final data = jsonDecode(msg as String) as Map<String, dynamic>;
          final to = data['to'] as String?;
          if (to != null) {
            room.players[to]?.sink.add(msg);
          } else {
            // Broadcast to all players (e.g. creatorLeft)
            for (final p in room.players.values) {
              p.sink.add(msg);
            }
          }
        } catch (_) {}
      },
      onDone: () {
        print('[relay] Room $code host disconnected');
        for (final p in room.players.values) {
          p.sink.add(jsonEncode({'type': 'creatorLeft'}));
        }
        _rooms.remove(code);
      },
    );
  });
}

// Player connects here with a room code
Handler _joinHandler(String code) {
  return webSocketHandler((WebSocketChannel ws) {
    final room = _rooms[code.toUpperCase()];
    if (room == null || room.host == null) {
      ws.sink.add(jsonEncode({'type': 'error', 'message': 'Salle introuvable'}));
      ws.sink.close();
      return;
    }

    String? playerId;

    ws.stream.listen(
      (msg) {
        try {
          final data = jsonDecode(msg as String) as Map<String, dynamic>;
          // First message must be join to register playerId
          if (playerId == null && data['type'] == 'join') {
            playerId = data['playerId'] as String?;
            if (playerId != null) {
              room.players[playerId!] = ws;
              print('[relay] Room $code: player $playerId joined');
            }
          }
          // Forward every player message to host
          room.host?.sink.add(msg);
        } catch (_) {}
      },
      onDone: () {
        if (playerId != null) {
          room.players.remove(playerId);
          print('[relay] Room $code: player $playerId left');
        }
      },
    );
  });
}

void main() async {
  final router = Router();

  router.get('/host', _hostHandler());
  router.get('/join/<code>', (Request req, String code) => _joinHandler(code)(req));
  router.get('/health', (Request req) => Response.ok('OK'));

  final port = int.tryParse(const String.fromEnvironment('PORT', defaultValue: '8080')) ?? 8080;
  final server = await io.serve(router.call, '0.0.0.0', port);
  print('[relay] Listening on port ${server.port}');
}
