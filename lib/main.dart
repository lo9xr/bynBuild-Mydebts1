import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ───────────────────────── النماذج ─────────────────────────

int _uidC = 0;
String uid() => '${DateTime.now().microsecondsSinceEpoch}${_uidC++}';

class Tx {
  String id, note;
  int no;
  bool inc; // true = وارد (+) ، false = صادر (−)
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
  bool showZero = true;
  String? groupFilter;
  final String currency = 'د.ع';

  int get nextAccNo => accounts.fold(0, (m, a) => math.max(m, a.no)) + 1;
  int get nextTxNo => accounts.fold(0, (m, a) => a.txs.fold(m, (x, t) => math.max(x, t.no))) + 1;

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    sort = p.getInt('sort') ?? 0;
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
    await p.setBool('showZero', showZero);
    try {
      await (await autoFile()).writeAsString(exportJson());
    } catch (_) {}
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
String fnum(double v) => _numFmt.format(v);
String fdate(DateTime d) => _dateFmt.format(d);
String ftime(DateTime d) {
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  return '$h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'ص' : 'م'}';
}

String fdt(DateTime d) => '${fdate(d)}  ${ftime(d)}';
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
const kName = Color(0xFF64B5F6);
const kGreen = Color(0xFF4CC38A);
const kOrange = Color(0xFFFFA726);
const kRed = Color(0xFFFF6B5E);
const kCard = Color(0xFF181818);

void push(BuildContext c, Widget w) => Navigator.push(c, MaterialPageRoute(builder: (_) => w));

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
    return MaterialApp(
      title: 'ديوني',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(seedColor: kBrand, brightness: Brightness.dark, surface: Colors.black),
        scaffoldBackgroundColor: Colors.black,
        appBarTheme: const AppBarTheme(centerTitle: false, backgroundColor: Color(0xFF121212), surfaceTintColor: Colors.transparent),
        drawerTheme: const DrawerThemeData(backgroundColor: Color(0xFF121212)),
        dialogTheme: const DialogTheme(backgroundColor: Color(0xFF1E1E1E)),
        inputDecorationTheme: InputDecorationTheme(border: OutlineInputBorder(borderRadius: BorderRadius.circular(10))),
      ),
      home: const HomePage(),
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
        final list = inTab.where((a) => (store.showZero || a.balance.abs() > 0.005) && (q.isEmpty || a.name.contains(q))).toList()
          ..sort((a, b) {
            switch (store.sort) {
              case 0:
                return a.name.compareTo(b.name);
              case 1:
                return b.balance.compareTo(a.balance);
              case 2:
                return b.last.compareTo(a.last);
              default:
                return a.no.compareTo(b.no);
            }
          });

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
              indicatorColor: kBrand,
              labelColor: Colors.white,
              unselectedLabelColor: Colors.grey,
              labelStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
              tabs: const [Tab(text: 'الكل'), Tab(text: 'مدينون'), Tab(text: 'دائنون')],
            ),
          ),
          body: Column(
            children: [
              if (g != null)
                Container(
                  color: Colors.white10,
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
                            Icon(Icons.menu_book_outlined, size: 64, color: Colors.grey.shade700),
                            const SizedBox(height: 12),
                            Text(store.accounts.isEmpty ? 'لا توجد حسابات بعد.\nاضغط زر الإضافة لإنشاء أول حساب.' : 'لا توجد حسابات مطابقة.',
                                textAlign: TextAlign.center, style: TextStyle(color: Colors.grey.shade400, height: 1.6)),
                          ]),
                        ),
                      )
                    : ListView.builder(padding: const EdgeInsets.only(bottom: 90), itemCount: list.length, itemBuilder: (_, i) => _AccTile(list[i])),
              ),
            ],
          ),
          bottomNavigationBar: Container(
            decoration: const BoxDecoration(color: kCard, border: Border(top: BorderSide(color: Colors.white24))),
            child: SafeArea(
              top: false,
              child: SizedBox(
                height: 62,
                child: Row(children: [
                  Container(
                    width: 120,
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(border: Border(left: BorderSide(color: Colors.white24))),
                    child: Text('اجمالي', style: TextStyle(fontSize: 18, color: Colors.grey.shade400)),
                  ),
                  Expanded(
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      numText('${fnum(total)} ${store.currency}', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: total < 0 ? kRed : kGreen)),
                      if (tc.index == 0) Text('لي ${fnum(dSum)}  •  عليّ ${fnum(cSum)}', style: TextStyle(fontSize: 11, color: Colors.grey.shade400)),
                    ]),
                  ),
                ]),
              ),
            ),
          ),
          floatingActionButton: FloatingActionButton(tooltip: 'إضافة حساب جديد', onPressed: () => push(context, const AccountForm()), child: const Icon(Icons.person_add_alt_1)),
        );
      },
    );
  }
}

class _AccTile extends StatelessWidget {
  final Account a;
  const _AccTile(this.a);

  static const _vd = VerticalDivider(width: 1, thickness: 1, indent: 14, endIndent: 14, color: Colors.white12);

  @override
  Widget build(BuildContext context) {
    final bal = a.balance;
    final zero = bal.abs() < 0.005;
    final c = zero ? Colors.grey : (a.debtor ? kGreen : kOrange);
    return Container(
      height: 92,
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Colors.white12))),
      child: Row(children: [
        PopupMenuButton<String>(
          onSelected: (v) async {
            if (v == 'stmt') {
              push(context, StatementPage(a.id));
            } else if (v == 'edit') {
              push(context, AccountForm(accId: a.id));
            } else if (v == 'del') {
              if (await confirmDelete(context, 'سيتم حذف الحساب «${a.name}» وكل حركاته نهائيًا.')) {
                store.accounts.removeWhere((x) => x.id == a.id);
                await store.save();
              }
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'stmt', child: Text('كشف الحساب')),
            PopupMenuItem(value: 'edit', child: Text('تعديل الحساب')),
            PopupMenuItem(value: 'del', child: Text('حذف الحساب')),
          ],
        ),
        _vd,
        Expanded(
          child: InkWell(
            onTap: () => push(context, StatementPage(a.id)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: kName)),
                const SizedBox(height: 4),
                Row(children: [
                  numText(fnum(bal), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: c)),
                  if (a.group.isNotEmpty) ...[const SizedBox(width: 12), Text(a.group, style: TextStyle(fontSize: 12, color: Colors.grey.shade400))],
                ]),
              ]),
            ),
          ),
        ),
        _vd,
        _TxBtn(Icons.add, kGreen, 'وارد', () => push(context, TxPage(a.id, true))),
        _vd,
        _TxBtn(Icons.remove, kRed, 'صادر', () => push(context, TxPage(a.id, false))),
      ]),
    );
  }
}

class _TxBtn extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String tip;
  final VoidCallback onTap;
  const _TxBtn(this.icon, this.color, this.tip, this.onTap);

  @override
  Widget build(BuildContext context) => SizedBox(width: 66, child: IconButton(tooltip: tip, onPressed: onTap, icon: Icon(icon, size: 38, color: color)));
}

// ───────────────────────── القائمة الجانبية ─────────────────────────

class AppDrawer extends StatelessWidget {
  const AppDrawer({super.key});

  static const sorts = ['حسب الاسم', 'حسب الرصيد (الأكبر أولًا)', 'حسب آخر حركة', 'حسب تاريخ الإضافة'];

  @override
  Widget build(BuildContext context) {
    final nav = Navigator.of(context);
    Widget item(IconData i, String t, VoidCallback f) => ListTile(leading: Icon(i, color: Colors.grey.shade400), title: Text(t), onTap: () {
          nav.pop();
          f();
        });
    void go(Widget w) => nav.push(MaterialPageRoute(builder: (_) => w));

    return Drawer(
      child: ListView(padding: EdgeInsets.zero, children: [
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
                  ListTile(title: Text(sorts[i]), trailing: store.sort == i ? const Icon(Icons.check, color: kGreen) : null, onTap: () => Navigator.pop(ctx, i)),
              ],
            ),
          );
          if (r != null) {
            store.sort = r;
            await store.save();
          }
        }),
        item(Icons.groups_outlined, 'مجموعات', () => go(const GroupsPage())),
        item(Icons.sell_outlined, 'وسوم التفاصيل', () => go(const TagsPage())),
        item(Icons.settings_outlined, 'إعدادات', () => go(const SettingsPage())),
        item(Icons.upload_outlined, 'نسخة احتياطية', () => go(const BackupPage())),
        const Divider(),
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 4), child: Text('عن البرنامج', style: TextStyle(color: Colors.grey.shade400))),
        item(Icons.info, 'عن البرنامج', () {
          showAboutDialog(
            context: nav.context,
            applicationName: 'ديوني',
            applicationVersion: '1.0.0',
            applicationIcon: ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.asset('assets/icon.png', width: 56, height: 56, cacheWidth: 112)),
            children: const [Text('تطبيق لتسجيل الديون ومتابعتها بالدينار العراقي، يعمل بدون إنترنت ويدعم النسخ الاحتياطي والاستعادة.')],
          );
        }),
      ]),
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

// ───────────────────────── كشف الحساب ─────────────────────────

class StatementPage extends StatelessWidget {
  final String id;
  const StatementPage(this.id, {super.key});

  Widget _row(String l, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [SizedBox(width: 110, child: Text(l, style: TextStyle(color: Colors.grey.shade400))), Expanded(child: Text(v, style: const TextStyle(fontWeight: FontWeight.w600)))]),
      );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final a = findAcc(id);
        if (a == null) return const Scaffold(body: Center(child: Text('تم حذف هذا الحساب')));
        final txs = [...a.txs]..sort((x, y) => y.date.compareTo(x.date));
        double inc = 0, dec = 0;
        for (final t in a.txs) {
          if (t.inc) {
            inc += t.amount;
          } else {
            dec += t.amount;
          }
        }
        final bal = a.balance;
        final c = bal.abs() < 0.005 ? Colors.grey : (a.debtor ? kGreen : kOrange);
        return Scaffold(
          appBar: AppBar(title: Text(a.name), actions: [
            IconButton(tooltip: 'تعديل', icon: const Icon(Icons.edit_outlined), onPressed: () => push(context, AccountForm(accId: a.id))),
            IconButton(
              tooltip: 'حذف',
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                if (await confirmDelete(context, 'سيتم حذف الحساب «${a.name}» وكل حركاته نهائيًا.')) {
                  store.accounts.removeWhere((x) => x.id == a.id);
                  await store.save();
                  if (context.mounted) Navigator.pop(context);
                }
              },
            ),
          ]),
          body: ListView(padding: const EdgeInsets.all(16), children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(14), border: Border(right: BorderSide(color: c, width: 5))),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(a.debtor ? 'حساب مدينون' : 'حساب دائنون', style: TextStyle(color: c, fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                numText('${fnum(bal)} ${store.currency}', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: c)),
                const SizedBox(height: 12),
                _row('إجمالي الوارد', '${fnum(inc)} ${store.currency}'),
                _row('إجمالي الصادر', '${fnum(dec)} ${store.currency}'),
                _row('رقم الحساب', '${a.no}'),
                _row('تاريخ الإنشاء', fdt(a.created)),
                if (a.group.isNotEmpty) _row('المجموعة', a.group),
                if (a.phone.isNotEmpty) _row('الهاتف', a.phone),
              ]),
            ),
            const SizedBox(height: 18),
            Text('سجل الحركات (${txs.length})', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            if (txs.isEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 16), child: Text('لا توجد حركات بعد. استخدم زر «وارد» أو «صادر» بالأسفل.', style: TextStyle(color: Colors.grey.shade400))),
            for (final t in txs)
              Card(
                elevation: 0,
                color: kCard,
                child: ListTile(
                  onTap: () => push(context, TxPage(a.id, t.inc, txId: t.id)),
                  leading: Icon(t.inc ? Icons.add_circle_outline : Icons.remove_circle_outline, color: t.inc ? kGreen : kRed),
                  title: Text('${t.inc ? 'وارد' : 'صادر'}: ${fnum(t.amount)} ${store.currency}', style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text('${fdt(t.date)}\nقيد رقم ${t.no}${t.note.isEmpty ? '' : '\n${t.note}'}'),
                  isThreeLine: true,
                  trailing: IconButton(
                    tooltip: 'حذف الحركة',
                    icon: const Icon(Icons.close),
                    onPressed: () async {
                      if (await confirmDelete(context, 'سيتم حذف هذه الحركة نهائيًا.')) {
                        a.txs.removeWhere((x) => x.id == t.id);
                        await store.save();
                      }
                    },
                  ),
                ),
              ),
            const SizedBox(height: 80),
          ]),
          bottomNavigationBar: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(children: [
                Expanded(child: FilledButton.icon(onPressed: () => push(context, TxPage(a.id, true)), icon: const Icon(Icons.add), label: const Text('وارد'), style: FilledButton.styleFrom(backgroundColor: const Color(0xFF1B6B3A), foregroundColor: Colors.white, minimumSize: const Size.fromHeight(50)))),
                const SizedBox(width: 10),
                Expanded(child: FilledButton.icon(onPressed: () => push(context, TxPage(a.id, false)), icon: const Icon(Icons.remove), label: const Text('صادر'), style: FilledButton.styleFrom(backgroundColor: const Color(0xFF9E1B1B), foregroundColor: Colors.white, minimumSize: const Size.fromHeight(50)))),
              ]),
            ),
          ),
        );
      },
    );
  }
}

// ───────────────────────── شاشة الحركة (وارد / صادر) ─────────────────────────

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
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFF1E2A38), foregroundColor: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: const BorderSide(color: kName))),
              child: icon != null ? Icon(icon) : Text(label ?? v, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final col = inc ? const Color(0xFF1B6B3A) : const Color(0xFF9E1B1B);
    return Scaffold(
      appBar: AppBar(backgroundColor: col, title: Text('${inc ? 'وارد' : 'صادر'} - ${acc.name}')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 16, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('الرقم  ${acc.no}'),
              Text('رقم القيد  $txNo'),
              OutlinedButton.icon(onPressed: pickDate, icon: const Icon(Icons.event, size: 18), label: Text(fdate(date))),
              OutlinedButton.icon(onPressed: pickTime, icon: const Icon(Icons.schedule, size: 18), label: Text(ftime(date))),
            ]),
            const Divider(height: 28),
            Row(children: [
              Text('المبلغ (${store.currency})', style: const TextStyle(color: kName, fontSize: 16)),
              const SizedBox(width: 16),
              Expanded(
                child: Container(
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Colors.white38))),
                  child: numText(disp, style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: raw.isEmpty ? Colors.grey : Colors.white)),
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
            trailing: store.groupFilter == null ? const Icon(Icons.check, color: kGreen) : null,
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
          if (store.groups.isEmpty) Padding(padding: const EdgeInsets.all(24), child: Text('لا توجد مجموعات بعد. أنشئ مجموعة ثم اخترها عند إضافة الحساب لتصفية الحسابات بها.', style: TextStyle(color: Colors.grey.shade400, height: 1.6))),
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
            ? Center(child: Padding(padding: const EdgeInsets.all(32), child: Text('ستُضاف هنا تلقائيًا التفاصيل التي تكتبها عند تسجيل حركة (الأحدث أولًا)، ويمكنك إضافة وسوم أخرى يدويًا.', textAlign: TextAlign.center, style: TextStyle(color: Colors.grey.shade400, height: 1.6))))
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
            leading: const Icon(Icons.delete_forever_outlined, color: kRed),
            title: const Text('حذف كل البيانات', style: TextStyle(color: kRed)),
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
        Text('تنبيه: النسخة التلقائية تُحفظ داخل التطبيق فقط وتُحذف مع إزالته. لحفظ بياناتك خارج الجهاز استخدم «تصدير نسخة احتياطية».', style: TextStyle(color: Colors.grey.shade400, height: 1.6)),
      ]),
    );
  }
}
