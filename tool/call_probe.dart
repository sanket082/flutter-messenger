// Test-only entry point. Compiled outside web/ and never shipped with Ripple.
import 'dart:convert';
import 'dart:js_interop';
import 'package:ripple_chat/secure_chat.dart';
import 'package:ripple_chat/calling_web.dart';

@JS('prepareCaller')
external set prepareCaller(JSFunction hook);

@JS('registerKey')
external JSPromise<JSAny?> registerKey(JSString endpoint, JSString token, JSString key);

void main() {
  JSPromise<JSString> prepare(JSString endpoint, JSString token, JSString name) {
    return initialize(endpoint.toDart, token.toDart, name.toDart).toJS;
  }
  prepareCaller = prepare.toJS;
}

Future<JSString> initialize(String endpoint, String token, String name) async {
  final local = await Identity.unlock(name,'test password',iterations:10);
  await registerKey(endpoint.toJS, token.toJS, local.publicKey.toJS).toDart;
  startCalls(endpoint,token,(input) async {
    final event=jsonDecode(input);
    final chat=await local.connect(event['peer'],event['remote']);
    return chat.protectSignal(event);
  },print);
  return local.publicKey.toJS;
}
