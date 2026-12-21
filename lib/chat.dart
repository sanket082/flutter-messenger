import 'calls.dart';
import 'secure_chat.dart';
import 'profile.dart';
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
  Conversation? secure;
  String? keyError;

  Future<void> connect(String? remote) async {
    if (secure != null && secure!.remote == remote) return;
    secure = null;
    final local = widget.api.identity;
    if (local == null) {
      keyError = 'Restore your key in My profile to use encrypted chat.';
    } else if (remote == null) {
      keyError = 'Waiting for this contact to sign in with the updated app.';
    } else {
      try {
        secure = await local.connect(widget.peer,remote);
        keyError = null;
      } catch (_) {
        keyError = 'Cannot verify the contact key. Sending disabled.';
      }
    }
  }

  Future<RowData> decode(RowData wire) async {
    if (wire['encrypted'] == 0) return wire;
    try {
      return await secure!.decrypt(wire);
    } catch (_) {
      return {...wire, 'body':'Cannot authenticate or decrypt this message.',
        'mime':null, 'invalid':true};
    }
  }

  void showSafety() {
    final code = secure!.safety;
    showDialog<void>(context: context, builder: (context) => AlertDialog(
      title: const Text('Verify encryption'),
      content: Column(mainAxisSize:MainAxisSize.min, children:[
        const Text('Compare this safety number in person or over a trusted call. If it differs, stop sending.'),
        const SizedBox(height: 14),
        SelectableText([for (int i=0;i<code.length;i+=8) code.substring(i,i+8)].join(' ')),
      ]),
      actions:[TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    ));
  }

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
      final started = revision;
      final page = <RowData>[];
      // Catch up across multiple pages if the tab was suspended.
      var cursor = before;
      final previous = ready && before == null ? messages.keys.toSet() : <int>{};
      while (mounted) {
        final RowData result = await widget.api.request(
          cursor == null ? '$path&details=1' : '$path&details=1&before=$cursor');
        if (!mounted) return;
        await connect(result['publicKey']);
        if (!mounted) return;
        if (revision == started) setState(() => applyStatus(result));
        final batch = (result['messages'] as List).cast<RowData>();
        for (final wire in batch) {
          if (!messages.containsKey(wire['id'])) page.add(await decode(wire));
        }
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
      if (!mounted) return;
      if (e.status == 404) {
        poll.cancel();
        setState(() {
          deleted = true;
          messages.clear();
          selected = null;
          avatar = null;
          draft.clear();
        });
      } else {
        setState(() => error = e.message);
      }
    } finally {
      loading = false;
    }
  }

  bool deleted = false;
  bool blocked = false, unavailable = false, changing = false;
  String? avatar;
  int revision = 0;

  void applyStatus(RowData state) {
    blocked = state['blocked'] == true;
    unavailable = state['unavailable'] == true;
    avatar = state['avatar'];
  }

  Future<void> toggleBlock() async {
    final action = blocked ? 'Unblock' : 'Block';
    final confirmed = await showDialog<bool>(context: context, builder: (context) =>
      AlertDialog(title: Text('$action @${widget.peer}?'),
        content: Text(blocked ? 'Allow new messages if neither account has a block in place.'
          : 'Neither of you can send new messages or see the other’s profile picture. Past messages stay available.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context,true), child: Text(action)),
        ]));
    if (confirmed != true || !mounted) return;
    setState(() => changing = true);
    try {
      final RowData result = await widget.api.request('${action.toLowerCase()}?peer=${widget.peer}', {});
      if (mounted) setState(() {
        revision++;
        applyStatus(result);
      });
    } on Problem catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => changing = false);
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
    if (unavailable || changing || sending || (text.isEmpty && file == null)) return;
    setState(() => sending = true);
    try {
      final chat = secure;
      if (chat == null) throw Problem('Encrypted chat unavailable.');
      final message = await widget.api.send(chat, text,
          data: await file?.readAsBytes(), filename: file?.name);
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
    if (deleted) {
      return Scaffold(appBar: AppBar(title: const Text('Conversation closed')),
        body: const Center(child: Text('This account is no longer available.')));
    }
    final ids = messages.keys.toList()..sort((a,b) => b.compareTo(a));
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Row(children: [
        Avatar(widget.api, widget.peer, avatar),
        const SizedBox(width: 10),
        Expanded(child: Text('@'+widget.peer, overflow: TextOverflow.ellipsis)),
      ]), actions: [
        if (secure != null && !unavailable && !changing) ...[
          IconButton(tooltip:'Voice call',icon:const Icon(Icons.call_outlined),
            onPressed:()=>dial(secure!,'voice')),
          IconButton(tooltip:'Video call',icon:const Icon(Icons.videocam_outlined),
            onPressed:()=>dial(secure!,'video')),
        ],
        if (secure != null)
          IconButton(tooltip: 'Verify encryption', onPressed: showSafety,
            icon: const Icon(Icons.lock_outline)),
        IconButton(tooltip: blocked ? 'Unblock user' : 'Block user',
          icon: Icon(blocked ? Icons.lock_open : Icons.block),
          onPressed: changing || sending || !ready ? null : toggleBlock),
      ]),
      body: SafeArea(child: Center(child: SizedBox(width: 720, child: Column(children: [
        if (keyError != null) Padding(padding: const EdgeInsets.all(12), child: Text(keyError!)),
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
                      Text((m['encrypted'] == 0 ? 'Unencrypted · ' : m['invalid'] == true ? 'Unverified · ' : 'Encrypted · ') + stamp(context,m['sent']),style: TextStyle(color: ink,fontSize: 11)),
                    ])));
              })),
        if (unavailable)
          ListTile(title: Text(blocked ? 'You blocked this user.' : 'Messaging is unavailable.'),
            trailing: blocked ? TextButton(onPressed: changing ? null : toggleBlock,
              child: const Text('Unblock')) : null)
        else if (ready && secure != null) ...[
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
          IconButton(tooltip: 'Attach image, video or document', icon: const Icon(Icons.attach_file),
            onPressed: sending ? null : choose),
          Expanded(child: TextField(controller: draft, maxLength: 2000,
            readOnly: sending, textInputAction: TextInputAction.send,
            onSubmitted: (_) => send(),
            decoration: InputDecoration(hintText: selected == null ? 'Write a message' : 'Add a caption',counterText: ''))),
          const SizedBox(width: 10),
          IconButton.filled(tooltip: 'Send', onPressed: sending ? null : send,
            icon: const Icon(Icons.send_rounded)),
        ])),
        ],
      ])))),
    );
  }
}
