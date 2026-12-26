// Test-only entry point. Compiled outside web/ and never shipped with Ripple.
import 'dart:convert';
import 'package:ripple_chat/api.dart';
import 'dart:js_interop';
import 'package:ripple_chat/secure_chat.dart';
import 'package:ripple_chat/calling_web.dart';

@JS('prepareCaller')
external set prepareCaller(JSFunction hook);

@JS('registerKey')
external JSPromise<JSAny?> registerKey(JSString endpoint, JSString token, JSString key);

@JS('probeSession')
external set probeSession(JSFunction hook);

Future<JSString> sessionTest(String endpoint, String action) async {
  final api = Api(endpoint:endpoint);
  try {
    if (action=='signup') {
      final account = await api.request('signup',{'name':'persistent','password':'sample password'});
      api.name = account['name'];
      api.token = account['token'];
      await api.unlock('sample password');
      if (!await api.remember()) throw StateError('Could not save login');
    } else {
      await api.restoreSession();
      if (action=='logout') {
        await api.forgetSession();
        await api.request('logout',{});
      }
    }
    if (api.token.isEmpty) return ''.toJS;
    return api.identity!.publicKey.toJS;
  } finally {
    api.client.close();
  }
}

void main() {
  JSPromise<JSString> session(JSString endpoint, JSString action) =>
      sessionTest(endpoint.toDart,action.toDart).toJS;
  probeSession = session.toJS;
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
