import 'dart:js_interop';

@JS('rippleStart')
external void _start(JSString endpoint, JSString token, JSFunction protect, JSFunction notify);
@JS('rippleStop')
external void stopCalls();
@JS('rippleDial')
external void _dial(JSString peer, JSString remote, JSString kind);

void dial(String peer, String remote, String kind) =>
    _dial(peer.toJS, remote.toJS, kind.toJS);

void startCalls(String endpoint, String token, Future<String> Function(String) protect,
    void Function(String) notify) {
  JSPromise<JSString> bridge(JSString input) =>
      protect(input.toDart).then((value) => value.toJS).toJS;
  void event(JSString value) => notify(value.toDart);
  _start(endpoint.toJS, token.toJS, bridge.toJS, event.toJS);
}
