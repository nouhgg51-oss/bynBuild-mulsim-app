import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

const _api = 'https://catbox.moe/user/api.php';
const _maxBytes = 200 * 1024 * 1024;
const _seed = Color(0xFF5B5BD6);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const App());
}

ThemeData _theme(Brightness b) => ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: _seed, brightness: b),
      snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    );

class App extends StatelessWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'سحابتي',
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        themeMode: ThemeMode.system,
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        home: const Home(),
      );
}

enum Kind { image, video, doc, other }

extension KindX on Kind {
  String get label => const {
        Kind.image: 'صور',
        Kind.video: 'فيديو',
        Kind.doc: 'مستندات',
        Kind.other: 'أخرى',
      }[this]!;
  IconData get icon => const {
        Kind.image: Icons.image_rounded,
        Kind.video: Icons.movie_rounded,
        Kind.doc: Icons.description_rounded,
        Kind.other: Icons.insert_drive_file_rounded,
      }[this]!;
  Color get color => const {
        Kind.image: Color(0xFF2E9E6B),
        Kind.video: Color(0xFFE05A47),
        Kind.doc: Color(0xFF3B7DDD),
        Kind.other: Color(0xFF8A6FD1),
      }[this]!;
}

Kind kindOf(String name) {
  final e = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  if (['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic'].contains(e)) return Kind.image;
  if (['mp4', 'mkv', 'mov', 'avi', 'webm', '3gp'].contains(e)) return Kind.video;
  if (['pdf', 'txt', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'csv', 'md'].contains(e)) return Kind.doc;
  return Kind.other;
}

String fmtSize(int b) {
  if (b < 1024) return '$b B';
  const u = ['KB', 'MB', 'GB'];
  double v = b / 1024;
  int i = 0;
  while (v >= 1024 && i < 2) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v >= 10 ? 0 : 1)} ${u[i]}';
}

String fmtDate(DateTime d) {
  String t(int n) => n.toString().padLeft(2, '0');
  return '${d.year}/${t(d.month)}/${t(d.day)}  ${t(d.hour)}:${t(d.minute)}';
}

class Item {
  Item(this.name, this.url, this.size, this.date);
  final String name, url;
  final int size;
  final DateTime date;

  Map<String, dynamic> toJson() =>
      {'n': name, 'u': url, 's': size, 'd': date.millisecondsSinceEpoch};

  factory Item.fromJson(Map<String, dynamic> j) => Item(
        j['n'] as String,
        j['u'] as String,
        j['s'] as int,
        DateTime.fromMillisecondsSinceEpoch(j['d'] as int),
      );
}

class Task {
  Task(this.name, this.size, this.path);
  final String name, path;
  final int size;
  double progress = 0;
  String? error;
  CancelToken token = CancelToken();
}

class Home extends StatefulWidget {
  const Home({super.key});

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 20),
    receiveTimeout: const Duration(seconds: 90),
    validateStatus: (_) => true,
  ));
  final List<Item> _items = [];
  final List<Task> _tasks = [];
  String _q = '';
  Kind? _filter;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString('items');
      if (raw == null) return;
      final l = jsonDecode(raw) as List;
      if (!mounted) return;
      setState(() => _items
        ..clear()
        ..addAll(l.map((e) => Item.fromJson(e as Map<String, dynamic>))));
    } catch (_) {}
  }

  Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('items', jsonEncode(_items.map((e) => e.toJson()).toList()));
    } catch (_) {}
  }

  void _msg(String s) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(s)));
  }

  Future<void> _pick() async {
    FilePickerResult? r;
    try {
      r = await FilePicker.platform.pickFiles(allowMultiple: true);
    } catch (_) {
      _msg('تعذر فتح منتقي الملفات');
      return;
    }
    if (r == null) return;
    for (final f in r.files) {
      final path = f.path;
      if (path == null) continue;
      if (f.size > _maxBytes) {
        _msg('الملف ${f.name} أكبر من 200 ميجابايت');
        continue;
      }
      final t = Task(f.name, f.size, path);
      setState(() => _tasks.insert(0, t));
      _upload(t);
    }
  }

  Future<void> _upload(Task t) async {
    setState(() {
      t.error = null;
      t.progress = 0;
      t.token = CancelToken();
    });
    try {
      final form = FormData.fromMap({
        'reqtype': 'fileupload',
        'fileToUpload': await MultipartFile.fromFile(t.path, filename: t.name),
      });
      final r = await _dio.post<String>(
        _api,
        data: form,
        cancelToken: t.token,
        options: Options(responseType: ResponseType.plain),
        onSendProgress: (s, total) {
          if (total > 0 && mounted) setState(() => t.progress = s / total);
        },
      );
      final body = (r.data ?? '').trim();
      if (r.statusCode != 200 || !body.startsWith('https://')) {
        final short = body.length > 80 ? body.substring(0, 80) : body;
        throw Exception(short.isEmpty ? 'رفض الخادم الملف (${r.statusCode})' : short);
      }
      if (!mounted) return;
      setState(() {
        _tasks.remove(t);
        _items.insert(0, Item(t.name, body, t.size, DateTime.now()));
      });
      await _save();
      _msg('تم رفع ${t.name}');
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) return;
      final offline = e.type == DioExceptionType.connectionError ||
          e.type == DioExceptionType.connectionTimeout;
      if (mounted) {
        setState(() => t.error = offline ? 'لا يوجد اتصال بالإنترنت' : 'فشل الرفع، حاول مرة أخرى');
      }
    } catch (e) {
      final s = e.toString().replaceFirst('Exception: ', '');
      if (mounted) setState(() => t.error = s);
    }
  }

  void _cancel(Task t) {
    t.token.cancel();
    setState(() => _tasks.remove(t));
  }

  Future<void> _copy(Item i) async {
    await Clipboard.setData(ClipboardData(text: i.url));
    _msg('تم نسخ الرابط');
  }

  Future<void> _open(Item i) async {
    try {
      final ok = await launchUrl(Uri.parse(i.url), mode: LaunchMode.externalApplication);
      if (!ok) _msg('تعذر فتح الرابط');
    } catch (_) {
      _msg('تعذر فتح الرابط');
    }
  }

  Future<void> _delete(Item i) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('حذف من السجل'),
        content: const Text(
            'سيُحذف الملف من سجلك في التطبيق فقط. يبقى الرابط يعمل لمن يملكه.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('حذف')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _items.remove(i));
    await _save();
  }

  void _sheet(Item i) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (c) {
        Widget act(IconData ic, String t, VoidCallback f) => ListTile(
              leading: Icon(ic),
              title: Text(t),
              onTap: () {
                Navigator.pop(c);
                f();
              },
            );
        return SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Text(i.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(i.url, textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12)),
              ),
            ),
            act(Icons.link_rounded, 'نسخ الرابط', () => _copy(i)),
            act(Icons.share_rounded, 'مشاركة', () => Share.share(i.url, subject: i.name)),
            act(Icons.open_in_new_rounded, 'فتح', () => _open(i)),
            act(Icons.delete_outline_rounded, 'حذف من السجل', () => _delete(i)),
          ]),
        );
      },
    );
  }

  BoxDecoration _box(ColorScheme cs) => BoxDecoration(
        color: cs.surfaceContainerHighest.withOpacity(0.5),
        borderRadius: BorderRadius.circular(18),
      );

  Widget _stat(IconData ic, String v, String l) => Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(0.16),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(children: [
            Icon(ic, color: Colors.white, size: 26),
            const SizedBox(width: 10),
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(v, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800)),
              Text(l, style: TextStyle(color: Colors.white.withOpacity(0.85), fontSize: 12)),
            ]),
          ]),
        ),
      );

  Widget _header() {
    final total = _items.fold<int>(0, (a, e) => a + e.size);
    return Container(
      padding: EdgeInsets.fromLTRB(20, MediaQuery.of(context).padding.top + 22, 20, 24),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF4338CA), Color(0xFF7C5CE6)],
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
        ),
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(32)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: Colors.white.withOpacity(0.18), shape: BoxShape.circle),
            child: const Icon(Icons.cloud_done_rounded, color: Colors.white, size: 28),
          ),
          const SizedBox(width: 12),
          const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('سحابتي', style: TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w800)),
            Text('ارفع ملفاتك وشاركها برابط مباشر', style: TextStyle(color: Colors.white70, fontSize: 13)),
          ]),
        ]),
        const SizedBox(height: 20),
        Row(children: [
          _stat(Icons.folder_rounded, '${_items.length}', 'ملف مرفوع'),
          const SizedBox(width: 12),
          _stat(Icons.storage_rounded, fmtSize(total), 'الحجم الكلي'),
        ]),
      ]),
    );
  }

  Widget _dropZone(ColorScheme cs) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
        child: InkWell(
          borderRadius: BorderRadius.circular(22),
          onTap: _pick,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 26),
            decoration: BoxDecoration(
              color: cs.primary.withOpacity(0.06),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: cs.primary.withOpacity(0.35), width: 1.5),
            ),
            child: Column(children: [
              Icon(Icons.cloud_upload_outlined, size: 46, color: cs.primary),
              const SizedBox(height: 8),
              const Text('اضغط لاختيار الملفات', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text('يمكنك اختيار عدة ملفات • حتى 200 ميجابايت للملف',
                  style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
            ]),
          ),
        ),
      );

  Widget _taskCard(Task t) {
    final cs = Theme.of(context).colorScheme;
    final failed = t.error != null;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 12),
      decoration: _box(cs),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Text(t.name,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          if (failed) IconButton(onPressed: () => _upload(t), icon: const Icon(Icons.refresh_rounded)),
          IconButton(onPressed: () => _cancel(t), icon: const Icon(Icons.close_rounded)),
        ]),
        Padding(
          padding: const EdgeInsets.only(left: 8),
          child: failed
              ? Text(t.error!, style: TextStyle(color: cs.error, fontSize: 12.5))
              : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  LinearProgressIndicator(
                    value: t.progress < 1 ? t.progress : null,
                    minHeight: 6,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  const SizedBox(height: 6),
                  Text('${(t.progress * 100).toInt()}%  •  ${fmtSize(t.size)}',
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                ]),
        ),
      ]),
    );
  }

  Widget _leading(Item i) {
    final k = kindOf(i.name);
    final icon = Container(
      width: 52,
      height: 52,
      decoration: BoxDecoration(color: k.color.withOpacity(0.14), borderRadius: BorderRadius.circular(14)),
      child: Icon(k.icon, color: k.color),
    );
    if (k != Kind.image) return icon;
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Image.network(i.url,
          width: 52, height: 52, fit: BoxFit.cover, cacheWidth: 160, errorBuilder: (_, __, ___) => icon),
    );
  }

  Widget _tile(Item i) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: _box(cs),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        onTap: () => _sheet(i),
        leading: _leading(i),
        title: Text(i.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text('${fmtSize(i.size)}  •  ${fmtDate(i.date)}', style: const TextStyle(fontSize: 12)),
        trailing: IconButton(icon: const Icon(Icons.link_rounded), onPressed: () => _copy(i)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final shown = _items
        .where((e) =>
            (_filter == null || kindOf(e.name) == _filter) &&
            e.name.toLowerCase().contains(_q.toLowerCase()))
        .toList();

    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _pick,
        icon: const Icon(Icons.add_rounded),
        label: const Text('رفع ملفات'),
      ),
      body: CustomScrollView(slivers: [
        SliverToBoxAdapter(child: _header()),
        SliverToBoxAdapter(child: _dropZone(cs)),
        if (_tasks.isNotEmpty)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
            sliver: SliverList(delegate: SliverChildBuilderDelegate((c, i) => _taskCard(_tasks[i]), childCount: _tasks.length)),
          ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('ملفاتي', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              const SizedBox(height: 10),
              TextField(
                onChanged: (v) => setState(() => _q = v),
                decoration: InputDecoration(
                  hintText: 'ابحث عن ملف',
                  prefixIcon: const Icon(Icons.search_rounded),
                  filled: true,
                  fillColor: cs.surfaceContainerHighest.withOpacity(0.5),
                  contentPadding: const EdgeInsets.symmetric(vertical: 0),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
                ),
              ),
              const SizedBox(height: 10),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: [
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: ChoiceChip(
                      label: const Text('الكل'),
                      selected: _filter == null,
                      onSelected: (_) => setState(() => _filter = null),
                    ),
                  ),
                  for (final k in Kind.values)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: ChoiceChip(
                        label: Text(k.label),
                        selected: _filter == k,
                        onSelected: (_) => setState(() => _filter = k),
                      ),
                    ),
                ]),
              ),
            ]),
          ),
        ),
        if (shown.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 40),
              child: Column(children: [
                Icon(Icons.folder_open_rounded, size: 60, color: cs.onSurfaceVariant.withOpacity(0.5)),
                const SizedBox(height: 10),
                Text(_items.isEmpty ? 'لا توجد ملفات بعد' : 'لا نتائج مطابقة',
                    style: TextStyle(color: cs.onSurfaceVariant)),
              ]),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
            sliver: SliverList(delegate: SliverChildBuilderDelegate((c, i) => _tile(shown[i]), childCount: shown.length)),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 100)),
      ]),
    );
  }
}
