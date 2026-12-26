import 'dart:js_interop';
import 'package:web/web.dart' as web;

String? readLocal(String name) => web.window.localStorage.getItem(name);
void writeLocal(String name, String? value) {
  if (value == null) {
    web.window.localStorage.removeItem(name);
  } else {
    web.window.localStorage.setItem(name, value);
  }
}

@JS('rippleSession')
external JSPromise<JSString> _session(JSString action, JSString endpoint,
    JSString id, JSString payload);

Future<String> browserSession(String action, String endpoint,
    [String id = '', String payload = '']) async =>
    (await _session(action.toJS,endpoint.toJS,id.toJS,payload.toJS).toDart).toDart;
