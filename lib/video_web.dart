import 'dart:js_interop';
import 'dart:typed_data';
import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

class Movie extends StatefulWidget {
  final Uint8List data;
  final String mime;
  const Movie(this.data, this.mime, {super.key});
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
