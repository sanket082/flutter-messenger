import 'dart:convert';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'api.dart';
import 'secure_chat.dart';
import 'calling_stub.dart' if (dart.library.js_interop) 'calling_web.dart' as browser;

void stopCalls() => browser.stopCalls();

void dial(Conversation chat, String kind) =>
    browser.dial(chat.peer,chat.remote,kind);

void startCalls(Api api, void Function(String) notify) {
  stopCalls();
  final local = api.identity;
  if (local == null) return;
  Conversation? active;
  browser.startCalls(api.endpoint, api.token, (input) async {
    final RowData event = jsonDecode(input);
    final String peer = event['peer'];
    final String remote = event['remote'];
    if (active?.peer != peer || active?.remote != remote) {
      active = await local.connect(peer, remote);
    }
    return active!.protectSignal(event);
  }, notify);
}

class CallHistory extends StatefulWidget {
  final Api api;
  const CallHistory(this.api,{super.key});
  @override
  State<CallHistory> createState() => _CallHistoryState();
}

class _CallHistoryState extends State<CallHistory> {
  List<RowData>? entries;
  String? error;
  Future<void> load() async {
    try {
      final results = await widget.api.rows('calls');
      if (!mounted) return;
      setState(() { entries = results; error = null; });
      final missed = results.where((e) => e['callee'] == widget.api.name &&
          e['status']=='missed' && e['seen']==0);
      if (missed.isNotEmpty) {
        final through = missed.map<int>((e)=>e['ended']).reduce((a,b)=>a>b?a:b);
        await widget.api.request('calls/seen',{'through':through});
      }
    } on Problem catch(e) {
      if (mounted) setState(()=>error=e.message);
    }
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Calls'), actions:[
      IconButton(tooltip:'Refresh',icon:const Icon(Icons.refresh),onPressed:load),
    ]),
    body: Center(child: SizedBox(width:720,child: error != null
      ? Center(child:TextButton(onPressed:load,child:Text('$error Retry')))
      : entries == null ? const Center(child:CircularProgressIndicator())
      : entries!.isEmpty ? const Center(child:Text('No calls yet'))
      : ListView.builder(itemCount:entries!.length,itemBuilder:(context,i){
        final row=entries![i];
        final incoming=row['callee']==widget.api.name;
        final peer=incoming ? row['caller'] : row['callee'];
        final missed=incoming && row['status']=='missed';
        final label=!incoming && row['status']=='missed' ? 'no answer' : row['status'];
        final connected=row['connected'];
        final duration=connected!=null && row['ended']!=null
          ? Duration(milliseconds:row['ended']-connected) : null;
        final time=DateTime.fromMillisecondsSinceEpoch(row['started']);
        final date=MaterialLocalizations.of(context).formatShortDate(time);
        final clock=TimeOfDay.fromDateTime(time).format(context);
        return ListTile(
          leading:CircleAvatar(child:Icon(row['kind']=='video'?Icons.videocam:Icons.call)),
          title:Text('@$peer', style:TextStyle(color:missed?Theme.of(context).colorScheme.error:null)),
          subtitle:Text('${incoming ? "Incoming":"Outgoing"} · $label · $date $clock'),
          trailing: duration==null ? Icon(missed?Icons.call_missed:incoming?Icons.call_received:Icons.call_made)
            : Text('${duration.inMinutes}:${(duration.inSeconds%60).toString().padLeft(2,"0")}'),
          onTap:()=>Navigator.pop(context,peer),
        );
      }))),
  );
}
