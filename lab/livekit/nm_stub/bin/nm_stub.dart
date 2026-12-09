// NetworkManager's manager object, as much of it as the `nm` package's
// NetworkManagerClient.connect reads (nm 0.6.0, network_manager_client.dart:
// GetManagedObjects on /org/freedesktop, then the properties Connectivity
// and PrimaryConnectionType of /org/freedesktop/NetworkManager, interface
// org.freedesktop.NetworkManager). Values from NetworkManager's D-Bus API:
// Connectivity 4 is NM_CONNECTIVITY_FULL, State 70 NM_STATE_CONNECTED_GLOBAL,
// "802-3-ethernet" a wired connection's type.
import 'package:dbus/dbus.dart';

const _name = 'org.freedesktop.NetworkManager';

class _Manager extends DBusObject {
  _Manager() : super(DBusObjectPath('/org/freedesktop/NetworkManager'));

  static final _props = <String, DBusValue>{
    'Connectivity': const DBusUint32(4),
    'State': const DBusUint32(70),
    'PrimaryConnectionType': const DBusString('802-3-ethernet'),
    'Startup': const DBusBoolean(false),
    'Version': const DBusString('lab-stub'),
  };

  @override
  List<DBusIntrospectInterface> introspect() => [
    DBusIntrospectInterface(
      _name,
      properties: [
        for (final e in _props.entries)
          DBusIntrospectProperty(e.key, e.value.signature),
      ],
    ),
  ];

  @override
  Map<String, Map<String, DBusValue>> get interfacesAndProperties => {
    _name: _props,
  };

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async {
    final v = interface == _name ? _props[name] : null;
    return v == null
        ? DBusMethodErrorResponse.unknownProperty()
        : DBusGetPropertyResponse(v);
  }

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async =>
      DBusGetAllPropertiesResponse(interface == _name ? _props : {});
}

Future<void> main() async {
  final bus = DBusClient.system();
  final reply = await bus.requestName(_name);
  // ignore: avoid_print
  print('nm_stub: $_name $reply');
  await bus.registerObject(
    DBusObject(DBusObjectPath('/org/freedesktop'), isObjectManager: true),
  );
  await bus.registerObject(_Manager());
}
