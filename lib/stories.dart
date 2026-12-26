import 'dart:async';
import 'package:file_selector/file_selector.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'api.dart';
import 'media.dart';
import 'profile.dart' show Avatar;
import 'secure_chat.dart';
import 'video_stub.dart' if (dart.library.js_interop) 'video_web.dart';

class StoryStrip extends StatefulWidget {
  final Api api;
  final String? avatar;
  final bool profile;
  const StoryStrip(this.api, this.avatar, {this.profile = false, super.key});

  @override
  State<StoryStrip> createState() => _StoryStripState();
}

class _StoryStripState extends State<StoryStrip> {
  Map<String,List<RowData>> groups = {};
  late final Timer timer;
  int generation = 0;
  bool picking = false;
  String get me => widget.api.name;

  @override
  void initState() {
    super.initState();
    refresh();
    timer = Timer.periodic(const Duration(seconds:15), (_) {
      if (ModalRoute.of(context)?.isCurrent == true) refresh();
    });
  }

  @override
  void dispose() {
    timer.cancel();
    super.dispose();
  }

  Future<void> refresh() async {
    final current = ++generation;
    final result = <String,List<RowData>>{};
    try {
      for (final row in await widget.api.rows('stories')) {
        (result[row['owner']] ??= []).add(row);
      }
    } on Problem {
      result.clear();
    }
    if (mounted && generation == current) setState(() => groups = result);
  }

  Future<void> add() async {
    if (picking) return;
    picking = true;
    try {
      final file = await openFile(acceptedTypeGroups:const [
        XTypeGroup(label:'Story',extensions:['jpg','jpeg','png','webp','mp4','webm'])
      ]);
      if (file == null || !mounted) return;
      final mime = fileTypes[file.name.split('.').last.toLowerCase()];
      if (mime == null || !storyTypes.contains(mime)) throw Problem('Choose a photo or video.');
      await checkSize(file);
      final bytes = await file.readAsBytes();
      final contacts = await widget.api.rows('stories/audience');
      if (!mounted || widget.api.token.isEmpty) return;
      final media = (mime:mime,bytes:bytes,caption:'');
      final posted = await Navigator.push<bool>(context,MaterialPageRoute(
        builder:(_) => _Composer(widget.api,media,contacts)));
      if (mounted && posted == true) {
        refresh();
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Story posted for 24 hours.')));
      }
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content:Text(error is Problem ? error.message : 'Could not open this file.')));
    } finally {
      picking = false;
    }
  }

  Future<void> view(String owner) async {
    final rows = groups[owner];
    if (rows == null) return;
    await Navigator.push<void>(context, MaterialPageRoute(
      builder:(_) => _Viewer(widget.api,List.of(rows))));
    if (mounted) refresh();
  }

  @override
  Widget build(BuildContext context) {
    final mine = groups[me] ?? [];
    if (widget.profile) {
      return Wrap(alignment:WrapAlignment.center,spacing:8,children:[
        OutlinedButton.icon(onPressed:add,icon:const Icon(Icons.add_circle_outline),
          label:const Text('Add story')),
        if (mine.isNotEmpty) TextButton(onPressed:()=>view(me),child:Text('My story (${mine.length})')),
      ]);
    }
    final colors = Theme.of(context).colorScheme;
    final names = groups.keys.where((name)=>name!=me).toList().reversed;
    bool unseen(String name) => groups[name]!.any((row)=>row['viewed']==null);
    final ordered = [...names.where(unseen),...names.where((name)=>!unseen(name))];
    return SizedBox(height:90,child:ListView.builder(
      scrollDirection:Axis.horizontal,padding:const EdgeInsets.symmetric(horizontal:10),
      itemCount:ordered.length+1,itemBuilder:(_,index) {
        final own = index==0;
        final name = own ? me : ordered[index-1];
        final empty = own && mine.isEmpty;
        return SizedBox(width:84,child:InkWell(
          onTap:empty ? add : ()=>view(name),
          borderRadius:BorderRadius.circular(14),
          child:Column(mainAxisAlignment:MainAxisAlignment.center,children:[
            Container(padding:const EdgeInsets.all(3),decoration:BoxDecoration(
              shape:BoxShape.circle,border:Border.all(width:2.5,
                color:empty || !own && unseen(name) ? colors.primary : colors.outlineVariant)),
              child:empty ? CircleAvatar(radius:22,backgroundColor:colors.primaryContainer,
                child:const Icon(Icons.add)) :
                Avatar(widget.api,name,own ? widget.avatar : groups[name]!.last['avatar'],radius:22)),
            const SizedBox(height:4),
            Text(own ? (empty ? 'Add story' : 'My story') : name,
              style:Theme.of(context).textTheme.bodySmall,maxLines:1,overflow:TextOverflow.ellipsis),
          ])));
      }));
  }
}

Widget _preview(StoryMedia media, {VoidCallback? ended}) =>
    media.mime.startsWith('video/') ? Movie(media.bytes,media.mime,onEnded:ended) :
    Image.memory(media.bytes,fit:BoxFit.contain,errorBuilder:(_,__,___) =>
      const Center(child:Text('Cannot display this photo.')));

class _Composer extends StatefulWidget {
  final Api api;
  final StoryMedia media;
  final List<RowData> contacts;
  const _Composer(this.api,this.media,this.contacts);
  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer> {
  final selected = <String,String>{};
  String caption = '';
  String? error;
  bool busy = false;

  Future<void> post() async {
    setState(() { busy=true; error=null; });
    try {
      await widget.api.postStory((bytes:widget.media.bytes,mime:widget.media.mime,
        caption:caption.trim()),Map.of(selected));
      if (mounted) Navigator.pop(context,true);
    } catch (e) {
      if (mounted) setState(() {
        busy=false;
        error=e is Problem || e is KeyProblem ? e.toString() : 'Could not post. Try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(canPop:!busy,child:Scaffold(
    appBar:AppBar(title:const Text('New story')),
    body:SafeArea(child:Center(child:SizedBox(width:560,child:Column(children:[
      Expanded(child:ListView(padding:const EdgeInsets.all(16),children:[
        ClipRRect(borderRadius:BorderRadius.circular(18),child:ColoredBox(
          color:Colors.black,child:SizedBox(height:280,child:_preview(widget.media)))),
        const SizedBox(height:16),
        TextField(enabled:!busy,maxLength:280,maxLines:2,
          decoration:const InputDecoration(hintText:'Add a caption…'),
          onChanged:(value)=>caption=value),
        Text('Who can see this?',style:Theme.of(context).textTheme.titleMedium),
        const Text('Visible for 24 hours. Only you can see the viewer list.'),
        if (widget.contacts.isEmpty) const Text('Start a chat to share with someone.'),
        for (final row in widget.contacts)
          CheckboxListTile(contentPadding:EdgeInsets.zero,title:Text('@'+row['name']),
            value:selected.containsKey(row['name']),
            onChanged:busy ? null : (value)=>setState(() {
              if (value==true) { selected[row['name']]=row['publicKey']; }
              else { selected.remove(row['name']); }
            })),
      ])),
      if (error!=null) Text(error!,style:TextStyle(color:Theme.of(context).colorScheme.error)),
      if (busy) const LinearProgressIndicator(),
      Padding(padding:const EdgeInsets.all(12),child:FilledButton.icon(
        icon:const Icon(Icons.send_rounded),onPressed:busy ? null : post,
        label:Text(busy ? 'Posting…' : selected.isEmpty ? 'Post for me only' :
          'Share with ${selected.length}'))),
    ]))))));
}

class _Viewer extends StatefulWidget {
  final Api api;
  final List<RowData> items;
  const _Viewer(this.api,this.items);
  @override
  State<_Viewer> createState() => _ViewerState();
}

class _ViewerState extends State<_Viewer> with SingleTickerProviderStateMixin {
  late final AnimationController progress;
  int index = 0, generation = 0;
  StoryMedia? media;
  String? error;
  bool paused = false;
  bool dialog = false;
  RowData get row => widget.items[index];
  bool get own => row['owner']==widget.api.name;
  String get path => 'stories/'+row['id'];
  bool get photo => media?.mime.startsWith('image/')==true;

  @override
  void initState() {
    super.initState();
    progress = AnimationController(vsync:this,duration:const Duration(seconds:6))
      ..addStatusListener((state) {
        if (state==AnimationStatus.completed) next();
      });
    final first = widget.items.indexWhere((r)=>r['viewed']==null);
    load(first<0 ? 0 : first);
  }

  @override
  void dispose() {
    progress.dispose();
    super.dispose();
  }

  Future<void> load(int position) async {
    final current = ++generation;
    progress.reset();
    setState(() { index=position; paused=false; media=null; error=null; });
    try {
      final result = await widget.api.readStory(row);
      if (!mounted || current!=generation) return;
      setState(()=>media=result);
      if (photo) progress.forward();
      if (!own) {
        try { await widget.api.request('$path/seen',{}); } on Problem {
          // A failed receipt should not interrupt playback.
        }
      }
    } on Problem catch (e) {
      if (mounted && current==generation) setState(()=>error=e.message);
    }
  }

  void next() {
    if (!mounted || dialog || ModalRoute.of(context)?.isCurrent!=true) return;
    if (index+1==widget.items.length) {
      Navigator.pop(context);
    } else {
      load(index+1);
    }
  }

  Future<void> manage(bool remove) async {
    if (dialog || !own) return;
    dialog=true;
    progress.stop();
    try {
      if (remove) {
        final yes = await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
          title:const Text('Delete this story?'),
          content:const Text('It will disappear for everyone.'),
          actions:[
            TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Cancel')),
            FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Delete')),
          ]));
        if (yes!=true || !mounted) return;
        await widget.api.request('$path/delete',{});
        if (mounted) Navigator.pop(context);
      } else {
        final viewers = await widget.api.rows('$path/viewers');
        if (!mounted) return;
        await showModalBottomSheet<void>(context:context,builder:(_)=>SafeArea(
          child:ListView(shrinkWrap:true,children:[
            ListTile(title:Text('Viewed by ${viewers.length}')),
            for (final entry in viewers) ListTile(leading:const Icon(Icons.visibility_outlined),
              title:Text('@'+entry['viewer'])),
          ])));
      }
    } on Problem catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(e.message)));
    } finally {
      dialog=false;
      if (mounted && photo && !paused) progress.forward();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = ThemeData.dark();
    final created = DateTime.fromMillisecondsSinceEpoch(row['created']);
    final time = TimeOfDay.fromDateTime(created).format(context);
    return Theme(data:colors,child:Scaffold(backgroundColor:Colors.black,
      body:SafeArea(child:Center(child:SizedBox(width:640,child:Column(children:[
        AnimatedBuilder(animation:progress,builder:(_,__)=>Row(children:[
          for (int i=0;i<widget.items.length;i++) Expanded(child:Padding(
            padding:const EdgeInsets.all(2),child:LinearProgressIndicator(
              minHeight:3,color:Colors.white,backgroundColor:Colors.white24,
              value:i<index ? 1 : i>index ? 0 : photo ? progress.value : media==null ? 0 : 1))),
        ])),
        Row(children:[
          const SizedBox(width:12),
          Avatar(widget.api,row['owner'],row['avatar'],radius:16),
          const SizedBox(width:10),
          Expanded(child:Text((own ? 'My story' : '@'+row['owner'])+' · '+time,
            overflow:TextOverflow.ellipsis)),
          if (photo) IconButton(tooltip:paused ? 'Play' : 'Pause',
            icon:Icon(paused ? Icons.play_arrow : Icons.pause),onPressed:(){
              setState(()=>paused=!paused);
              if (paused) { progress.stop(); } else { progress.forward(); }
            }),
          CloseButton(onPressed:()=>Navigator.pop(context)),
        ]),
        Expanded(child:GestureDetector(behavior:HitTestBehavior.opaque,
          onTapUp:!photo ? null : (event) {
            if (event.localPosition.dx<90 && index>0) { load(index-1); } else { next(); }
          },
          child:SizedBox.expand(child:media!=null ?
            KeyedSubtree(key:ValueKey(row['id']),child:_preview(media!,ended:next)) :
            Center(child:error==null ? const CircularProgressIndicator() :
              TextButton(onPressed:()=>load(index),child:Text('$error Retry')))))),
        if (media?.caption.isNotEmpty==true) ConstrainedBox(
          constraints:const BoxConstraints(maxHeight:110),
          child:SingleChildScrollView(padding:const EdgeInsets.all(12),
            child:Text(media!.caption,textAlign:TextAlign.center))),
        Row(mainAxisAlignment:MainAxisAlignment.spaceEvenly,children:[
          IconButton(tooltip:'Previous story',onPressed:index==0 ? null : ()=>load(index-1),
            icon:const Icon(Icons.chevron_left)),
          if (own) ...[
            IconButton(tooltip:'Viewers',onPressed:()=>manage(false),icon:const Icon(Icons.visibility_outlined)),
            IconButton(tooltip:'Delete story',onPressed:()=>manage(true),icon:const Icon(Icons.delete_outline)),
          ] else const Flexible(child:Text('Your view is visible to the author.',style:TextStyle(fontSize:12))),
          IconButton(tooltip:'Next story',onPressed:next,icon:const Icon(Icons.chevron_right)),
        ]),
      ]))))));
  }
}
