import 'dart:async';
// Keep the Material import compatible with Flutter releases before 3.47.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'api.dart';
import 'media.dart';
import 'package:file_selector/file_selector.dart';

String stamp(BuildContext context, int millis) {
  final date = DateTime.fromMillisecondsSinceEpoch(millis);
  final local = MaterialLocalizations.of(context);
  final time = TimeOfDay.fromDateTime(date).format(context);
  return DateUtils.isSameDay(date, DateTime.now())
      ? time : local.formatShortDate(date) + ' · ' + time;
}

class Chat extends StatefulWidget {
  final Api api;
  final String peer;
  const Chat(this.api, this.peer, {super.key});
  @override
  State<Chat> createState() => _ChatState();
}

class _ChatState extends State<Chat> {
  final draft = TextEditingController();
  final scroll = ScrollController();
  final messages = <int, RowData>{};
  late final Timer poll;
  bool loading = false, ready = false, more = false, sending = false;
  String? error;
  String get path => 'messages?peer=' + widget.peer;

  @override
  void initState() {
    super.initState();
    refresh();
    poll = Timer.periodic(const Duration(seconds: 2), (_) => refresh());
  }

  Future<void> refresh([int? before]) async {
    if (loading) return;
    loading = true;
    try {
      final page = <RowData>[];
      // Catch up across multiple pages if the tab was suspended.
      var cursor = before;
      final previous = ready && before == null ? messages.keys.toSet() : <int>{};
      while (mounted) {
        final batch = await widget.api.rows(cursor == null ? path : '$path&before=$cursor');
        page.addAll(batch);
        if (previous.isEmpty || batch.length < 50 ||
            batch.any((m) => previous.contains(m['id']))) break;
        cursor = batch.last['id'];
      }
      if (!mounted) return;
      setState(() {
        if (!ready || before != null) more = page.length == 50;
        for (final m in page) {
          messages[m['id']] = m;
        }
        ready = true;
        error = null;
      });
    } on Problem catch (e) {
      if (mounted) setState(() => error = e.message);
    } finally {
      loading = false;
    }
  }

  XFile? selected;
  Future<void> choose() async {
    try {
      final file = await openFile(acceptedTypeGroups: [formats]);
      if (file == null) return;
      await checkSize(file);
      if (mounted) setState(() => selected = file);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e is Problem ? e.message : 'Cannot open this file.')));
    }
  }

  Future<void> send() async {
    final text = draft.text.trim();
    final file = selected;
    if (sending || (text.isEmpty && file == null)) return;
    setState(() => sending = true);
    try {
      final RowData message = file == null
          ? await widget.api.request(path, {'body': text})
          : await widget.api.upload(widget.peer, await file.readAsBytes(), text);
      if (!mounted) return;
      draft.clear();
      selected = null;
      setState(() => messages[message['id']] = message);
      if (scroll.hasClients) scroll.jumpTo(0);
    } on Problem catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not send. Please try again.')));
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  @override
  void dispose() {
    poll.cancel();
    scroll.dispose();
    draft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ids = messages.keys.toList()..sort((a,b) => b.compareTo(a));
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text('@'+widget.peer)),
      body: SafeArea(child: Center(child: SizedBox(width: 720, child: Column(children: [
        if (error != null) TextButton(onPressed: () => refresh(), child: Text('$error Retry')),
        Expanded(child: ids.isEmpty
          ? Center(child: ready ? const Text('Say hello!') :
              error == null ? const CircularProgressIndicator() : null)
          : ListView.builder(
              controller: scroll, reverse: true, padding: const EdgeInsets.all(14),
              itemCount: ids.length + (more ? 1 : 0),
              itemBuilder: (context, i) {
                if (i == ids.length) {
                  return TextButton(onPressed: () => refresh(ids.last),
                    child: const Text('Load earlier messages'));
                }
                final m = messages[ids[i]]!;
                final mine = m['sender'] == widget.api.name;
                final ink = mine ? colors.onPrimary : colors.onSurface;
                return Align(key: ValueKey(ids[i]), alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
                  child: Container(
                    constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width.clamp(0,720).toDouble()*.75),
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    decoration: BoxDecoration(color: mine ? colors.primary : Colors.white,
                      borderRadius: BorderRadius.circular(18)),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                      if (m['mime'] != null) ...[
                        Attachment(widget.api, m),
                        const SizedBox(height: 6),
                      ],
                      if (m['body'] != '')
                        SelectableText(m['body'],style: TextStyle(color: ink,fontSize: 16)),
                      const SizedBox(height: 4),
                      Text(stamp(context,m['sent']),style: TextStyle(color: ink,fontSize: 11)),
                    ])));
              })),
        if (selected != null) ...[
          if (sending) const LinearProgressIndicator(),
          ListTile(
            leading: const Icon(Icons.attachment),
            title: Text(selected!.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: sending ? const Text('Uploading…') : null,
            trailing: IconButton(tooltip: 'Remove attachment', icon: const Icon(Icons.close),
              onPressed: sending ? null : () => setState(() => selected = null)),
          ),
        ],
        Padding(padding: const EdgeInsets.all(12),child: Row(children: [
          IconButton(tooltip: 'Attach image or video', icon: const Icon(Icons.add_photo_alternate_outlined),
            onPressed: sending ? null : choose),
          Expanded(child: TextField(controller: draft, maxLength: 2000,
            readOnly: sending, textInputAction: TextInputAction.send,
            onSubmitted: (_) => send(),
            decoration: InputDecoration(hintText: selected == null ? 'Write a message' : 'Add a caption',counterText: ''))),
          const SizedBox(width: 10),
          IconButton.filled(tooltip: 'Send', onPressed: sending ? null : send,
            icon: const Icon(Icons.send_rounded)),
        ])),
      ])))),
    );
  }
}
