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
