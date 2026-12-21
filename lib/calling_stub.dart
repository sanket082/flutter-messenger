// VM tests exercise the UI and signaling protocol without browser media.
void stopCalls() {}
void dial(String peer, String remote, String kind) {}
void startCalls(String endpoint, String token, Future<String> Function(String) protect,
    void Function(String) notify) {}
