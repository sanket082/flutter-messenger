import 'dart:typed_data';
import 'package:file_selector/file_selector.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'api.dart';
import 'video_stub.dart' if (dart.library.js_interop) 'video_web.dart';

const documents = ['pdf', 'docx', 'xlsx', 'pptx', 'txt', 'csv'];
const formats = XTypeGroup(
  label: 'Images, videos and documents',
  extensions: ['jpg', 'jpeg', 'png', 'webp', 'mp4', 'webm', ...documents],
);

String fileSize(int size) => size < 1048576
    ? '${(size / 1024).ceil()} KiB' : '${(size / 1048576).toStringAsFixed(1)} MiB';

Future<void> checkSize(XFile file) async {
  final ext = file.name.split('.').last.toLowerCase();
  final video = ['mp4', 'webm'].contains(ext);
  final limit = video ? 25 : documents.contains(ext) ? 15 : 8;
  final size = await file.length();
  if (size == 0 || size > limit * 1048576) {
    throw Problem('Choose a nonempty file up to $limit MiB.');
  }
}

class Attachment extends StatefulWidget {
  final Api api;
  final RowData message;
  const Attachment(this.api, this.message, {super.key});
  @override
  State<Attachment> createState() => _AttachmentState();
}

class _AttachmentState extends State<Attachment> {
  late final String? filename = widget.message['filename'];
  late final bool video = widget.message['mime'].startsWith('video/');
  Future<Uint8List>? image;
  bool opening = false;

  @override
  void initState() {
    super.initState();
    if (!video && filename == null) image = widget.api.download(widget.message['id']);
  }

  Future<void> view([Uint8List? bytes]) async {
    if (opening) return;
    setState(() => opening = true);
    try {
      final data = bytes ?? await widget.api.download(widget.message['id']);
      if (!mounted) return;
      if (filename != null) {
        saveDocument(data, filename!);
        return;
      }
      await showDialog<void>(context: context, builder: (dialog) => Dialog(
        insetPadding: const EdgeInsets.all(14),
        child: Column(children: [
          Align(alignment: Alignment.centerRight, child: IconButton(
            tooltip: 'Close', onPressed: () => Navigator.pop(dialog), icon: const Icon(Icons.close))),
          Expanded(child: video
            ? Movie(data, widget.message['mime'])
            : InteractiveViewer(maxScale: 5, child: Center(child: Image.memory(data, fit: BoxFit.contain)))),
        ]),
      ));
    } on Problem catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (filename != null) {
      return FilledButton.tonalIcon(
        onPressed: opening ? null : () => view(),
        icon: const Icon(Icons.download_outlined),
        label: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(filename!, overflow: TextOverflow.ellipsis),
          Text(opening ? 'Downloading…' : 'Download · '+fileSize(widget.message['bytes'])),
        ]),
      );
    }
    if (video) {
      return FilledButton.tonalIcon(
        onPressed: opening ? null : () => view(),
        icon: const Icon(Icons.play_circle_outline),
        label: Text(opening ? 'Loading…' : 'Open video · ${fileSize(widget.message['bytes'])}'),
      );
    }
    return FutureBuilder<Uint8List>(future: image, builder: (context, snapshot) {
      if (snapshot.hasError) {
        return FilledButton.tonal(onPressed: () => setState(() {
          image = widget.api.download(widget.message['id']);
        }), child: const Text('Retry image'));
      }
      if (!snapshot.hasData) return const LinearProgressIndicator();
      return InkWell(onTap: () => view(snapshot.data), child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Image.memory(snapshot.data!, width: 280, height: 190,
          cacheWidth: 640, fit: BoxFit.contain, semanticLabel: 'View image',
          errorBuilder: (context, error, stack) => const Icon(Icons.broken_image_outlined)),
      ));
    });
  }
}
