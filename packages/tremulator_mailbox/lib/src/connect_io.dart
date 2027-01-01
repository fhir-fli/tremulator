import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Opens [socket] with [headers] (the bearer token): fhirant opens its
/// websocket only to a signed-in person, as every non-public route
/// (websocket_handler.dart, auth_middleware.dart).
///
/// Pinged every [pingEvery], and closed if no pong comes within as long
/// again (dart:io, WebSocket.pingInterval), so the client connects anew. A
/// network that drops a connection silently, as on leaving a Wi-Fi, left
/// the phone with no wake-up and nothing saying so (W1, forty-fifth fresh
/// review 2026-12-31, measured: none in 90 s).
WebSocketChannel connectSocket(Uri socket, Map<String, String> headers) =>
    IOWebSocketChannel.connect(
      socket,
      headers: headers,
      pingInterval: pingEvery,
    );

/// Our choice. What it costs the battery is unmeasured.
const pingEvery = Duration(seconds: 30);
