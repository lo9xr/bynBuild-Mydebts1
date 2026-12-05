import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ───────────────────────── النماذج ─────────────────────────

int _uidC = 0;
String uid() => '${DateTime.now().microsecondsSinceEpoch}${_uidC++}';

class Tx {
  String id, note;
  int no;
  bool inc; // true = وارد (+) ، false = منصرف (−)
  double amount;
  DateTime date;
  Tx({required this.id, required this.no, required this.inc, required this.amount, required this.date, this.note = ''});

  Map<String, dynamic> toJson() => {'id': id, 'no': no, 'inc': inc, 'amount': amount, 'date': date.toIso8601String(), 'note': note};
  factory Tx.fromJson(Map<String, dynamic> j) => Tx(
      id: (j['id'] ?? uid()).toString(),
      no: (j['no'] as num?)?.toInt() ?? 0,
      inc: j['inc'] as bool,
      amount: (j['amount'] as num).toDouble(),
      date: DateTime.parse(j['date'] as String),
      note: (j['note'] ?? '') as String);
}

class Account {
  String id, name, phone, group;
  int no;
  bool debtor; // true = مدينون (لي عندهم) ، false = دائنون (لهم عندي)
  DateTime created;
  List<Tx> txs;
  Account({required this.id, required this.no, required this.name, this.phone = '', this.group = '', required this.debtor, required this.created, List<Tx>? txs}) : txs = txs ?? [];

  double get balance => txs.fold(0.0, (s, t) => s + (t.inc ? t.amount : -t.amount));
  DateTime get last => txs.fold(created, (m, t) => t.date.isAfter(m) ? t.date : m);

  Map<String, dynamic> toJson() => {
        'id': id, 'no': no, 'name': name, 'phone': phone, 'group': group, 'debtor': debtor,
        'created': created.toIso8601String(), 'txs': txs.map((t) => t.toJson()).toList(),
      };
  factory Account.fromJson(Map<String, dynamic> j) => Account(
      id: j['id'] as String,
      no: (j['no'] as num).toInt(),
      name: j['name'] as String,
      phone: (j['phone'] ?? '') as String,
      group: (j['group'] ?? '') as String,
      debtor: j['debtor'] as bool,
      created: DateTime.parse(j['created'] as String),
      txs: ((j['txs'] ?? []) as List).map((e) => Tx.fromJson(Map<String, dynamic>.from(e as Map))).toList());
}

class Data {
  List<Account> accounts;
  List<String> groups, tags;
  Data(this.accounts, this.groups, this.tags);
}

const _bad = 'الملف ليس نسخة احتياطية صالحة';

Data parseData(String s) {
  Object? m;
  try {
    m = jsonDecode(s);
  } catch (_) {
    throw const FormatException(_bad);
  }
  if (m is! Map) throw const FormatException(_bad);
  try {
    if (m['accounts'] is List) {
      return Data(
          (m['accounts'] as List).map((e) => Account.fromJson(Map<String, dynamic>.from(e as Map))).toList(),
          List<String>.from((m['groups'] ?? []) as List),
          List<String>.from((m['tags'] ?? []) as List));
    }
    if (m['debts'] is List) return _migrate(m['debts'] as List); // نسخ الإصدار القديم
  } catch (_) {
    throw const FormatException('بيانات النسخة الاحتياطية تالفة');
  }
  throw const FormatException(_bad);
}

Data _migrate(List debts) {
  final map = <String, Account>{};
  int an = 0, tn = 0;
  for (final e in debts) {
    final j = Map<String, dynamic>.from(e as Map);
    final name = (j['name'] as String).trim();
    final mine = j['mine'] as bool;
    final d0 = DateTime.parse(j['date'] as String);
    final a = map.putIfAbsent('$name|$mine', () => Account(id: uid(), no: ++an, name: name, phone: (j['phone'] ?? '') as String, debtor: mine, created: d0));
    final adds = ((j['additions'] ?? []) as List).cast<Map>();
    final pays = ((j['payments'] ?? []) as List).cast<Map>();
    final base = (j['amount'] as num).toDouble() - adds.fold(0.0, (s, x) => s + (x['amount'] as num).toDouble());
    if (base > 0.005) a.txs.add(Tx(id: uid(), no: ++tn, inc: true, amount: base, date: d0, note: (j['note'] ?? '') as String));
    for (final x in adds) {
      a.txs.add(Tx(id: uid(), no: ++tn, inc: true, amount: (x['amount'] as num).toDouble(), date: DateTime.parse(x['date'] as String), note: (x['note'] ?? '') as String));
    }
    for (final x in pays) {
      a.txs.add(Tx(id: uid(), no: ++tn, inc: false, amount: (x['amount'] as num).toDouble(), date: DateTime.parse(x['date'] as String), note: (x['note'] ?? '') as String));
    }
  }
  return Data(map.values.toList(), [], []);
}

// ───────────────────────── التخزين ─────────────────────────

class Store extends ChangeNotifier {
  List<Account> accounts = [];
  List<String> groups = [], tags = [];
  int sort = 0;
  int theme = 0;
  int font = 0;
  int glassLevel = 1;
  bool glass = false;
  bool showZero = true;
  String? groupFilter;
  final String currency = 'د.ع';

  int cmpFor(int mode, Account a, Account b) {
    int c;
    switch (mode) {
      case 0:
        c = a.name.compareTo(b.name);
        break;
      case 1:
        c = b.balance.compareTo(a.balance);
        break;
      case 2:
        c = b.last.compareTo(a.last);
        break;
      default:
        c = a.no.compareTo(b.no);
    }
    return c != 0 ? c : a.no.compareTo(b.no);
  }

  /// يثبّت الترتيب الحالي كترتيب يدوي (ترتيب القائمة نفسها) ثم يمكن تحريك الحسابات
  void toManual() {
    if (sort == 4) return;
    accounts.sort((a, b) => cmpFor(sort, a, b));
    sort = 4;
  }

  int get nextAccNo => accounts.fold(0, (m, a) => math.max(m, a.no)) + 1;
  int get nextTxNo => accounts.fold(0, (m, a) => a.txs.fold(m, (x, t) => math.max(x, t.no))) + 1;

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    sort = p.getInt('sort') ?? 0;
    theme = p.getInt('theme') ?? 0;
    font = p.getInt('font') ?? 0;
    glassLevel = p.getInt('glassLevel') ?? 1;
    glass = p.getBool('glass') ?? false;
    showZero = p.getBool('showZero') ?? true;
    try {
      String? raw = p.getString('data');
      if (raw == null && p.getString('debts') != null) {
        raw = jsonEncode({'debts': jsonDecode(p.getString('debts')!)});
      }
      if (raw != null) {
        final d = parseData(raw);
        accounts = d.accounts;
        groups = d.groups;
        tags = d.tags;
      }
    } catch (_) {}
    notifyListeners();
  }

  Future<File> autoFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/auto_backup.json');
  }

  String exportJson() => jsonEncode({
        'app': 'debt_book', 'version': 2, 'exported': DateTime.now().toIso8601String(),
        'accounts': accounts.map((a) => a.toJson()).toList(), 'groups': groups, 'tags': tags,
      });

  Future<void> save() async {
    notifyListeners();
    final p = await SharedPreferences.getInstance();
    await p.setString('data', exportJson());
    await p.setInt('sort', sort);
    await p.setInt('theme', theme);
    await p.setInt('font', font);
    await p.setInt('glassLevel', glassLevel);
    await p.setBool('glass', glass);
    await p.setBool('showZero', showZero);
    try {
      await (await autoFile()).writeAsString(exportJson());
    } catch (_) {}
  }

  Future<void> setTheme(int i) async {
    theme = i;
    await save();
  }

  void setGroup(String? g) {
    groupFilter = g;
    notifyListeners();
  }

  void addTag(String t) {
    t = t.trim();
    if (t.isEmpty) return;
    tags.remove(t);
    tags.insert(0, t);
    if (tags.length > 30) tags = tags.sublist(0, 30);
  }

  Future<void> clearAll() async {
    accounts = [];
    groups = [];
    tags = [];
    groupFilter = null;
    await save();
  }

  /// يعيد عدد الحسابات المستوردة، ويرمي FormatException إذا كان الملف غير صالح.
  Future<int> importJson(String s, {required bool replace}) async {
    final d = parseData(s);
    int n;
    if (replace) {
      accounts = d.accounts;
      groups = d.groups;
      tags = d.tags;
      n = d.accounts.length;
    } else {
      final ids = accounts.map((a) => a.id).toSet();
      final add = d.accounts.where((a) => !ids.contains(a.id)).toList();
      accounts.addAll(add);
      for (final g in d.groups) {
        if (!groups.contains(g)) groups.add(g);
      }
      for (final t in d.tags) {
        if (!tags.contains(t)) tags.add(t);
      }
      n = add.length;
    }
    groupFilter = null;
    await save();
    return n;
  }
}

final store = Store();
Account? findAcc(String id) => store.accounts.where((a) => a.id == id).firstOrNull;

// ───────────────────────── أدوات مساعدة ─────────────────────────

final _numFmt = NumberFormat('#,##0.##', 'en');
final _dateFmt = DateFormat('yyyy/MM/dd', 'en');
final _rptDate = DateFormat('yyyy/M/d', 'en');
String fnum(double v) => _numFmt.format(v);
String westernDigits(String s) {
  const ar = '٠١٢٣٤٥٦٧٨٩';
  for (var i = 0; i < 10; i++) {
    s = s.replaceAll(ar[i], '$i');
  }
  return s;
}
String fdate(DateTime d) => _dateFmt.format(d);
String ftime(DateTime d) {
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  return '$h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'ص' : 'م'}';
}

// الحركات المستوردة من النسخ القديمة تحمل تاريخًا بلا وقت (00:00)
bool hasTime(DateTime d) => !(d.hour == 0 && d.minute == 0 && d.second == 0 && d.millisecond == 0);
String fdt(DateTime d) => hasTime(d) ? '${fdate(d)}  ${ftime(d)}' : fdate(d);
Text numText(String s, {TextStyle? style}) => Text(s, style: style, textDirection: TextDirection.ltr);

void toast(BuildContext c, String m) => ScaffoldMessenger.of(c)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(m)));

Future<bool> confirm(BuildContext c, String title, String msg, {String ok = 'نعم'}) async {
  final r = await showDialog<bool>(
    context: c,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(msg),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('لا')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ok)),
      ],
    ),
  );
  return r ?? false;
}

Future<bool> confirmDelete(BuildContext c, String what) =>
    confirm(c, 'تأكيد الحذف', 'هل أنت متأكد من الحذف؟\n$what');

Future<String?> askText(BuildContext c, String title, String label, [String initial = '']) async {
  final ctl = TextEditingController(text: initial);
  final r = await showDialog<String>(
    context: c,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(controller: ctl, autofocus: true, decoration: InputDecoration(labelText: label)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
        FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: const Text('حفظ')),
      ],
    ),
  );
  return (r == null || r.isEmpty) ? null : r;
}

const kBrand = Color(0xFFD32F2F);

class Pal {
  final Brightness b;
  final Color bg, bar, card, dialog, drawer, fill, line, line2, line3, muted, text, name, green, red, orange, seed, ind;
  const Pal({
    required this.b, required this.bg, required this.bar, required this.card, required this.dialog, required this.drawer,
    required this.fill, required this.line, required this.line2, required this.line3, required this.muted, required this.text,
    required this.name, required this.green, required this.red, required this.orange, required this.seed, required this.ind,
  });
}

/// 0 = داكن ، 1 = أبيض ، 2 = أحمر غامق
const kPals = <Pal>[
  Pal(b: Brightness.dark, bg: Colors.black, bar: Color(0xFF121212), card: Color(0xFF181818), dialog: Color(0xFF1E1E1E), drawer: Color(0xFF121212),
      fill: Colors.white10, line: Colors.white12, line2: Colors.white24, line3: Colors.white70, muted: Color(0xFFBDBDBD), text: Colors.white,
      name: Color(0xFF64B5F6), green: Color(0xFF4CC38A), red: Color(0xFFFF6B5E), orange: Color(0xFFFFA726), seed: Color(0xFFD32F2F), ind: Color(0xFFD32F2F)),
  Pal(b: Brightness.light, bg: Color(0xFFF3F5F8), bar: Colors.white, card: Colors.white, dialog: Colors.white, drawer: Colors.white,
      fill: Color(0x14000000), line: Color(0x1F000000), line2: Color(0x33000000), line3: Color(0x8A000000), muted: Color(0xFF5F6368), text: Color(0xFF1B1B1F),
      name: Color(0xFF1565C0), green: Color(0xFF1E8E5A), red: Color(0xFFC62828), orange: Color(0xFFE65100), seed: Color(0xFFD32F2F), ind: Color(0xFFD32F2F)),
  Pal(b: Brightness.dark, bg: Color(0xFF1F0608), bar: Color(0xFF5A0F14), card: Color(0xFF3A1114), dialog: Color(0xFF3A1114), drawer: Color(0xFF2A0A0C),
      fill: Color(0x1FFFFFFF), line: Color(0x2EFFFFFF), line2: Color(0x45FFFFFF), line3: Color(0xB3FFFFFF), muted: Color(0xFFE0B8B8), text: Color(0xFFFFF1F0),
      name: Color(0xFFFFD6A5), green: Color(0xFF7EE0A8), red: Color(0xFFFF9A90), orange: Color(0xFFFFC266), seed: Color(0xFF8E0E0E), ind: Colors.white),
];

Pal get pal => kPals[store.theme.clamp(0, kPals.length - 1)];
Color get kCard => store.glass ? (pal.b == Brightness.dark ? Colors.white.withOpacity(_gFill) : Colors.white.withOpacity(0.5 + _gFill)) : pal.card;
Color get kName => pal.name;
Color get kGreen => pal.green;
Color get kRed => pal.red;
Color get kOrange => pal.orange;
Color get kFill => pal.fill;
Color get kLine => pal.line;
Color get kLine2 => pal.line2;
Color get kLine3 => pal.line3;
Color get kMuted => pal.muted;
Color get kText => pal.text;

ThemeData buildTheme(Pal p, bool glass, String? family) => ThemeData(
      useMaterial3: true,
      fontFamily: family,
      brightness: p.b,
      colorScheme: ColorScheme.fromSeed(seedColor: p.seed, brightness: p.b, surface: p.bg),
      scaffoldBackgroundColor: p.bg,
      appBarTheme: AppBarTheme(centerTitle: false, backgroundColor: glass ? p.bar.withOpacity(0.55) : p.bar, foregroundColor: p.text, surfaceTintColor: Colors.transparent, scrolledUnderElevation: 0),
      drawerTheme: DrawerThemeData(backgroundColor: p.drawer),
      dialogTheme: DialogTheme(backgroundColor: p.dialog),
      popupMenuTheme: PopupMenuThemeData(color: p.dialog, surfaceTintColor: Colors.transparent),
      chipTheme: glass ? ChipThemeData(backgroundColor: p.text.withOpacity(0.08), side: BorderSide(color: p.text.withOpacity(0.22)), shape: const StadiumBorder(), labelStyle: TextStyle(color: p.text)) : null,
      dividerColor: p.line,
      inputDecorationTheme: InputDecorationTheme(border: OutlineInputBorder(borderRadius: BorderRadius.circular(10))),
    );

class FontOpt {
  final String name;
  final String? family;
  const FontOpt(this.name, this.family);
}

const kFonts = <FontOpt>[
  FontOpt('IBM Plex Sans Arabic', 'IBMPlexSansArabic'),
  FontOpt('Tajawal — تجوال', 'Tajawal'),
  FontOpt('Almarai — المراعي', 'Almarai'),
  FontOpt('Amiri — أميري (نسخ كلاسيكي)', 'Amiri'),
  FontOpt('خط الهاتف (الافتراضي للنظام)', 'sans-serif'),
];

final _themes = <int, ThemeData>{};
ThemeData themeFor() {
  final t = store.theme.clamp(0, kPals.length - 1);
  final f = store.font.clamp(0, kFonts.length - 1);
  return _themes.putIfAbsent(t * 100 + (store.glass ? 10 : 0) + f, () => buildTheme(kPals[t], store.glass, kFonts[f].family));
}

// ───────────────────────── الزجاج الشفاف ─────────────────────────

bool get _dark => pal.b == Brightness.dark;
double get _gFill => const [0.07, 0.12, 0.20][store.glassLevel.clamp(0, 2)];
double get _gBlur => const [6.0, 12.0, 20.0][store.glassLevel.clamp(0, 2)];

BoxDecoration glassDeco({double radius = 16, bool circle = false}) {
  final f = _gFill;
  return BoxDecoration(
    shape: circle ? BoxShape.circle : BoxShape.rectangle,
    borderRadius: circle ? null : BorderRadius.circular(radius),
    gradient: LinearGradient(
      begin: Alignment.topRight,
      end: Alignment.bottomLeft,
      colors: _dark ? [Colors.white.withOpacity(f + 0.07), Colors.white.withOpacity(f * 0.5)] : [Colors.white.withOpacity(0.55 + f), Colors.white.withOpacity(0.28 + f)],
    ),
    border: Border.all(color: _dark ? Colors.white.withOpacity(0.20) : Colors.white.withOpacity(0.9), width: 1),
  );
}

/// حاوية زجاجية: ضبابية خلفية + تدرج شفاف + حدّ لامع + ظلّ/توهّج
Widget glassBox({required Widget child, double radius = 16, Color? glow, bool circle = false}) {
  final clipped = BackdropFilter(
    filter: ImageFilter.blur(sigmaX: _gBlur, sigmaY: _gBlur),
    child: DecoratedBox(decoration: glassDeco(radius: radius, circle: circle), child: child),
  );
  return DecoratedBox(
    decoration: BoxDecoration(
      shape: circle ? BoxShape.circle : BoxShape.rectangle,
      borderRadius: circle ? null : BorderRadius.circular(radius),
      boxShadow: [BoxShadow(color: (glow ?? Colors.black).withOpacity(_dark ? 0.30 : 0.12), blurRadius: 18, offset: const Offset(0, 6))],
    ),
    child: circle ? ClipOval(child: clipped) : ClipRRect(borderRadius: BorderRadius.circular(radius), child: clipped),
  );
}

Widget gIcon(IconData i, {Color? color}) => store.glass
    ? glassBox(radius: 12, glow: color, child: SizedBox(width: 38, height: 38, child: Icon(i, size: 20, color: color ?? kMuted)))
    : Icon(i, color: color ?? kMuted);

/// خلفية كل شاشة: لون ثابت، أو تدرج مع بقع ضوئية عند تفعيل الزجاج
class GBg extends StatelessWidget {
  final Widget child;
  const GBg(this.child, {super.key});

  static const _grads = <List<Color>>[
    [Color(0xFF0A0A0F), Color(0xFF1C0A10)],
    [Color(0xFFE8EEFF), Color(0xFFFFEEF0)],
    [Color(0xFF2B0709), Color(0xFF5A0F14)],
  ];

  Widget _orb(double d, Color c, double o) => IgnorePointer(
        child: Container(width: d, height: d, decoration: BoxDecoration(shape: BoxShape.circle, gradient: RadialGradient(colors: [c.withOpacity(o), c.withOpacity(0)]))),
      );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final p = pal;
        Widget bg;
        if (!store.glass) {
          bg = ColoredBox(color: p.bg);
        } else {
          final k = p.b == Brightness.dark ? 1.0 : 0.6;
          bg = Stack(fit: StackFit.expand, children: [
            DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: _grads[store.theme.clamp(0, 2)]))),
            Positioned(top: -90, right: -70, child: _orb(300, kBrand, 0.55 * k)),
            Positioned(bottom: 140, left: -110, child: _orb(340, const Color(0xFF2962FF), 0.32 * k)),
            Positioned(bottom: -70, right: -50, child: _orb(260, const Color(0xFFFFB300), 0.20 * k)),
          ]);
        }
        return Theme(
          data: Theme.of(context).copyWith(scaffoldBackgroundColor: Colors.transparent),
          child: Stack(fit: StackFit.expand, children: [bg, child]),
        );
      },
    );
  }
}

void push(BuildContext c, Widget w) => Navigator.push(c, MaterialPageRoute(builder: (_) => GBg(w)));

// ───────────────────────── التطبيق ─────────────────────────

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await store.load();
  runApp(const DebtApp());
}

class DebtApp extends StatelessWidget {
  const DebtApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => MaterialApp(
        title: 'ديوني',
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar')],
        localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
        theme: themeFor(),
        home: const GBg(HomePage()),
      ),
    );
  }
}

// ───────────────────────── الرئيسية ─────────────────────────

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with SingleTickerProviderStateMixin {
  late final TabController tc = TabController(length: 3, vsync: this);
  final sc = TextEditingController();
  bool searching = false;
  String q = '';

  @override
  void initState() {
    super.initState();
    tc.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    tc.dispose();
    sc.dispose();
    super.dispose();
  }

  Future<void> _move(List<Account> list, int i, int d) async {
    final j = i + d;
    if (j < 0 || j >= list.length) return;
    store.toManual();
    final x = store.accounts.indexOf(list[i]);
    final y = store.accounts.indexOf(list[j]);
    final t = store.accounts[x];
    store.accounts[x] = store.accounts[y];
    store.accounts[y] = t;
    await store.save();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final g = store.groupFilter;
        final inTab = store.accounts.where((a) => (tc.index == 0 || (tc.index == 1) == a.debtor) && (g == null || a.group == g)).toList();
        double dSum = 0, cSum = 0;
        for (final a in inTab) {
          if (a.debtor) {
            dSum += a.balance;
          } else {
            cSum += a.balance;
          }
        }
        final total = tc.index == 0 ? dSum - cSum : (tc.index == 1 ? dSum : cSum);
        final idx = {for (var i = 0; i < store.accounts.length; i++) store.accounts[i].id: i};
        final list = inTab.where((a) => (store.showZero || a.balance.abs() > 0.005) && (q.isEmpty || a.name.contains(q))).toList()
          ..sort((a, b) => store.sort == 4 ? (idx[a.id] ?? 0).compareTo(idx[b.id] ?? 0) : store.cmpFor(store.sort, a, b));

        return Scaffold(
          drawer: const AppDrawer(),
          appBar: AppBar(
            title: searching
                ? TextField(controller: sc, autofocus: true, decoration: const InputDecoration(hintText: 'بحث بالاسم', border: InputBorder.none), onChanged: (v) => setState(() => q = v.trim()))
                : const Text('الرئيسية'),
            actions: [
              IconButton(
                tooltip: searching ? 'إغلاق البحث' : 'بحث',
                icon: Icon(searching ? Icons.close : Icons.search),
                onPressed: () => setState(() {
                  searching = !searching;
                  if (!searching) {
                    q = '';
                    sc.clear();
                  }
                }),
              ),
              if (!searching) IconButton(tooltip: 'المجموعات', icon: const Icon(Icons.groups_outlined), onPressed: () => push(context, const GroupsPage())),
            ],
            bottom: TabBar(
              controller: tc,
              indicatorColor: pal.ind,
              labelColor: kText,
              unselectedLabelColor: Colors.grey,
              labelStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
              tabs: const [Tab(text: 'الكل'), Tab(text: 'مدينون'), Tab(text: 'دائنون')],
            ),
          ),
          body: Column(
            children: [
              if (g != null)
                Container(
                  color: kFill,
                  padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
                  child: Row(children: [
                    const Icon(Icons.folder_outlined, size: 18),
                    const SizedBox(width: 8),
                    Expanded(child: Text('المجموعة: $g')),
                    IconButton(tooltip: 'إلغاء التصفية', icon: const Icon(Icons.close, size: 18), onPressed: () => store.setGroup(null)),
                  ]),
                ),
              Expanded(
                child: list.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.menu_book_outlined, size: 64, color: kMuted),
                            const SizedBox(height: 12),
                            Text(store.accounts.isEmpty ? 'لا توجد حسابات بعد.\nاضغط زر الإضافة لإنشاء أول حساب.' : 'لا توجد حسابات مطابقة.',
                                textAlign: TextAlign.center, style: TextStyle(color: kMuted, height: 1.6)),
                          ]),
                        ),
                      )
                    : ListView.builder(padding: const EdgeInsets.only(bottom: 90), itemCount: list.length, itemBuilder: (_, i) => _AccTile(list[i], onUp: i > 0 ? () => _move(list, i, -1) : null, onDown: i < list.length - 1 ? () => _move(list, i, 1) : null)),
              ),
            ],
          ),
          bottomNavigationBar: Container(
            decoration: BoxDecoration(color: kCard, border: Border(top: BorderSide(color: kLine2))),
            child: SafeArea(
              top: false,
              child: SizedBox(
                height: 62,
                child: Row(children: [
                  Container(
                    width: 120,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(border: Border(left: BorderSide(color: kLine2))),
                    child: Text('اجمالي', style: TextStyle(fontSize: 18, color: kMuted)),
                  ),
                  Expanded(
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      numText('${fnum(total)} ${store.currency}', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: total < 0 ? kRed : kGreen)),
                      if (tc.index == 0) Text('لي ${fnum(dSum)}  •  عليّ ${fnum(cSum)}', style: TextStyle(fontSize: 11, color: kMuted)),
                    ]),
                  ),
                ]),
              ),
            ),
          ),
          floatingActionButton: FloatingActionButton(
            tooltip: 'إضافة حساب جديد',
            onPressed: () => push(context, const AccountForm()),
            backgroundColor: store.glass ? kBrand.withOpacity(0.55) : null,
            elevation: store.glass ? 0 : null,
            shape: store.glass ? CircleBorder(side: BorderSide(color: Colors.white.withOpacity(0.45))) : null,
            child: const Icon(Icons.person_add_alt_1),
          ),
        );
      },
    );
  }
}

class _AccTile extends StatelessWidget {
  final Account a;
  final VoidCallback? onUp, onDown;
  const _AccTile(this.a, {this.onUp, this.onDown});

  static Widget get _vd => VerticalDivider(width: 1, thickness: 1, indent: 14, endIndent: 14, color: kLine);

  @override
  Widget build(BuildContext context) {
    final bal = a.balance;
    final zero = bal.abs() < 0.005;
    final c = zero ? Colors.grey : (a.debtor ? kGreen : kOrange);
    final row = Row(children: [
        PopupMenuButton<String>(
          onSelected: (v) async {
            if (v == 'stmt') {
              push(context, ReportPage(a.id));
            } else if (v == 'edit') {
              push(context, AccountForm(accId: a.id));
            } else if (v == 'up') {
              onUp?.call();
            } else if (v == 'down') {
              onDown?.call();
            } else if (v == 'del') {
              if (await confirmDelete(context, 'سيتم حذف الحساب «${a.name}» وكل حركاته نهائيًا.')) {
                store.accounts.removeWhere((x) => x.id == a.id);
                await store.save();
              }
            }
          },
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'stmt', child: Text('التقرير')),
            const PopupMenuItem(value: 'edit', child: Text('تعديل الحساب')),
            if (onUp != null) const PopupMenuItem(value: 'up', child: Text('رفع للأعلى')),
            if (onDown != null) const PopupMenuItem(value: 'down', child: Text('إنزال للأسفل')),
            const PopupMenuItem(value: 'del', child: Text('حذف الحساب')),
          ],
        ),
        _vd,
        Expanded(
          child: InkWell(
            onTap: () => push(context, ReportPage(a.id)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: kName)),
                const SizedBox(height: 4),
                Row(children: [
                  numText(fnum(bal), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: c)),
                  if (a.group.isNotEmpty) ...[const SizedBox(width: 12), Text(a.group, style: TextStyle(fontSize: 12, color: kMuted))],
                ]),
              ]),
            ),
          ),
        ),
        _vd,
        _TxBtn(Icons.add, kGreen, 'وارد', () => push(context, TxPage(a.id, true))),
        _vd,
        _TxBtn(Icons.remove, kRed, 'منصرف', () => push(context, TxPage(a.id, false))),
      ]);
    if (!store.glass) return Container(height: 92, decoration: BoxDecoration(border: Border(bottom: BorderSide(color: kLine))), child: row);
    return Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5), child: glassBox(radius: 18, child: SizedBox(height: 82, child: row)));
  }
}

class _TxBtn extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String tip;
  final VoidCallback onTap;
  const _TxBtn(this.icon, this.color, this.tip, this.onTap);

  @override
  Widget build(BuildContext context) {
    if (!store.glass) return SizedBox(width: 66, child: IconButton(tooltip: tip, onPressed: onTap, icon: Icon(icon, size: 38, color: color)));
    return SizedBox(
      width: 66,
      child: Center(
        child: Tooltip(
          message: tip,
          child: GestureDetector(onTap: onTap, child: glassBox(circle: true, glow: color, child: SizedBox(width: 44, height: 44, child: Icon(icon, size: 28, color: color)))),
        ),
      ),
    );
  }
}

// ───────────────────────── القائمة الجانبية ─────────────────────────

class AppDrawer extends StatelessWidget {
  const AppDrawer({super.key});

  static const sorts = ['حسب الاسم', 'حسب الرصيد (الأكبر أولًا)', 'حسب آخر حركة', 'حسب تاريخ الإضافة', 'ترتيب يدوي (اصعد وانزل كما تحب)'];

  @override
  Widget build(BuildContext context) {
    final nav = Navigator.of(context);
    Widget item(IconData i, String t, VoidCallback f) => ListTile(leading: gIcon(i), title: Text(t), onTap: () {
          nav.pop();
          f();
        });
    void go(Widget w) => nav.push(MaterialPageRoute(builder: (_) => GBg(w)));

    final list = ListView(padding: EdgeInsets.zero, children: [
        Container(
          width: double.infinity,
          padding: EdgeInsets.fromLTRB(16, MediaQuery.of(context).padding.top + 16, 16, 16),
          decoration: const BoxDecoration(gradient: LinearGradient(colors: [Color(0xFF8E0E0E), Color(0xFF2B0505)], begin: Alignment.topRight, end: Alignment.bottomLeft)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ClipRRect(borderRadius: BorderRadius.circular(12), child: Image.asset('assets/icon.png', width: 68, height: 68, cacheWidth: 136)),
            const SizedBox(height: 10),
            const Text('ديوني', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: Colors.white)),
          ]),
        ),
        item(Icons.person_add_alt_1, 'اضافة حساب جديد', () => go(const AccountForm())),
        item(Icons.sort, 'ترتيب الحسابات', () async {
          final r = await showDialog<int>(
            context: nav.context,
            builder: (ctx) => SimpleDialog(
              title: const Text('ترتيب الحسابات'),
              children: [
                for (var i = 0; i < sorts.length; i++)
                  ListTile(title: Text(sorts[i]), trailing: store.sort == i ? Icon(Icons.check, color: kGreen) : null, onTap: () => Navigator.pop(ctx, i)),
              ],
            ),
          );
          if (r == 4) {
            store.toManual();
            await store.save();
            nav.push(MaterialPageRoute(builder: (_) => const GBg(ManualOrderPage())));
          } else if (r != null) {
            store.sort = r;
            await store.save();
          }
        }),
        item(Icons.groups_outlined, 'مجموعات', () => go(const GroupsPage())),
        item(Icons.sell_outlined, 'وسوم التفاصيل', () => go(const TagsPage())),
        item(Icons.palette_outlined, 'المظهر', () => go(const SettingsPage())),
        item(Icons.settings_outlined, 'إعدادات', () => go(const SettingsPage())),
        item(Icons.upload_outlined, 'نسخة احتياطية', () => go(const BackupPage())),
        const Divider(),
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 4), child: Text('عن البرنامج', style: TextStyle(color: kMuted))),
        item(Icons.info, 'عن البرنامج', () {
          showAboutDialog(
            context: nav.context,
            applicationName: 'ديوني',
            applicationVersion: '1.0.0',
            applicationLegalese: 'جميع الحقوق محفوظة © سعد حمود',
            applicationIcon: ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.asset('assets/icon.png', width: 56, height: 56, cacheWidth: 112)),
            children: const [Text('تطبيق لتسجيل الديون ومتابعتها بالدينار العراقي، يعمل بدون إنترنت ويدعم النسخ الاحتياطي والاستعادة.')],
          );
        }),
        const Divider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          child: Text('جميع الحقوق محفوظة © سعد حمود', textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: kMuted)),
        ),
      ]);
    if (!store.glass) return Drawer(child: list);
    return Drawer(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: ClipRect(child: BackdropFilter(filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18), child: ColoredBox(color: pal.drawer.withOpacity(0.62), child: list))),
    );
  }
}

// ───────────────────────── إضافة / تعديل حساب ─────────────────────────

class AccountForm extends StatefulWidget {
  final String? accId;
  const AccountForm({super.key, this.accId});
  @override
  State<AccountForm> createState() => _AccountFormState();
}

class _AccountFormState extends State<AccountForm> {
  final _key = GlobalKey<FormState>();
  final name = TextEditingController(), phone = TextEditingController();
  Account? existing;
  bool debtor = true;
  String group = '';

  @override
  void initState() {
    super.initState();
    existing = widget.accId == null ? null : findAcc(widget.accId!);
    final e = existing;
    if (e != null) {
      name.text = e.name;
      phone.text = e.phone;
      debtor = e.debtor;
      group = e.group;
    } else if (store.groupFilter != null) {
      group = store.groupFilter!;
    }
  }

  @override
  void dispose() {
    name.dispose();
    phone.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_key.currentState!.validate()) return;
    final e = existing;
    if (e == null) {
      store.accounts.add(Account(id: uid(), no: store.nextAccNo, name: name.text.trim(), phone: phone.text.trim(), group: group, debtor: debtor, created: DateTime.now()));
    } else {
      e
        ..name = name.text.trim()
        ..phone = phone.text.trim()
        ..group = group
        ..debtor = debtor;
    }
    await store.save();
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(existing == null ? 'اضافة حساب جديد' : 'تعديل الحساب')),
      body: Form(
        key: _key,
        child: ListView(padding: const EdgeInsets.all(16), children: [
          TextFormField(
            controller: name,
            decoration: const InputDecoration(labelText: 'اسم الحساب', prefixIcon: Icon(Icons.person_outline)),
            validator: (v) {
              final t = (v ?? '').trim();
              if (t.isEmpty) return 'أدخل اسم الحساب';
              if (store.accounts.any((a) => a.id != existing?.id && a.name == t)) return 'يوجد حساب بنفس الاسم';
              return null;
            },
          ),
          const SizedBox(height: 14),
          DropdownButtonFormField<bool>(
            value: debtor,
            decoration: InputDecoration(labelText: 'نوع الحساب', helperText: debtor ? 'مدينون: أشخاص عليهم مبالغ لك' : 'دائنون: أشخاص لهم مبالغ عليك'),
            items: const [DropdownMenuItem(value: true, child: Text('مدينون')), DropdownMenuItem(value: false, child: Text('دائنون'))],
            onChanged: (v) => setState(() => debtor = v ?? debtor),
          ),
          const SizedBox(height: 14),
          DropdownButtonFormField<String>(
            value: store.groups.contains(group) ? group : '',
            decoration: const InputDecoration(labelText: 'المجموعة'),
            items: [const DropdownMenuItem(value: '', child: Text('بدون مجموعة')), for (final g in store.groups) DropdownMenuItem(value: g, child: Text(g))],
            onChanged: (v) => setState(() => group = v ?? ''),
          ),
          const SizedBox(height: 14),
          TextFormField(controller: phone, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'رقم الهاتف (اختياري)', prefixIcon: Icon(Icons.phone_outlined))),
          const SizedBox(height: 24),
          Row(children: [
            Expanded(child: FilledButton(onPressed: _save, style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)), child: Text(existing == null ? 'إضافة' : 'حفظ'))),
            const SizedBox(width: 12),
            Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(context), style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50)), child: const Text('إلغاء'))),
          ]),
        ]),
      ),
    );
  }
}

// ───────────────────────── التقرير ─────────────────────────

class ReportPage extends StatefulWidget {
  final String id;
  const ReportPage(this.id, {super.key});
  @override
  State<ReportPage> createState() => _ReportPageState();
}

class _ReportPageState extends State<ReportPage> {
  final sc = TextEditingController();
  bool searching = false;
  String q = '';
  int type = 0; // 0 الكل ، 1 وارد ، 2 منصرف
  String period = 'all';
  DateTimeRange? custom;
  int col = 0; // 0 تاريخ ، 1 تفاصيل ، 2 وارد ، 3 منصرف
  bool asc = true;

  static const periods = {'all': 'كل الفترات', 'today': 'اليوم', 'week': 'هذا الأسبوع', 'month': 'هذا الشهر', 'q3': 'آخر 3 أشهر', 'year': 'هذه السنة', 'custom': 'فترة مخصصة'};
  static const typeNames = ['الكل', 'وارد', 'منصرف'];

  @override
  void dispose() {
    sc.dispose();
    super.dispose();
  }

  DateTimeRange? get range {
    final n = DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    switch (period) {
      case 'today':
        return DateTimeRange(start: today, end: today);
      case 'week':
        return DateTimeRange(start: DateTime(n.year, n.month, n.day - (n.weekday + 1) % 7), end: today);
      case 'month':
        return DateTimeRange(start: DateTime(n.year, n.month, 1), end: today);
      case 'q3':
        return DateTimeRange(start: DateTime(n.year, n.month - 2, 1), end: today);
      case 'year':
        return DateTimeRange(start: DateTime(n.year, 1, 1), end: today);
      case 'custom':
        return custom;
      default:
        return null;
    }
  }

  bool get filtered => q.isNotEmpty || type != 0 || period != 'all';

  void _reset() => setState(() {
        q = '';
        type = 0;
        period = 'all';
        custom = null;
        searching = false;
        sc.clear();
      });

  List<Tx> _rows(Account a) {
    final r = range;
    final qq = westernDigits(q);
    final list = a.txs.where((t) {
      if (type == 1 && !t.inc) return false;
      if (type == 2 && t.inc) return false;
      if (r != null) {
        final d = DateTime(t.date.year, t.date.month, t.date.day);
        if (d.isBefore(r.start) || d.isAfter(r.end)) return false;
      }
      if (qq.isEmpty) return true;
      return t.note.contains(q) || _rptDate.format(t.date).contains(qq) || fnum(t.amount).contains(qq) || t.amount.toString().contains(qq);
    }).toList();
    list.sort((x, y) {
      int c;
      switch (col) {
        case 1:
          c = x.note.compareTo(y.note);
          break;
        case 2:
          c = (x.inc ? x.amount : 0.0).compareTo(y.inc ? y.amount : 0.0);
          break;
        case 3:
          c = (x.inc ? 0.0 : x.amount).compareTo(y.inc ? 0.0 : y.amount);
          break;
        default:
          c = x.date.compareTo(y.date);
          if (c == 0) c = x.no.compareTo(y.no);
      }
      return asc ? c : -c;
    });
    return list;
  }

  String _text(Account a, List<Tx> rows) {
    double inc = 0, dec = 0;
    for (final t in rows) {
      if (t.inc) {
        inc += t.amount;
      } else {
        dec += t.amount;
      }
    }
    final b = StringBuffer()
      ..writeln('ديوني — تقرير حساب: ${a.name}')
      ..writeln(a.debtor ? 'النوع: مدينون' : 'النوع: دائنون')
      ..writeln('تاريخ التقرير: ${fdt(DateTime.now())}')
      ..writeln('')
      ..writeln('التاريخ | التفاصيل | وارد | منصرف');
    for (final t in rows) {
      b.writeln('${_rptDate.format(t.date)} | ${t.note.isEmpty ? '-' : t.note} | ${fnum(t.inc ? t.amount : 0)} | ${fnum(t.inc ? 0 : t.amount)}');
    }
    b
      ..writeln('')
      ..writeln('إجمالي الوارد: ${fnum(inc)} ${store.currency}')
      ..writeln('إجمالي المنصرف: ${fnum(dec)} ${store.currency}')
      ..writeln('الرصيد: ${fnum(inc - dec)} ${store.currency}');
    return b.toString();
  }

  String _csv(List<Tx> rows) {
    String esc(String v) => '"${v.replaceAll('"', '""')}"';
    final b = StringBuffer('\uFEFF')..writeln('التاريخ,الوقت,التفاصيل,وارد,منصرف,رقم القيد');
    for (final t in rows) {
      b.writeln([_rptDate.format(t.date), hasTime(t.date) ? ftime(t.date) : '', esc(t.note), t.inc ? t.amount : 0, t.inc ? 0 : t.amount, t.no].join(','));
    }
    return b.toString();
  }

  Future<void> _share(Account a, List<Tx> rows) async {
    try {
      await Share.share(_text(a, rows), subject: 'تقرير ${a.name}');
    } catch (_) {
      if (mounted) toast(context, 'تعذرت المشاركة');
    }
  }

  Future<void> _copy(Account a, List<Tx> rows) async {
    await Clipboard.setData(ClipboardData(text: _text(a, rows)));
    if (mounted) toast(context, 'تم نسخ التقرير');
  }

  Future<void> _exportCsv(Account a, List<Tx> rows) async {
    try {
      final dir = await getTemporaryDirectory();
      final stamp = DateFormat('yyyyMMdd_HHmm', 'en').format(DateTime.now());
      final f = File('${dir.path}/dyooni_report_$stamp.csv');
      await f.writeAsString(_csv(rows));
      await Share.shareXFiles([XFile(f.path, mimeType: 'text/csv')], subject: 'تقرير ${a.name}');
    } catch (_) {
      if (mounted) toast(context, 'تعذر تصدير الملف');
    }
  }

  Future<void> _settle(Account a) async {
    final bal = a.balance;
    if (bal.abs() < 0.005) {
      toast(context, 'الرصيد صفر بالفعل');
      return;
    }
    final inc = bal < 0;
    if (!await confirm(context, 'تسديد كامل', 'سيُسجَّل ${inc ? 'وارد' : 'منصرف'} بقيمة ${fnum(bal.abs())} ${store.currency} لتصفير الرصيد. هل تريد المتابعة؟', ok: 'تسديد')) return;
    a.txs.add(Tx(id: uid(), no: store.nextTxNo, inc: inc, amount: bal.abs(), date: DateTime.now(), note: 'تسديد كامل'));
    await store.save();
    if (mounted) toast(context, 'تم تسديد الرصيد بالكامل');
  }

  Future<void> _filterSheet() async {
    var t = type;
    var p = period;
    DateTimeRange? c = custom;
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('تصفية التقرير', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              const SizedBox(height: 14),
              Text('نوع الحركة', style: TextStyle(color: kMuted)),
              const SizedBox(height: 6),
              Wrap(spacing: 8, children: [
                for (var i = 0; i < typeNames.length; i++) ChoiceChip(label: Text(typeNames[i]), selected: t == i, onSelected: (_) => setS(() => t = i)),
              ]),
              const SizedBox(height: 14),
              Text('الفترة', style: TextStyle(color: kMuted)),
              const SizedBox(height: 6),
              Wrap(spacing: 8, runSpacing: 4, children: [
                for (final e in periods.entries)
                  ChoiceChip(
                    label: Text(e.key == 'custom' && p == 'custom' && c != null ? '${fdate(c!.start)} - ${fdate(c!.end)}' : e.value),
                    selected: p == e.key,
                    onSelected: (_) async {
                      if (e.key == 'custom') {
                        final r = await showDateRangePicker(context: ctx, firstDate: DateTime(2000), lastDate: DateTime(2100), initialDateRange: c);
                        if (r != null) {
                          setS(() {
                            c = r;
                            p = 'custom';
                          });
                        }
                      } else {
                        setS(() => p = e.key);
                      }
                    },
                  ),
              ]),
              const SizedBox(height: 18),
              Row(children: [
                Expanded(
                    child: OutlinedButton(
                        onPressed: () {
                          t = 0;
                          p = 'all';
                          c = null;
                          Navigator.pop(ctx, true);
                        },
                        child: const Text('إعادة ضبط'))),
                const SizedBox(width: 10),
                Expanded(child: FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('تطبيق'))),
              ]),
            ]),
          ),
        ),
      ),
    );
    if (ok == true) {
      setState(() {
        type = t;
        period = p;
        custom = c;
      });
    }
  }

  void _rowSheet(Account a, Tx t) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${t.inc ? 'وارد' : 'منصرف'}: ${fnum(t.amount)} ${store.currency}', textDirection: TextDirection.ltr, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: t.inc ? kGreen : kRed)),
            const SizedBox(height: 10),
            Text('التاريخ: ${fdt(t.date)}'),
            const SizedBox(height: 4),
            Text('رقم القيد: ${t.no}'),
            if (t.note.isNotEmpty) ...[const SizedBox(height: 4), Text('التفاصيل: ${t.note}')],
            const SizedBox(height: 16),
            Row(children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    push(context, TxPage(a.id, t.inc, txId: t.id));
                  },
                  icon: const Icon(Icons.edit_outlined),
                  label: const Text('تعديل'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () async {
                    Navigator.pop(ctx);
                    if (await confirmDelete(context, 'سيتم حذف هذه الحركة نهائيًا.')) {
                      a.txs.removeWhere((x) => x.id == t.id);
                      await store.save();
                    }
                  },
                  icon: Icon(Icons.delete_outline, color: kRed),
                  label: Text('حذف', style: TextStyle(color: kRed)),
                ),
              ),
            ]),
            if (t.note.isNotEmpty)
              TextButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: t.note));
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (mounted) toast(context, 'تم نسخ التفاصيل');
                },
                icon: const Icon(Icons.copy_outlined, size: 18),
                label: const Text('نسخ التفاصيل'),
              ),
          ]),
        ),
      ),
    );
  }

  PopupMenuItem<String> _mi(String v, IconData i, String t, {Color? color}) =>
      PopupMenuItem<String>(value: v, child: Row(children: [Icon(i, size: 20, color: color), const SizedBox(width: 10), Text(t, style: TextStyle(color: color))]));

  Widget _h(String t, int flex, int c) => Expanded(
        flex: flex,
        child: InkWell(
          onTap: () => setState(() {
            if (col == c) {
              asc = !asc;
            } else {
              col = c;
              asc = c <= 1;
            }
          }),
          child: Container(
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(vertical: 9),
            decoration: BoxDecoration(color: store.glass ? kFill : null, border: Border.all(color: kLine3, width: 1.5)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(t, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              if (col == c) Icon(asc ? Icons.arrow_upward : Icons.arrow_downward, size: 14),
            ]),
          ),
        ),
      );

  Widget _c(int flex, Widget child) => Expanded(flex: flex, child: Padding(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10), child: Center(child: child)));

  Widget _f(int flex, String label, String v, Color c, int t) => Expanded(
        flex: flex,
        child: InkWell(
          onTap: () => setState(() => type = type == t ? 0 : t),
          child: Container(
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(vertical: 5),
            decoration: BoxDecoration(border: Border.all(color: type == t ? c : kLine3, width: type == t ? 2.5 : 1.5)),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(label, style: TextStyle(fontSize: 11, color: kMuted)),
              numText(v, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c)),
            ]),
          ),
        ),
      );

  Widget _row(Account a, Tx t) => InkWell(
        onTap: () => _rowSheet(a, t),
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: kLine3, width: 2))),
          child: Row(children: [
            _c(
                3,
                Column(mainAxisSize: MainAxisSize.min, children: [
                  numText(_rptDate.format(t.date), style: TextStyle(fontSize: 16, color: kName)),
                  if (hasTime(t.date)) Text(ftime(t.date), style: TextStyle(fontSize: 11, color: kMuted)),
                ])),
            _c(3, Text(t.note, textAlign: TextAlign.center, style: TextStyle(fontSize: 16, color: kName))),
            _c(2, numText(fnum(t.inc ? t.amount : 0), style: TextStyle(fontSize: 17, color: kGreen))),
            _c(2, numText(fnum(t.inc ? 0 : t.amount), style: TextStyle(fontSize: 17, color: kRed))),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final a = findAcc(widget.id);
        if (a == null) return const Scaffold(body: Center(child: Text('تم حذف هذا الحساب')));
        final rows = _rows(a);
        double inc = 0, dec = 0;
        for (final t in rows) {
          if (t.inc) {
            inc += t.amount;
          } else {
            dec += t.amount;
          }
        }
        final bal = inc - dec;
        final desc = [if (type != 0) typeNames[type], if (period != 'all') periods[period] ?? '', if (q.isNotEmpty) 'بحث: $q'].join(' • ');

        return Scaffold(
          appBar: AppBar(
            title: searching
                ? TextField(controller: sc, autofocus: true, decoration: const InputDecoration(hintText: 'بحث: تفاصيل أو تاريخ أو مبلغ', border: InputBorder.none), onChanged: (v) => setState(() => q = v.trim()))
                : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(a.name),
                    Text('${rows.length} حركة', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w400, color: kMuted)),
                  ]),
            actions: [
              IconButton(
                tooltip: searching ? 'إغلاق البحث' : 'بحث',
                icon: Icon(searching ? Icons.close : Icons.search, color: q.isNotEmpty ? kOrange : null),
                onPressed: () => setState(() {
                  searching = !searching;
                  if (!searching) {
                    q = '';
                    sc.clear();
                  }
                }),
              ),
              IconButton(tooltip: 'تصفية', icon: Icon(Icons.filter_alt_outlined, color: (type != 0 || period != 'all') ? kOrange : null), onPressed: _filterSheet),
              PopupMenuButton<bool>(
                tooltip: 'إضافة حركة',
                icon: const Icon(Icons.add),
                onSelected: (isInc) => push(context, TxPage(a.id, isInc)),
                itemBuilder: (_) => [
                  PopupMenuItem<bool>(value: true, child: Row(children: [Icon(Icons.add_circle_outline, color: kGreen), const SizedBox(width: 10), const Text('وارد')])),
                  PopupMenuItem<bool>(value: false, child: Row(children: [Icon(Icons.remove_circle_outline, color: kRed), const SizedBox(width: 10), const Text('منصرف')])),
                ],
              ),
              PopupMenuButton<String>(
                tooltip: 'المزيد',
                onSelected: (v) async {
                  switch (v) {
                    case 'share':
                      await _share(a, rows);
                      break;
                    case 'copy':
                      await _copy(a, rows);
                      break;
                    case 'csv':
                      await _exportCsv(a, rows);
                      break;
                    case 'settle':
                      await _settle(a);
                      break;
                    case 'edit':
                      push(context, AccountForm(accId: a.id));
                      break;
                    default:
                      if (await confirmDelete(context, 'سيتم حذف الحساب «${a.name}» وكل حركاته نهائيًا.')) {
                        store.accounts.removeWhere((x) => x.id == a.id);
                        await store.save();
                        if (context.mounted) Navigator.pop(context);
                      }
                  }
                },
                itemBuilder: (_) => [
                  _mi('share', Icons.share_outlined, 'مشاركة التقرير'),
                  _mi('copy', Icons.copy_outlined, 'نسخ التقرير'),
                  _mi('csv', Icons.table_chart_outlined, 'تصدير CSV (إكسل)'),
                  const PopupMenuDivider(),
                  _mi('settle', Icons.done_all, 'تسديد كامل'),
                  _mi('edit', Icons.edit_outlined, 'تعديل الحساب'),
                  _mi('del', Icons.delete_outline, 'حذف الحساب', color: kRed),
                ],
              ),
            ],
          ),
          body: Column(children: [
            if (filtered)
              Container(
                color: kFill,
                padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
                child: Row(children: [
                  Icon(Icons.filter_alt, size: 16, color: kOrange),
                  const SizedBox(width: 8),
                  Expanded(child: Text(desc, maxLines: 1, overflow: TextOverflow.ellipsis)),
                  TextButton(onPressed: _reset, child: const Text('إلغاء التصفية')),
                ]),
              ),
            Row(children: [_h('التاريخ', 3, 0), const SizedBox(width: 1), _h('التفاصيل', 3, 1), const SizedBox(width: 1), _h('وارد', 2, 2), const SizedBox(width: 1), _h('منصرف', 2, 3)]),
            const SizedBox(height: 8),
            Expanded(
              child: rows.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Text(filtered ? 'لا توجد حركات مطابقة للتصفية.' : 'لا توجد حركات بعد.', textAlign: TextAlign.center, style: TextStyle(color: kMuted, height: 1.6)),
                          const SizedBox(height: 16),
                          if (filtered)
                            OutlinedButton.icon(onPressed: _reset, icon: const Icon(Icons.filter_alt_off_outlined), label: const Text('إلغاء التصفية'))
                          else
                            Wrap(spacing: 10, runSpacing: 8, alignment: WrapAlignment.center, children: [
                              FilledButton.icon(onPressed: () => push(context, TxPage(a.id, true)), icon: const Icon(Icons.add), label: const Text('إضافة وارد')),
                              OutlinedButton.icon(onPressed: () => push(context, TxPage(a.id, false)), icon: const Icon(Icons.remove), label: const Text('إضافة منصرف')),
                            ]),
                        ]),
                      ),
                    )
                  : ListView.builder(
                      itemCount: rows.length + 1,
                      itemBuilder: (_, i) => i < rows.length
                          ? _row(a, rows[i])
                          : Padding(padding: const EdgeInsets.all(16), child: Text('اضغط على أي حركة لتعديلها أو حذفها، واضغط على عنوان العمود لترتيبه.', textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: kMuted))),
                    ),
            ),
          ]),
          bottomNavigationBar: Container(
            color: kCard,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: SizedBox(
                  height: 56,
                  child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Expanded(
                      flex: 6,
                      child: InkWell(
                        onTap: filtered ? _reset : null,
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: numText('الرصيد: ${fnum(bal)} ${store.currency}', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: bal.abs() < 0.005 ? Colors.grey : (a.debtor ? kGreen : kOrange))),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 1),
                    _f(2, 'وارد', fnum(inc), kGreen, 1),
                    const SizedBox(width: 1),
                    _f(2, 'منصرف', fnum(dec), kRed, 2),
                  ]),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// ───────────────────────── شاشة الحركة (وارد / منصرف) ─────────────────────────

class TxPage extends StatefulWidget {
  final String accId;
  final bool inc;
  final String? txId;
  const TxPage(this.accId, this.inc, {super.key, this.txId});
  @override
  State<TxPage> createState() => _TxPageState();
}

class _TxPageState extends State<TxPage> {
  late final Account acc;
  Tx? edit;
  late bool inc;
  late DateTime date;
  late int txNo;
  bool touched = false;
  String raw = '';
  final note = TextEditingController();

  @override
  void initState() {
    super.initState();
    acc = findAcc(widget.accId)!;
    final e = widget.txId == null ? null : acc.txs.where((t) => t.id == widget.txId).firstOrNull;
    edit = e;
    inc = e?.inc ?? widget.inc;
    date = e?.date ?? DateTime.now();
    txNo = e?.no ?? store.nextTxNo;
    if (e != null) {
      raw = e.amount % 1 == 0 ? e.amount.toInt().toString() : e.amount.toString();
      note.text = e.note;
    }
  }

  @override
  void dispose() {
    note.dispose();
    super.dispose();
  }

  String get disp {
    if (raw.isEmpty) return '0';
    final p = raw.split('.');
    final i = NumberFormat('#,##0', 'en').format(int.parse(p[0]));
    return p.length > 1 ? '$i.${p[1]}' : i;
  }

  void key(String k) {
    setState(() {
      if (k == '<') {
        if (raw.isNotEmpty) raw = raw.substring(0, raw.length - 1);
      } else if (k == '.') {
        if (!raw.contains('.')) raw = raw.isEmpty ? '0.' : '$raw.';
      } else {
        final dot = raw.indexOf('.');
        if (dot >= 0 && raw.length - dot > 2) return;
        if (raw.replaceAll('.', '').length >= 12) return;
        raw = raw == '0' ? k : raw + k;
      }
    });
  }

  Future<void> pickDate() async {
    final r = await showDatePicker(context: context, initialDate: date, firstDate: DateTime(2000), lastDate: DateTime(2100));
    if (r != null) setState(() {
      date = DateTime(r.year, r.month, r.day, date.hour, date.minute);
      touched = true;
    });
  }

  Future<void> pickTime() async {
    final r = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(date));
    if (r != null) setState(() {
      date = DateTime(date.year, date.month, date.day, r.hour, r.minute);
      touched = true;
    });
  }

  Future<void> save() async {
    final amt = double.tryParse(raw);
    if (amt == null || amt <= 0) {
      toast(context, 'أدخل المبلغ');
      return;
    }
    final n = note.text.trim();
    final e = edit;
    if (e != null) {
      e
        ..amount = amt
        ..date = date
        ..note = n;
    } else {
      acc.txs.add(Tx(id: uid(), no: txNo, inc: inc, amount: amt, date: touched ? date : DateTime.now(), note: n));
    }
    store.addTag(n);
    await store.save();
    if (mounted) Navigator.pop(context);
  }

  Widget _k(String v, {String? label, IconData? icon}) => Expanded(
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: SizedBox(
            height: 56,
            child: FilledButton.tonal(
              onPressed: () => key(v),
              onLongPress: v == '<' ? () => setState(() => raw = '') : null,
              style: FilledButton.styleFrom(
                backgroundColor: store.glass ? Colors.white.withOpacity(_dark ? 0.10 : 0.45) : const Color(0xFF1E2A38),
                foregroundColor: store.glass ? kText : Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(store.glass ? 16 : 10), side: BorderSide(color: store.glass ? Colors.white.withOpacity(0.35) : kName)),
              ),
              child: icon != null ? Icon(icon) : Text(label ?? v, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final col = inc ? const Color(0xFF1B6B3A) : const Color(0xFF9E1B1B);
    return Scaffold(
      appBar: AppBar(backgroundColor: col, foregroundColor: Colors.white, title: Text('${inc ? 'وارد' : 'منصرف'} - ${acc.name}'), actions: [
        if (edit != null)
          IconButton(
            tooltip: 'حذف الحركة',
            icon: const Icon(Icons.delete_outline),
            onPressed: () async {
              if (await confirmDelete(context, 'سيتم حذف هذه الحركة نهائيًا.')) {
                acc.txs.removeWhere((x) => x.id == edit!.id);
                await store.save();
                if (mounted) Navigator.pop(context);
              }
            },
          ),
      ]),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 16, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('الرقم  ${acc.no}'),
              Text('رقم القيد  $txNo'),
              OutlinedButton.icon(onPressed: pickDate, icon: const Icon(Icons.event, size: 18), label: Text(fdate(date))),
              OutlinedButton.icon(onPressed: pickTime, icon: const Icon(Icons.schedule, size: 18), label: Text(hasTime(date) ? ftime(date) : 'الوقت')),
            ]),
            const Divider(height: 28),
            Row(children: [
              Text('المبلغ (${store.currency})', style: TextStyle(color: kName, fontSize: 16)),
              const SizedBox(width: 16),
              Expanded(
                child: Container(
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  decoration: BoxDecoration(border: Border(bottom: BorderSide(color: kLine3))),
                  child: numText(disp, style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: raw.isEmpty ? Colors.grey : kText)),
                ),
              ),
            ]),
            const SizedBox(height: 16),
            TextField(controller: note, decoration: const InputDecoration(labelText: 'التفاصيل (اختياري)')),
            ListenableBuilder(
              listenable: store,
              builder: (_, __) => store.tags.isEmpty
                  ? const SizedBox.shrink()
                  : SizedBox(
                      height: 50,
                      child: ListView(scrollDirection: Axis.horizontal, children: [
                        for (final t in store.tags) Padding(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8), child: ActionChip(label: Text(t), onPressed: () => setState(() => note.text = t))),
                      ]),
                    ),
            ),
            const SizedBox(height: 8),
            Center(child: FilledButton(onPressed: save, style: FilledButton.styleFrom(backgroundColor: col, foregroundColor: Colors.white, minimumSize: const Size(220, 50)), child: const Text('حفظ', style: TextStyle(fontSize: 17)))),
            const SizedBox(height: 12),
            Directionality(
              textDirection: TextDirection.ltr,
              child: Column(children: [
                Row(children: [_k('1'), _k('2'), _k('3')]),
                Row(children: [_k('4'), _k('5'), _k('6')]),
                Row(children: [_k('7'), _k('8'), _k('9')]),
                Row(children: [_k('.', label: ','), _k('0'), _k('<', icon: Icons.backspace_outlined)]),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

// ───────────────────────── المجموعات ─────────────────────────

class GroupsPage extends StatelessWidget {
  const GroupsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: const Text('المجموعات')),
        body: ListView(children: [
          ListTile(
            leading: const Icon(Icons.folder_copy_outlined),
            title: const Text('كل الحسابات'),
            trailing: store.groupFilter == null ? Icon(Icons.check, color: kGreen) : null,
            onTap: () {
              store.setGroup(null);
              Navigator.pop(context);
            },
          ),
          const Divider(height: 1),
          for (final g in store.groups)
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text(g),
              subtitle: Text('${store.accounts.where((a) => a.group == g).length} حساب'),
              selected: store.groupFilter == g,
              onTap: () {
                store.setGroup(g);
                Navigator.pop(context);
              },
              trailing: PopupMenuButton<String>(
                onSelected: (v) async {
                  if (v == 'ren') {
                    final n = await askText(context, 'تعديل اسم المجموعة', 'اسم المجموعة', g);
                    if (n == null || n == g) return;
                    if (store.groups.contains(n)) {
                      if (context.mounted) toast(context, 'يوجد مجموعة بهذا الاسم');
                      return;
                    }
                    store.groups[store.groups.indexOf(g)] = n;
                    for (final a in store.accounts) {
                      if (a.group == g) a.group = n;
                    }
                    if (store.groupFilter == g) store.groupFilter = n;
                    await store.save();
                  } else if (await confirmDelete(context, 'سيتم حذف المجموعة «$g» وتبقى حساباتها دون مجموعة.')) {
                    store.groups.remove(g);
                    for (final a in store.accounts) {
                      if (a.group == g) a.group = '';
                    }
                    if (store.groupFilter == g) store.groupFilter = null;
                    await store.save();
                  }
                },
                itemBuilder: (_) => const [PopupMenuItem(value: 'ren', child: Text('تعديل الاسم')), PopupMenuItem(value: 'del', child: Text('حذف المجموعة'))],
              ),
            ),
          if (store.groups.isEmpty) Padding(padding: const EdgeInsets.all(24), child: Text('لا توجد مجموعات بعد. أنشئ مجموعة ثم اخترها عند إضافة الحساب لتصفية الحسابات بها.', style: TextStyle(color: kMuted, height: 1.6))),
          const SizedBox(height: 80),
        ]),
        floatingActionButton: FloatingActionButton.extended(
          icon: const Icon(Icons.add),
          label: const Text('إضافة مجموعة'),
          onPressed: () async {
            final n = await askText(context, 'مجموعة جديدة', 'اسم المجموعة');
            if (n == null) return;
            if (store.groups.contains(n)) {
              if (context.mounted) toast(context, 'يوجد مجموعة بهذا الاسم');
              return;
            }
            store.groups.add(n);
            await store.save();
          },
        ),
      ),
    );
  }
}

// ───────────────────────── وسوم التفاصيل ─────────────────────────

class TagsPage extends StatelessWidget {
  const TagsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: const Text('وسوم التفاصيل')),
        body: store.tags.isEmpty
            ? Center(child: Padding(padding: const EdgeInsets.all(32), child: Text('ستُضاف هنا تلقائيًا التفاصيل التي تكتبها عند تسجيل حركة (الأحدث أولًا)، ويمكنك إضافة وسوم أخرى يدويًا.', textAlign: TextAlign.center, style: TextStyle(color: kMuted, height: 1.6))))
            : ListView(padding: const EdgeInsets.only(bottom: 90), children: [
                for (final t in store.tags)
                  ListTile(
                    leading: const Icon(Icons.sell_outlined),
                    title: Text(t),
                    onTap: () async {
                      final n = await askText(context, 'تعديل الوسم', 'نص الوسم', t);
                      if (n == null || n == t) return;
                      store.tags[store.tags.indexOf(t)] = n;
                      await store.save();
                    },
                    trailing: IconButton(
                      tooltip: 'حذف',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () async {
                        if (await confirmDelete(context, 'سيتم حذف الوسم «$t».')) {
                          store.tags.remove(t);
                          await store.save();
                        }
                      },
                    ),
                  ),
              ]),
        floatingActionButton: FloatingActionButton.extended(
          icon: const Icon(Icons.add),
          label: const Text('إضافة وسم'),
          onPressed: () async {
            final n = await askText(context, 'وسم جديد', 'نص الوسم');
            if (n == null) return;
            store.addTag(n);
            await store.save();
          },
        ),
      ),
    );
  }
}

// ───────────────────────── الإعدادات ─────────────────────────

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: const Text('إعدادات')),
        body: ListView(children: [
          const Padding(padding: EdgeInsets.fromLTRB(16, 16, 16, 4), child: Text('المظهر', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Row(children: [for (var i = 0; i < kPals.length; i++) Expanded(child: _ThemeChoice(i))])),
          const SizedBox(height: 8),
          const Divider(height: 1),
          SwitchListTile(
            title: const Text('تأثير الزجاج الشفاف'),
            subtitle: const Text('أيقونات وأزرار وبطاقات زجاجية شفافة مع خلفية متدرجة.'),
            value: store.glass,
            onChanged: (v) async {
              store.glass = v;
              await store.save();
            },
          ),
          if (store.glass)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: SegmentedButton<int>(
                segments: const [ButtonSegment(value: 0, label: Text('خفيف')), ButtonSegment(value: 1, label: Text('متوسط')), ButtonSegment(value: 2, label: Text('قوي'))],
                selected: {store.glassLevel},
                onSelectionChanged: (v) async {
                  store.glassLevel = v.first;
                  await store.save();
                },
              ),
            ),
          const Divider(height: 1),
          const Padding(padding: EdgeInsets.fromLTRB(16, 16, 16, 4), child: Text('الخط', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
          for (var i = 0; i < kFonts.length; i++)
            ListTile(
              title: Text(kFonts[i].name, style: TextStyle(fontFamily: kFonts[i].family, fontSize: 17)),
              subtitle: Text('ديوني — مدينون ودائنون 1234567890', style: TextStyle(fontFamily: kFonts[i].family, color: kMuted)),
              trailing: store.font == i ? Icon(Icons.check_circle, color: kGreen) : null,
              onTap: () async {
                store.font = i;
                await store.save();
              },
            ),
          const Divider(height: 1),
          SwitchListTile(
            title: const Text('إظهار الحسابات ذات الرصيد صفر'),
            subtitle: const Text('إيقافه يخفي الحسابات المسددة بالكامل من القائمة دون حذفها.'),
            value: store.showZero,
            onChanged: (v) async {
              store.showZero = v;
              await store.save();
            },
          ),
          const Divider(height: 1),
          ListTile(
            leading: Icon(Icons.delete_forever_outlined, color: kRed),
            title: Text('حذف كل البيانات', style: TextStyle(color: kRed)),
            subtitle: const Text('يحذف جميع الحسابات والحركات والمجموعات والوسوم. يُنصح بأخذ نسخة احتياطية أولًا.'),
            onTap: () async {
              if (await confirmDelete(context, 'سيتم حذف جميع البيانات نهائيًا.')) {
                await store.clearAll();
                if (context.mounted) toast(context, 'تم حذف جميع البيانات');
              }
            },
          ),
        ]),
      ),
    );
  }
}

// ───────────────────────── النسخ الاحتياطي ─────────────────────────

class BackupPage extends StatefulWidget {
  const BackupPage({super.key});
  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  bool busy = false;
  DateTime? autoTime;

  @override
  void initState() {
    super.initState();
    _loadAuto();
  }

  Future<void> _loadAuto() async {
    try {
      final f = await store.autoFile();
      if (await f.exists()) {
        final t = await f.lastModified();
        if (mounted) setState(() => autoTime = t);
      }
    } catch (_) {}
  }

  Future<void> _export() async {
    setState(() => busy = true);
    try {
      final dir = await getTemporaryDirectory();
      final stamp = DateFormat('yyyyMMdd_HHmm', 'en').format(DateTime.now());
      final f = File('${dir.path}/dyooni_backup_$stamp.json');
      await f.writeAsString(store.exportJson());
      await Share.shareXFiles([XFile(f.path, mimeType: 'application/json')], subject: 'نسخة احتياطية - ديوني');
    } catch (_) {
      if (mounted) toast(context, 'تعذر إنشاء النسخة الاحتياطية');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _import() async {
    try {
      final r = await FilePicker.platform.pickFiles(withData: true);
      if (r == null || r.files.isEmpty) return;
      final bytes = r.files.first.bytes;
      if (bytes == null) {
        if (mounted) toast(context, 'تعذر قراءة الملف');
        return;
      }
      final text = utf8.decode(bytes);
      if (!mounted) return;
      final mode = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('استيراد نسخة احتياطية'),
          content: const Text('دمج: يضيف الحسابات غير الموجودة ويُبقي بياناتك الحالية.\nاستبدال: يحذف البيانات الحالية ويستبدلها بالنسخة.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
            OutlinedButton(onPressed: () => Navigator.pop(ctx, 'merge'), child: const Text('دمج')),
            FilledButton(onPressed: () => Navigator.pop(ctx, 'replace'), child: const Text('استبدال')),
          ],
        ),
      );
      if (mode == null) return;
      if (mode == 'replace' && mounted && !await confirm(context, 'تأكيد الاستبدال', 'هل أنت متأكد؟ ستُحذف بياناتك الحالية وتُستبدل بالنسخة.')) return;
      setState(() => busy = true);
      final n = await store.importJson(text, replace: mode == 'replace');
      if (mounted) toast(context, mode == 'replace' ? 'تمت الاستعادة ($n حساب)' : 'تم دمج $n حساب جديد');
    } on FormatException catch (e) {
      if (mounted) toast(context, e.message);
    } catch (_) {
      if (mounted) toast(context, 'تعذر استيراد الملف');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _restoreAuto() async {
    if (!await confirm(context, 'استعادة النسخة التلقائية', 'هل أنت متأكد؟ سيتم استبدال البيانات الحالية بآخر نسخة تلقائية.')) return;
    try {
      final f = await store.autoFile();
      final n = await store.importJson(await f.readAsString(), replace: true);
      if (mounted) toast(context, 'تمت الاستعادة ($n حساب)');
    } on FormatException catch (e) {
      if (mounted) toast(context, e.message);
    } catch (_) {
      if (mounted) toast(context, 'لا توجد نسخة تلقائية صالحة');
    }
  }

  Widget _tile(IconData i, String t, String s, VoidCallback? onTap) => Card(
        elevation: 0,
        color: kCard,
        child: ListTile(leading: Icon(i, color: kName), title: Text(t, style: const TextStyle(fontWeight: FontWeight.w700)), subtitle: Text(s), onTap: onTap, enabled: onTap != null),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('نسخة احتياطية')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (busy) const LinearProgressIndicator(),
        const SizedBox(height: 8),
        _tile(Icons.ios_share, 'تصدير نسخة احتياطية', 'احفظ ملف النسخة في ملفاتك أو أرسله عبر واتساب أو البريد.', busy ? null : _export),
        _tile(Icons.file_open_outlined, 'استيراد نسخة احتياطية', 'اختر ملف نسخة سابقة لدمجه أو استبدال البيانات به.', busy ? null : _import),
        _tile(
          Icons.history,
          'النسخة التلقائية',
          autoTime == null ? 'لا توجد نسخة تلقائية بعد. تُحدَّث تلقائيًا مع كل تعديل.' : 'آخر تحديث: ${fdt(autoTime!)}\nاضغط للاستعادة.',
          (busy || autoTime == null) ? null : _restoreAuto,
        ),
        const SizedBox(height: 16),
        Text('تنبيه: النسخة التلقائية تُحفظ داخل التطبيق فقط وتُحذف مع إزالته. لحفظ بياناتك خارج الجهاز استخدم «تصدير نسخة احتياطية».', style: TextStyle(color: kMuted, height: 1.6)),
      ]),
    );
  }
}

class _ThemeChoice extends StatelessWidget {
  final int i;
  const _ThemeChoice(this.i);
  static const names = ['داكن', 'أبيض', 'أحمر غامق'];

  @override
  Widget build(BuildContext context) {
    final p = kPals[i];
    final sel = store.theme == i;
    return Padding(
      padding: const EdgeInsets.all(4),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => store.setTheme(i),
        child: Container(
          height: 116,
          decoration: BoxDecoration(color: p.bg, borderRadius: BorderRadius.circular(14), border: Border.all(color: sel ? p.ind : p.line2, width: sel ? 2.5 : 1)),
          child: Column(children: [
            Container(
              height: 26,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: p.bar, borderRadius: const BorderRadius.vertical(top: Radius.circular(12))),
              child: Icon(Icons.menu, size: 14, color: p.text),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Container(
                  decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(6), border: Border.all(color: p.line)),
                  child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Container(width: 10, height: 10, decoration: BoxDecoration(color: p.green, shape: BoxShape.circle)),
                    const SizedBox(width: 6),
                    Container(width: 10, height: 10, decoration: BoxDecoration(color: p.red, shape: BoxShape.circle)),
                    const SizedBox(width: 6),
                    Container(width: 10, height: 10, decoration: BoxDecoration(color: p.name, shape: BoxShape.circle)),
                  ]),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                if (sel) Icon(Icons.check_circle, size: 14, color: p.ind),
                if (sel) const SizedBox(width: 4),
                Text(names[i], style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: p.text)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

// ───────────────────────── الترتيب اليدوي للحسابات ─────────────────────────

class ManualOrderPage extends StatefulWidget {
  const ManualOrderPage({super.key});
  @override
  State<ManualOrderPage> createState() => _ManualOrderPageState();
}

class _ManualOrderPageState extends State<ManualOrderPage> {
  @override
  void initState() {
    super.initState();
    store.toManual();
    WidgetsBinding.instance.addPostFrameCallback((_) => store.save());
  }

  Future<void> _swap(int i, int j) async {
    if (j < 0 || j >= store.accounts.length) return;
    final t = store.accounts[i];
    store.accounts[i] = store.accounts[j];
    store.accounts[j] = t;
    await store.save();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final n = store.accounts.length;
        return Scaffold(
          appBar: AppBar(title: const Text('ترتيب الحسابات')),
          body: n == 0
              ? Center(child: Text('لا توجد حسابات لترتيبها.', style: TextStyle(color: kMuted)))
              : Column(children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: Text('اسحب المقبض ≡ أو استخدم الأسهم لرفع الحساب أو إنزاله. هذا الترتيب اليدوي هو المعتمد في القائمة الرئيسية.', style: TextStyle(color: kMuted, height: 1.5)),
                  ),
                  Expanded(
                    child: ReorderableListView.builder(
                      buildDefaultDragHandles: false,
                      padding: const EdgeInsets.only(bottom: 24),
                      itemCount: n,
                      onReorder: (o, nw) async {
                        if (nw > o) nw--;
                        final x = store.accounts.removeAt(o);
                        store.accounts.insert(nw, x);
                        await store.save();
                      },
                      itemBuilder: (ctx, i) {
                        final a = store.accounts[i];
                        return Card(
                          key: ValueKey(a.id),
                          elevation: 0,
                          color: kCard,
                          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                          child: ListTile(
                            leading: ReorderableDragStartListener(index: i, child: Padding(padding: const EdgeInsets.all(8), child: Icon(Icons.drag_handle, color: kMuted))),
                            title: Text('${i + 1}. ${a.name}', style: const TextStyle(fontWeight: FontWeight.w700)),
                            subtitle: Text('${a.debtor ? 'مدينون' : 'دائنون'}  •  ${fnum(a.balance)} ${store.currency}', textDirection: TextDirection.rtl),
                            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                              IconButton(tooltip: 'اصعد', icon: const Icon(Icons.keyboard_arrow_up), onPressed: i > 0 ? () => _swap(i, i - 1) : null),
                              IconButton(tooltip: 'انزل', icon: const Icon(Icons.keyboard_arrow_down), onPressed: i < n - 1 ? () => _swap(i, i + 1) : null),
                            ]),
                          ),
                        );
                      },
                    ),
                  ),
                ]),
        );
      },
    );
  }
}
