import 'dart:js_interop';
import 'dart:typed_data';
import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

class Movie extends StatefulWidget {
  final Uint8List data;
  final String mime;
  final VoidCallback? onEnded;
  const Movie(this.data, this.mime, {super.key, this.onEnded});
  @override
  State<Movie> createState() => _MovieState();
}

class _MovieState extends State<Movie> {
  late final String url;
  web.HTMLVideoElement? video;

  @override
  void initState() {
    super.initState();
    final blob = web.Blob([widget.data.toJS].toJS, web.BlobPropertyBag(type: widget.mime));
    url = web.URL.createObjectURL(blob);
  }

  @override
  Widget build(BuildContext context) => failed ? const Center(child: Text('This browser cannot play the video.')) : HtmlElementView.fromTagName(
    tagName: 'video',
    onElementCreated: (element) {
      final player = element as web.HTMLVideoElement;
      video = player;
      player.controls = true;
      if (widget.onEnded != null) {
        player.muted = true;
        player.autoplay = true;
        player.onEnded.listen((_) { if (mounted) widget.onEnded?.call(); });
      }
      player.playsInline = true;
      player.style.width = '100%';
      player.style.height = '100%';
      player.src = url;
      player.onError.listen((_) {
        if (mounted) setState(() => failed = true);
      });
    },
  );

  bool failed = false;

  @override
  void dispose() {
    video?.pause();
    web.URL.revokeObjectURL(url);
    super.dispose();
  }
}

void saveDocument(Uint8List bytes, String name) {
  final blob = web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: 'application/octet-stream'));
  final url = web.URL.createObjectURL(blob);
  final link = web.HTMLAnchorElement();
  link.href = url;
  link.download = name;
  link.click();
  Future<void>.delayed(const Duration(seconds: 30), () => web.URL.revokeObjectURL(url));
}
