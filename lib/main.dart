import 'stories.dart';
import 'calls.dart';
import 'secure_chat.dart';
import 'profile.dart';
import 'dart:async';
// Keep the Material import compatible with Flutter releases before 3.47.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'api.dart';
import 'chat.dart';

void main() => runApp(const Ripple());

class Ripple extends StatefulWidget {
  final Api? api;
  const Ripple({super.key, this.api});
  @override
  State<Ripple> createState() => _RippleState();
}

class _RippleState extends State<Ripple> {
  late final Api api = widget.api ?? Api();
  final nav = GlobalKey<NavigatorState>();
  bool restoring = true;
  String? startupError;

  @override
  void initState() {
    super.initState();
    restore();
  }

  Future<void> restore() async {
    try {
      await api.restoreSession();
      if (!mounted) return;
      api.expired = clear;
      setState(() => restoring = false);
    } on Problem catch (e) {
      if (mounted) setState(() => startupError = e.message);
    }
  }

  Future<void> clearSavedLogin() async {
    await api.forgetSession();
    if (!mounted) return;
    api.expired = clear;
    setState(() => restoring = false);
  }

  void clear() {
    unawaited(api.forgetSession());
    stopCalls();
    nav.currentState?.popUntil((r) => r.isFirst);
    setState(() {
      api.identity = null;
      api.expectedKey = null;
      api.lockReason = null;
      api.token = '';
      api.name = '';
    });
  }

  @override
  void dispose() {
    api.expired = null;
    api.client.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    navigatorKey: nav,
    title: 'Ripple',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff3547ba)),
      scaffoldBackgroundColor: const Color(0xfff6f7fc),
      inputDecorationTheme: InputDecorationTheme(
        filled: true, fillColor: Colors.white,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
      ),
    ),
    home: restoring
        ? Scaffold(body: Center(child: startupError == null
            ? const CircularProgressIndicator()
            : Column(mainAxisSize: MainAxisSize.min, children: [
                Text(startupError!),
                FilledButton(onPressed: () {
                  setState(() => startupError = null);
                  restore();
                }, child: const Text('Retry')),
                TextButton(onPressed: clearSavedLogin, child: const Text('Sign out')),
              ])))
        : api.token.isEmpty
        ? Access(api, () => setState(() {}))
        : Inbox(api, clear),
  );
}

class Access extends StatefulWidget {
  final Api api;
  final VoidCallback done;
  const Access(this.api, this.done, {super.key});
  @override
  State<Access> createState() => _AccessState();
}

class _AccessState extends State<Access> {
  final password = TextEditingController();
  final username = TextEditingController();
  bool signup = false, busy = false, hidden = true;
  String? error;

  @override
  void dispose() {
    password.dispose();
    username.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (busy) return;
    setState(() { busy = true; error = null; });
    try {
      final result = await widget.api.request(signup ? 'signup' : 'login', {
        'name': username.text.trim(), 'password': password.text,
      });
      if (!mounted) return;
      widget.api.name = result['name'];
      widget.api.token = result['token'];
      widget.api.expectedKey = result['publicKey'];
      await widget.api.unlock(password.text);
      if (!mounted || widget.api.token.isEmpty) {
        if (mounted) setState(() => busy = false);
        return;
      }
      final saved = await widget.api.remember();
      if (mounted && !saved && widget.api.token.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Could not keep you signed in. Check browser storage and the server.')));
      }
      if (mounted) {
        setState(() => busy = false);
        widget.done();
      }
    } on Problem catch (e) {
      if (mounted) setState(() { error = e.message; busy = false; });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(body: SafeArea(child: Center(
    child: SingleChildScrollView(padding: const EdgeInsets.all(24),
      child: SizedBox(width: 396, child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Icon(Icons.waves_rounded, size: 42, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 10),
            const Text('Ripple', style: TextStyle(fontSize: 30, fontWeight: FontWeight.bold)),
          ]),
          const SizedBox(height: 28),
          Text(signup ? 'Create your account' : 'Welcome back',
              style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 20),
          TextField(enabled: !busy, controller: username, autocorrect: false,
            textInputAction: TextInputAction.next,
            autofillHints: const [AutofillHints.username],
            decoration: InputDecoration(
              labelText: signup ? 'Username' : 'Username or email',
              prefixText: signup ? '@' : null,
              helperText: signup ? '3–24 letters, digits or underscores' : null)),
          const SizedBox(height: 16),
          TextField(enabled: !busy, controller: password, obscureText: hidden, autocorrect: false,
            onSubmitted: (_) => submit(),
            decoration: InputDecoration(labelText: 'Password',
              helperText: signup ? '8–128 characters' : null,
              suffixIcon: IconButton(tooltip: hidden ? 'Show password' : 'Hide password',
                onPressed: () => setState(() => hidden = !hidden),
                icon: Icon(hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined)))),
          if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          const SizedBox(height: 20),
          FilledButton(onPressed: busy ? null : submit,
            style: FilledButton.styleFrom(minimumSize: const Size(0, 50)),
            child: Text(busy ? 'Please wait…' : signup ? 'Create account' : 'Sign in')),
          TextButton(onPressed: busy ? null : () => setState(() {
            signup = !signup; error = null; password.clear();
            if (signup && username.text.contains('@')) username.clear();
          }), child: Text(signup ? 'Already registered? Sign in' : 'New to Ripple? Sign up')),
        ],
      )),
    ),
  )));
}

class Inbox extends StatefulWidget {
  final Api api;
  final VoidCallback logout;
  const Inbox(this.api, this.logout, {super.key});
  @override
  State<Inbox> createState() => _InboxState();
}

class _InboxState extends State<Inbox> {
  final search = TextEditingController();
  Timer? debounce, poll;
  List<RowData>? rows;
  String? error;
  int generation = 0;
  bool chatting = false, dismissed = false;
  RowData? profile;
  int storyRevision = 0;
  int missed = 0;

  void listenForCalls() {
    startCalls(widget.api,(notice) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(notice)));
      updateMissed();
    });
  }

  Future<void> updateMissed() async {
    if (widget.api.token.isEmpty) return;
    try {
      final result=await widget.api.request('calls/missed');
      if (mounted && missed!=result['count']) setState(()=>missed=result['count']);
    } on Problem {
      // Let the ordinary inbox refresh handle connectivity errors.
    }
  }

  Future<void> history() async {
    final peer=await Navigator.of(context).push(MaterialPageRoute<String>(
      builder:(_)=>CallHistory(widget.api)));
    if (!mounted || widget.api.token.isEmpty) return;
    updateMissed();
    if (peer != null) open(peer);
  }

  Future<void> loadProfile() async {
    try {
      final RowData data = await widget.api.request('profile');
      if (mounted) setState(() => profile = data);
    } on Problem catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> showProfile() async {
    await loadProfile();
    if (!mounted || profile == null || widget.api.token.isEmpty) return;
    final previousIdentity = widget.api.identity;
    final deleted = await Navigator.of(context).push(MaterialPageRoute<bool>(
      builder: (_) => Profile(widget.api, profile!)));
    if (mounted && deleted == true) {
      try { Identity.forget(widget.api.name); } catch (_) {}
      widget.logout();
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Account deleted.')));
      return;
    }
    if (mounted && widget.api.token.isNotEmpty) {
      setState(() => storyRevision++);
      if (previousIdentity != widget.api.identity) listenForCalls();
      loadProfile();
      load();
    }
  }

  @override
  void initState() {
    super.initState();
    listenForCalls();
    updateMissed();
    loadProfile();
    load();
    poll = Timer.periodic(const Duration(seconds: 3), (_) {
      if (poll!.tick % 3 == 0) updateMissed();
      if (!chatting && search.text.trim().isEmpty && rows != null) load();
    });
  }

  Future<void> load() async {
    final id = ++generation;
    final q = search.text.trim();
    try {
      final items = await widget.api.rows(q.isEmpty ? 'inbox' : 'people?q='+Uri.encodeQueryComponent(q));
      if (mounted && id == generation) setState(() { rows = items; error = null; });
    } on Problem catch (e) {
      if (mounted && id == generation) setState(() => error = e.message);
    }
  }

  void changed(String _) {
    generation++;
    debounce?.cancel();
    setState(() { rows = null; error = null; });
    debounce = Timer(const Duration(milliseconds: 250), load);
  }

  Future<void> open(String name) async {
    chatting = true;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Chat(widget.api, name)));
    if (!mounted || widget.api.token.isEmpty) return;
    chatting = false;
    search.clear();
    changed('');
  }

  @override
  void dispose() {
    stopCalls();
    debounce?.cancel();
    poll?.cancel();
    search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final looking = search.text.trim().isNotEmpty;
    return Scaffold(
      appBar: AppBar(title: const Text('Messages'), actions: [
        IconButton(tooltip:'Calls', onPressed:history, icon:Badge(
          isLabelVisible:missed>0,label:Text('$missed'),child:const Icon(Icons.call_outlined))),
        IconButton(tooltip: 'My profile', onPressed: showProfile,
          icon: Avatar(widget.api, widget.api.name, profile?['avatar'], radius: 17)),
        IconButton(tooltip: 'Sign out', icon: const Icon(Icons.logout), onPressed: () async {
          final api = widget.api;
          final removing = api.forgetSession();
          try {
            await api.request('logout', {});
          } on Problem catch (e) {
            if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
          }
          await removing;
          if (mounted) widget.logout();
        }),
      ]),
      body: Center(child: SizedBox(width: 720, child: Column(children: [
        Padding(padding: const EdgeInsets.all(16), child: TextField(
          controller: search, onChanged: changed, autocorrect: false,
          decoration: InputDecoration(hintText: 'Find someone by username',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: search.text.isEmpty ? null : IconButton(
              tooltip: 'Clear search', icon: const Icon(Icons.close),
              onPressed: () { search.clear(); changed(''); })))),
        if (!looking && widget.api.identity != null && MediaQuery.sizeOf(context).height > 380)
          StoryStrip(widget.api, profile?['avatar'], key: ValueKey(storyRevision)),
        if (widget.api.identity == null)
          TextButton(onPressed: showProfile, child: const Text('Chats locked · Restore key in My profile'))
        else if (profile != null && !dismissed)
          ListTile(dense:true, leading:const Icon(Icons.key),
            title:const Text('Save your chat key before switching browsers.'),
            trailing: IconButton(tooltip: 'Dismiss', onPressed: () => setState(() => dismissed = true), icon: const Icon(Icons.close)),
            onTap:showProfile),
        if (error != null) TextButton(onPressed: load, child: Text('$error Retry')),
        Expanded(child: rows == null
            ? Center(child: error == null ? const CircularProgressIndicator() : null)
            : rows!.isEmpty
                ? Center(child: Text(looking ? 'No matching usernames' : 'Search for a username to start a chat.'))
                : ListView.builder(itemCount: rows!.length, itemBuilder: (_, i) {
                    final item = rows![i];
                    final String name = item['name'];
                    return ListTile(
                      leading: Avatar(widget.api, name, item['avatar']),
                      title: Text(item['blocked'] == true ? '@$name · Blocked' : '@$name'),
                      subtitle: looking ? null : Text(inboxPreview(item), maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: looking ? const Icon(Icons.chat_bubble_outline) : Text(stamp(context,item['sent'])),
                      onTap: () => open(name),
                    );
                  })),
      ]))),
    );
  }
}

String inboxPreview(RowData item) {
  if (item['encrypted'] == 1) return 'Encrypted message';
  final String? mime = item['mime'];
  final String text = item['body'];
  if (mime == null) return text;
  final kind = item['filename'] ?? (mime.startsWith('image/') ? 'Photo' : 'Video');
  return text.isEmpty ? kind : '$kind · $text';
}
