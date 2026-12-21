import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:file_selector/file_selector.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'api.dart';

class Avatar extends StatefulWidget {
  final Api api;
  final String name;
  final String? version;
  final double radius;

  Avatar(this.api, this.name, this.version, {this.radius = 19})
      : super(key: ValueKey((name, version)));

  @override
  State<Avatar> createState() => _AvatarState();
}

class _AvatarState extends State<Avatar> {
  late final photo = widget.name.isEmpty || widget.version == null ? null : widget.api.avatar(widget.name);

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: photo,
    builder: (context, snapshot) {
      final initial = widget.name.isEmpty
          ? const Icon(Icons.person_outline)
          : Text(widget.name[0].toUpperCase());
      return CircleAvatar(radius: widget.radius, child: snapshot.hasData
          ? ClipOval(child: Image.memory(snapshot.data!, fit: BoxFit.cover,
              width: widget.radius * 2, height: widget.radius * 2,
              errorBuilder: (_, error, stack) => initial))
          : initial);
    },
  );
}

// Decode and re-encode a square crop so the original photo stays on the device.
Future<Uint8List> cropPhoto(XFile file) async {
  if (await file.length() > 8 * 1048576) throw Problem('Choose an image up to 8 MiB.');
  final codec = await ui.instantiateImageCodec(await file.readAsBytes());
  try {
    final frame = await codec.getNextFrame();
    final source = frame.image;
    final side = source.width < source.height ? source.width : source.height;
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImageRect(source,
      Rect.fromLTWH((source.width-side)/2, (source.height-side)/2, side.toDouble(), side.toDouble()),
      const Rect.fromLTWH(0, 0, 320, 320), Paint()..filterQuality = FilterQuality.medium);
    final picture = recorder.endRecording();
    final result = await picture.toImage(320, 320);
    source.dispose();
    picture.dispose();
    try {
      final data = await result.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List();
    } finally {
      result.dispose();
    }
  } finally {
    codec.dispose();
  }
}

class Profile extends StatefulWidget {
  final Api api;
  final RowData initial;
  const Profile(this.api, this.initial, {super.key});

  @override
  State<Profile> createState() => _ProfileState();
}

class _ProfileState extends State<Profile> {
  late String? version = widget.initial['avatar'];
  late final blocked = List<String>.from(widget.initial['blocked']);
  bool busy = false;

  Future<void> change(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e is Problem ? e.message : 'Could not update your profile.')));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> pick() async {
    const images = XTypeGroup(label: 'Picture', extensions: ['jpg','jpeg','png','webp']);
    final file = await openFile(acceptedTypeGroups: [images]);
    if (file == null || !mounted) return;
    final bytes = await cropPhoto(file);
    if (!mounted) return;
    final save = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Use this picture?'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        ClipOval(child: Image.memory(bytes, width: 140, height: 140)),
        const SizedBox(height: 12),
        const Text('Other signed-in users can see your picture in search and chats.'),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context,true), child: const Text('Save picture')),
      ],
    ));
    if (save == true && mounted) version = await widget.api.setAvatar(bytes);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('My profile')),
    body: Center(child: SizedBox(width: 540, child: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Center(child: Avatar(widget.api, widget.api.name, version, radius: 56)),
        const SizedBox(height: 12),
        Text('@'+widget.api.name, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 16),
        FilledButton.icon(onPressed: busy ? null : () => change(pick),
          icon: const Icon(Icons.add_a_photo_outlined),
          label: Text(version == null ? 'Upload picture' : 'Change picture')),
        if (version != null)
          TextButton(onPressed: busy ? null : () => change(() async {
            await widget.api.request('avatar/remove', {});
            version = null;
          }), child: const Text('Remove picture')),
        if (busy) const LinearProgressIndicator(),
        const SizedBox(height: 24),
        Text('Blocked users', style: Theme.of(context).textTheme.titleMedium),
        if (blocked.isEmpty) const Text('You haven’t blocked anyone.'),
        for (final name in blocked)
          ListTile(title: Text('@$name'), trailing: TextButton(
            onPressed: busy ? null : () => change(() async {
              await widget.api.request('unblock?peer=$name', {});
              blocked.remove(name);
            }), child: const Text('Unblock'))),
        const Divider(height: 40),
        OutlinedButton.icon(
          icon: const Icon(Icons.delete_outline),
          label: const Text('Delete account'),
          style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
          onPressed: busy ? null : () async {
            final deleted = await showDialog<bool>(
              context: context, barrierDismissible: false,
              builder: (_) => _DeleteAccount(widget.api),
            );
            if (deleted == true && context.mounted) Navigator.pop(context, true);
          },
        ),
      ],
    ))),
  );
}

class _DeleteAccount extends StatefulWidget {
  final Api api;
  const _DeleteAccount(this.api);
  @override
  State<_DeleteAccount> createState() => _DeleteAccountState();
}

class _DeleteAccountState extends State<_DeleteAccount> {
  final password = TextEditingController();
  bool busy = false;
  String? error;

  @override
  void dispose() {
    password.dispose();
    super.dispose();
  }

  Future<void> remove() async {
    if (busy || password.text.isEmpty) return;
    setState(() { busy = true; error = null; });
    try {
      await widget.api.request('account/delete', {
        'password': password.text, 'confirm': true,
      });
      if (mounted) Navigator.pop(context, true);
    } on Problem catch (e) {
      if (mounted) setState(() {
        busy = false;
        password.clear();
        error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: AlertDialog(
      scrollable: true,
      title: Text('Delete @${widget.api.name}?'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('This permanently deletes your profile and your conversations, including shared files, for both participants. You’ll be signed out everywhere. Your username cannot be reused.'),
        const SizedBox(height: 12),
        const Text('This cannot be undone. Copies already downloaded may remain.'),
        const SizedBox(height: 18),
        TextField(controller: password, enabled: !busy, obscureText: true,
          autocorrect: false, enableSuggestions: false,
          onChanged: (_) => setState(() => error = null),
          decoration: InputDecoration(labelText: 'Current password', errorText: error, errorMaxLines: 3)),
      ]),
      actions: [
        TextButton(onPressed: busy ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
          onPressed: busy || password.text.isEmpty ? null : remove,
          child: Text(busy ? 'Deleting…' : 'Delete permanently')),
      ],
    ),
  );
}
