import 'dart:typed_data';
import 'package:flutter/widgets.dart';

// The project currently ships only the web runner.
class Movie extends StatelessWidget {
  final Uint8List data;
  final String mime;
  final VoidCallback? onEnded;
  const Movie(this.data, this.mime, {super.key, this.onEnded});
  @override
  Widget build(BuildContext context) => const Text('Open Ripple in a browser to play video.');
}

void saveDocument(Uint8List bytes, String name) =>
    throw UnsupportedError('Downloads require Flutter Web.');
