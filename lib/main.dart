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

  @override
  void initState() {
    super.initState();
    api.expired = clear;
  }

  void clear() {
    nav.currentState?.popUntil((r) => r.isFirst);
    setState(() {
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
    home: api.token.isEmpty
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
  final email = TextEditingController();
  final password = TextEditingController();
  final username = TextEditingController();
  final code = TextEditingController();
  String? challenge;
  Timer? cooldown;
  int seconds = 0;
  bool signup = false, busy = false, hidden = true;
  String? error;

  @override
  void dispose() {
    cooldown?.cancel();
    code.dispose();
    email.dispose();
    password.dispose();
    username.dispose();
    super.dispose();
  }

  Future<void> submit({bool resend = false}) async {
    if (busy) return;
    setState(() { busy = true; error = null; });
    try {
      final verifying = challenge != null && !resend;
      final result = await widget.api.request(
        verifying ? 'verify' : signup ? 'signup' : 'login', {
          'email': email.text.trim(),
          if (verifying) ...{
            'challenge': challenge, 'code': code.text.trim(),
          } else ...{
            'password': password.text,
            if (signup) 'name': username.text.trim(),
          },
        },
      );
      if (!mounted) return;
      if (signup && !verifying) {
        setState(() {
          challenge = result['challenge'];
          code.clear();
          busy = false;
          seconds = 60;
        });
        cooldown?.cancel();
        cooldown = Timer.periodic(const Duration(seconds: 1), (timer) {
          setState(() => seconds--);
          if (seconds == 0) timer.cancel();
        });
        return;
      }
      widget.api.name = result['name'];
      widget.api.token = result['token'];
      widget.done();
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
          Text(challenge != null ? 'Confirm your email' : signup ? 'Create your account' : 'Welcome back',
              style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 20),
          if (challenge != null) ...[
            Text('Enter the six-digit code sent to ${email.text.trim()}. '
                'It expires in 10 minutes. Check your spam folder too.'),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('verification'),
              controller: code, autofocus: true, enabled: !busy,
              keyboardType: TextInputType.number,
              autofillHints: const [AutofillHints.oneTimeCode],
              maxLength: 6, onSubmitted: (_) => submit(),
              decoration: const InputDecoration(labelText: 'Confirmation code'),
            ),
          ] else ...[
            if (signup) ...[
              TextField(enabled: !busy, controller: username, autocorrect: false,
                decoration: const InputDecoration(labelText: 'Username', prefixText: '@',
                  helperText: '3–24 letters, digits or underscores')),
              const SizedBox(height: 16),
            ],
            TextField(enabled: !busy, controller: email, keyboardType: TextInputType.emailAddress,
                autocorrect: false, decoration: const InputDecoration(labelText: 'Email')),
            const SizedBox(height: 16),
            TextField(enabled: !busy, controller: password, obscureText: hidden, autocorrect: false,
              onSubmitted: (_) => submit(),
              decoration: InputDecoration(labelText: 'Password',
                helperText: signup ? '8–128 characters' : null,
                suffixIcon: IconButton(tooltip: hidden ? 'Show password' : 'Hide password',
                  onPressed: () => setState(() => hidden = !hidden),
                  icon: Icon(hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined)))),
          ],
          if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          const SizedBox(height: 20),
          FilledButton(onPressed: busy ? null : submit,
            style: FilledButton.styleFrom(minimumSize: const Size(0, 50)),
            child: Text(busy ? 'Please wait…' : challenge != null ? 'Confirm and sign in' : signup ? 'Send code' : 'Sign in')),
          if (challenge != null) ...[
            TextButton(
              onPressed: busy || seconds > 0 ? null : () => submit(resend: true),
              child: Text(seconds > 0 ? 'Resend code in ${seconds}s' : 'Resend code'),
            ),
            TextButton(onPressed: busy ? null : () => setState(() {
              cooldown?.cancel();
              challenge = null;
              error = null;
              code.clear();
            }), child: const Text('Edit sign-up details')),
          ] else
          TextButton(onPressed: busy ? null : () => setState(() {
            signup = !signup; error = null; password.clear();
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
  bool chatting = false;

  @override
  void initState() {
    super.initState();
    load();
    poll = Timer.periodic(const Duration(seconds: 3), (_) {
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
        ConstrainedBox(constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .34), child: Text('@'+widget.api.name, overflow: TextOverflow.ellipsis)),
        IconButton(tooltip: 'Sign out', icon: const Icon(Icons.logout), onPressed: () async {
          try {
            await widget.api.request('logout', {});
          } on Problem catch (e) {
            if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
          }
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
        if (error != null) TextButton(onPressed: load, child: Text('$error Retry')),
        Expanded(child: rows == null
            ? Center(child: error == null ? const CircularProgressIndicator() : null)
            : rows!.isEmpty
                ? Center(child: Text(looking ? 'No matching usernames' : 'Search for a username to start a chat.'))
                : ListView.builder(itemCount: rows!.length, itemBuilder: (_, i) {
                    final item = rows![i];
                    final String name = item['name'];
                    return ListTile(
                      leading: CircleAvatar(child: Text(name[0].toUpperCase())),
                      title: Text('@$name'),
                      subtitle: looking ? null : Text(item['body'], maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: looking ? const Icon(Icons.chat_bubble_outline) : Text(stamp(context,item['sent'])),
                      onTap: () => open(name),
                    );
                  })),
      ]))),
    );
  }
}
