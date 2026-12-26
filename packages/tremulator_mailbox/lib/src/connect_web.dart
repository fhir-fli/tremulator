import 'package:web_socket_channel/web_socket_channel.dart';

/// A browser cannot set headers on a websocket, so the browser demo reaches
/// only a server with authentication off (Grey 2026-12-25: the browser
/// version is for demos only).
WebSocketChannel connectSocket(Uri socket, Map<String, String> headers) =>
    WebSocketChannel.connect(socket);
