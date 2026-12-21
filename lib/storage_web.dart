import 'package:web/web.dart' as web;

String? readLocal(String name) => web.window.localStorage.getItem(name);
void writeLocal(String name, String? value) {
  if (value == null) {
    web.window.localStorage.removeItem(name);
  } else {
    web.window.localStorage.setItem(name, value);
  }
}
