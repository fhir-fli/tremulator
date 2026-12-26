import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Opens [socket] with [headers] (the bearer token): fhirant opens its
/// websocket only to a signed-in person, as every non-public route
/// (websocket_handler.dart, auth_middleware.dart).
WebSocketChannel connectSocket(Uri socket, Map<String, String> headers) =>
    IOWebSocketChannel.connect(socket, headers: headers);
