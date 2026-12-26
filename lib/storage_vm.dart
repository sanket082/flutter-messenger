// In-memory storage for Flutter VM tests. The app ships only a web runner.
final _values = <String,String>{};
String? readLocal(String name) => _values[name];
void writeLocal(String name, String? value) {
  if (value == null) {
    _values.remove(name);
  } else {
    _values[name] = value;
  }
}

final _sessions = <String,(String,String)>{};
Future<String> browserSession(String action, String endpoint,
    [String id = '', String payload = '']) async {
  final current = _sessions[endpoint];
  if (action=='read') return current?.$2 ?? '';
  if (action=='save' || (action=='update' && current?.$1==id)) {
    _sessions[endpoint]=(id,payload);
  } else if (action=='remove' && current?.$1==id) {
    _sessions.remove(endpoint);
  }
  return '';
}
