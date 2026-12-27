// lib/widgets/material_picker_widget.dart
// Full-screen Material Picker for children to select STEM materials
// Light theme — white background, clean cards, proper image sizing

import 'dart:convert';
import 'package:flutter/material.dart' hide Text;
import 'package:miniguru/widgets/mgText.dart';
import 'package:http/http.dart' as http;
import 'package:miniguru/secrets.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:miniguru/models/MaterialItem.dart';
import 'package:miniguru/repository/GoinsRepository.dart';
import 'package:miniguru/network/MiniguruApi.dart';

// ─── Light theme colours ──────────────────────────────────────────────────────
const _blue     = Color(0xFF0A6CFF);
const _blueSoft = Color(0xFFCFE3FF);
const _green    = Color(0xFF12B24A);
const _amber    = Color(0xFFFFB800);
const _red      = Color(0xFFFF3B30);
const _ink      = Color(0xFF1A1A2E);
const _muted    = Color(0xFF5F5F88);
const _bg       = Color(0xFFE3EEFF);
const _card     = Color(0xFFFFFFFF);
const _border   = Color(0xFFCFE3FF);

// ─── Public entry-point ───────────────────────────────────────────────────────
Future<List<PickedMaterial>?> showMaterialPicker({
  required BuildContext context,
  required int currentGoinsBalance,
  List<PickedMaterial>? existingPicked,
  String? projectContext,
}) {
  return showModalBottomSheet<List<PickedMaterial>>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => MaterialPickerSheet(
      currentGoinsBalance: currentGoinsBalance,
      existingPicked: existingPicked ?? [],
      projectContext: projectContext,
    ),
  );
}

// ─── Sheet widget ─────────────────────────────────────────────────────────────
class MaterialPickerSheet extends StatefulWidget {
  final int currentGoinsBalance;
  final List<PickedMaterial> existingPicked;
  final String? projectContext;

  const MaterialPickerSheet({
    Key? key,
    required this.currentGoinsBalance,
    required this.existingPicked,
    this.projectContext,
  }) : super(key: key);

  @override
  State<MaterialPickerSheet> createState() => _MaterialPickerSheetState();
}

class _MaterialPickerSheetState extends State<MaterialPickerSheet> {
  final _repo = GoinsRepository();

  List<MaterialCategory> _categories  = [];
  List<MaterialItem>     _allMaterials = [];
  List<MaterialItem>     _filtered     = [];
  Map<String, int>       _quantities   = {};
  String                 _activeCategoryId = 'all';
  // Group chips (Nov 2026): same groups as the Shop. Optional; if loading fails the category chips still work.
  List<Map<String, dynamic>> _groups = [];
  String                 _activeGroupId = '';
  String                 _searchQuery  = '';
  bool                   _loading      = true;

  @override
  void initState() {
    super.initState();
    for (final p in widget.existingPicked) {
      _quantities[p.item.id] = p.quantity;
    }
    _loadData();
    _loadGroups();
  }

  Future<void> _loadGroups() async {
    try {
      final res = await http.get(Uri.parse('$apiBaseUrl/materials/category-groups'));
      if (res.statusCode == 200) {
        final list = jsonDecode(res.body);
        if (mounted) setState(() => _groups = List<Map<String, dynamic>>.from(list));
      }
    } catch (_) {}
  }

  Set<String> get _groupCats {
    if (_activeGroupId.isEmpty) return {};
    for (final g in _groups) {
      if (g['id']?.toString() == _activeGroupId) {
        return ((g['memberCategories'] as List?) ?? []).map((e) => e.toString()).toSet();
      }
    }
    return {};
  }

  Future<void> _loadData() async {
    final cats = await _repo.getMaterialCategories();
    final mats = await _repo.getMaterials();
    setState(() {
      _categories   = cats;
      // Self-written items are not in the catalogue, so keep them alongside it.
      _allMaterials = [
        ...mats,
        ...widget.existingPicked.map((p) => p.item).where((i) => i.isCustom),
      ];
      _filtered     = _collapseVariants(mats);
      _loading      = false;
    });
  }

  // ─── Derived values ───────────────────────────────────────
  int get _totalGoins {
    int total = 0;
    for (final mat in _allMaterials) {
      final qty = _quantities[mat.id] ?? 0;
      total += mat.goinsPerUnit * qty;
    }
    return total;
  }

  int get _remainingBalance => widget.currentGoinsBalance - _totalGoins;
  bool get _overBudget      => _remainingBalance < 0;
  int get _shortfall        => _overBudget ? _remainingBalance.abs() : 0;

  List<PickedMaterial> get _pickedList {
    return _allMaterials
        .where((m) => (_quantities[m.id] ?? 0) > 0)
        .map((m) => PickedMaterial(item: m, quantity: _quantities[m.id]!))
        .toList();
  }

  // ─── Filter ───────────────────────────────────────────────
  // Same clean-up as the Shop search: pasted names with extra spaces or
  // brackets still match.
  String _normQ(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();

  void _applyFilter() {
    setState(() {
      _filtered = _collapseVariants(_allMaterials.where((m) {
        if (m.isCustom) return false;
        final gc = _groupCats;
        final matchCat    = _activeGroupId.isNotEmpty
            ? gc.contains(m.categoryName)
            : (_activeCategoryId == 'all' || m.categoryId == _activeCategoryId);
        final nq = _normQ(_searchQuery);
        final hay = _normQ('${m.name} ${m.categoryName}');
        final matchSearch = nq.isEmpty ||
            hay.contains(nq) ||
            nq.split(' ').every((t) => t.isEmpty || hay.contains(t));
        return matchCat && matchSearch;
      }).toList());
    });
  }

  // ── Variants (Oct 2026) ───────────────────────────────────────────────
  // Items with `variantOf` set are options under a main item: one card per
  // group, a search hit on any option shows its main item.
  List<MaterialItem> _collapseVariants(List<MaterialItem> hits) {
    final byId = {for (final m in _allMaterials) m.id: m};
    final out = <MaterialItem>[];
    final seen = <String>{};
    for (final m in hits) {
      final parent = m.variantOf ?? '';
      final shown = (parent.isNotEmpty && byId.containsKey(parent)) ? byId[parent]! : m;
      if (seen.add(shown.id)) out.add(shown);
    }
    return out;
  }

  List<MaterialItem> _optionsFor(MaterialItem head) =>
      [head, ..._allMaterials.where((m) => m.variantOf == head.id)];

  void _openVariantSheet(MaterialItem head) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        final options = _optionsFor(head);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(width: 40, height: 4,
                  decoration: BoxDecoration(color: Colors.grey[300], borderRadius: BorderRadius.circular(2))),
              const SizedBox(height: 12),
              Align(alignment: Alignment.centerLeft,
                child: Text(head.name,
                    style: GoogleFonts.nunito(fontSize: 17, fontWeight: FontWeight.w900, color: _ink))),
              const SizedBox(height: 2),
              Align(alignment: Alignment.centerLeft,
                child: Text('Tick the option you want — they all cost the same.',
                    style: GoogleFonts.nunito(fontSize: 12, color: _muted))),
              const SizedBox(height: 8),
              Flexible(
                child: ListView(shrinkWrap: true, children: [
                  for (final o in options) _variantRow(o, setSheet),
                ]),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => Navigator.pop(ctx),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _blue, foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: Text('Done', style: GoogleFonts.nunito(fontWeight: FontWeight.w800)),
                ),
              ),
            ]),
          ),
        );
      }),
    );
  }

  Widget _variantRow(MaterialItem o, StateSetter setSheet) {
    final qty = _quantities[o.id] ?? 0;
    final ticked = qty > 0;
    final hasImage = o.imageUrl != null && o.imageUrl!.isNotEmpty;
    void toggle(bool on) => setSheet(() {
          if (on) { _setQty(o.id, 1); } else { _setQty(o.id, -qty); }
        });
    return InkWell(
      onTap: () => toggle(!ticked),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          Checkbox(value: ticked, activeColor: _blue, onChanged: (v) => toggle(v == true)),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Container(width: 44, height: 44, color: const Color(0xFFE3EEFF),
              child: hasImage
                  ? Image.network(o.imageUrl!, fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => const Center(child: Text('📦', style: TextStyle(fontSize: 22))))
                  : const Center(child: Text('📦', style: TextStyle(fontSize: 22)))),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(o.name, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.nunito(fontSize: 13, fontWeight: FontWeight.w800, color: _ink)),
              Text('🪙 ${o.goinsPerUnit} Goins /${o.unit}',
                  style: GoogleFonts.nunito(fontSize: 11, fontWeight: FontWeight.w700, color: const Color(0xFF8F5A00))),
            ]),
          ),
          if (ticked)
            Row(mainAxisSize: MainAxisSize.min, children: [
              _qtyButton(Icons.remove, () => setSheet(() => _setQty(o.id, -1)), enabled: true),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text('$qty', style: GoogleFonts.nunito(color: _ink, fontSize: 14, fontWeight: FontWeight.bold)),
              ),
              _qtyButton(Icons.add, () => setSheet(() => _setQty(o.id, 1)), enabled: true),
            ]),
        ]),
      ),
    );
  }

  void _setCategory(String id) {
    _activeCategoryId = id;
    _activeGroupId = '';
    _applyFilter();
  }

  void _setGroup(String id) {
    _activeGroupId = (_activeGroupId == id) ? '' : id;
    _activeCategoryId = 'all';
    _applyFilter();
  }

  void _setQty(String materialId, int delta) {
    setState(() {
      final current = _quantities[materialId] ?? 0;
      final newQty  = (current + delta).clamp(0, 99);
      if (newQty == 0) {
        _quantities.remove(materialId);
      } else {
        _quantities[materialId] = newQty;
      }
    });
  }

  // ─── Confirm ──────────────────────────────────────────────
  // BEHAVIOR CHANGE (Aug 2026, confirmed): planning always continues, even
  // over budget. Deduction (and, if it goes negative, an auto-resolved
  // debt record) now happens server-side at video upload — this screen no
  // longer blocks or requires a manual pre-approval request.
  void _confirm() {
    Navigator.of(context).pop(_pickedList);
  }

  // ─── Build ────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final screenH = MediaQuery.of(context).size.height;
    return Container(
      height: screenH * 0.92,
      decoration: const BoxDecoration(
        color: _bg,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        children: [
          _buildHandle(),
          _buildHeader(),
          _buildGoinsBar(),
          if (_overBudget) _buildShortfallBanner(),
          _buildSearch(),
          _buildGroupRow(),
          _buildCategoryRow(),
          Expanded(child: _loading ? _buildLoader() : _buildMaterialGrid()),
          _buildOwnMaterials(),
          _buildConfirmBar(),
        ],
      ),
    );
  }

  Widget _buildHandle() => Padding(
        padding: const EdgeInsets.only(top: 10, bottom: 4),
        child: Center(
          child: Container(
            width: 40, height: 4,
            decoration: BoxDecoration(
              color: _border,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
      );

  Widget _buildHeader() => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        child: Row(children: [
          const Text('🧰', style: TextStyle(fontSize: 22)),
          const SizedBox(width: 10),
          Expanded(
            child: Text('Pick Your Materials',
                style: GoogleFonts.nunito(
                    color: _ink, fontSize: 18, fontWeight: FontWeight.w900)),
          ),
          GestureDetector(
            onTap: () => Navigator.of(context).pop(null),
            child: Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                  color: _border, borderRadius: BorderRadius.circular(8)),
              child: const Icon(Icons.close, color: _muted, size: 18),
            ),
          ),
        ]),
      );

  Widget _buildGoinsBar() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFCFE3FF),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: _blue.withOpacity(0.2),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Text('🧰', style: TextStyle(fontSize: 16)),
          const SizedBox(width: 6),
          Text('Select materials for your project',
            style: GoogleFonts.nunito(
              fontSize: 12, fontWeight: FontWeight.w700, color: _muted)),
        ],
      ),
    );
  }

  // ─── Write your own material (not in the list) ────────────────────────
  Widget _buildOwnMaterials() {
    final own = _pickedList.where((p) => p.item.isCustom).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (own.isNotEmpty)
          Wrap(spacing: 6, runSpacing: 4, children: [
            for (final p in own)
              InputChip(
                label: Text('✏️ ${p.item.name} ×${p.quantity} · 🪙 ${p.totalGoins}',
                    style: GoogleFonts.nunito(fontSize: 12, fontWeight: FontWeight.w700, color: _ink)),
                backgroundColor: Colors.white,
                onDeleted: () => setState(() => _quantities.remove(p.item.id)),
              ),
          ]),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: _loading ? null : _showOwnMaterialDialog,
            icon: const Icon(Icons.edit, size: 16, color: _blue),
            label: Text("Can't find it? Write your own",
                style: GoogleFonts.nunito(fontSize: 13, fontWeight: FontWeight.w800, color: _blue)),
            style: OutlinedButton.styleFrom(
              backgroundColor: Colors.white,
              side: const BorderSide(color: _blue),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ),
      ]),
    );
  }

  Future<void> _showOwnMaterialDialog() async {
    if (_pickedList.where((p) => p.item.isCustom).length >= 5) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('You can write up to 5 of your own materials.')));
      return;
    }
    var name = '';
    var goins = 10;
    var qty = 1;
    var suggest = false;
    String? error;

    final ok = await showDialog<bool>(
      context: context,
      builder: (dlgCtx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text('Write your own material',
              style: GoogleFonts.nunito(fontWeight: FontWeight.w900, fontSize: 16)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  maxLength: 40,
                  onChanged: (v) => name = v,
                  decoration: const InputDecoration(
                    labelText: 'Material name',
                    hintText: 'e.g. Old bicycle tube',
                    border: OutlineInputBorder(),
                  ),
                ),
                Text('Value of one: 🪙 $goins Goins',
                    style: GoogleFonts.nunito(fontSize: 13, fontWeight: FontWeight.w800, color: _ink)),
                Slider(
                  value: goins.toDouble(),
                  min: 10,
                  max: 50,
                  divisions: 40,
                  label: '$goins',
                  activeColor: _blue,
                  onChanged: (v) => setDlg(() => goins = v.round()),
                ),
                Row(children: [
                  Text('How many?',
                      style: GoogleFonts.nunito(fontSize: 13, fontWeight: FontWeight.w700, color: _ink)),
                  const Spacer(),
                  _qtyButton(Icons.remove, () => setDlg(() { if (qty > 1) qty--; }), enabled: qty > 1),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Text('$qty', style: GoogleFonts.nunito(fontSize: 14, fontWeight: FontWeight.bold)),
                  ),
                  _qtyButton(Icons.add, () => setDlg(() { if (qty < 10) qty++; }), enabled: qty < 10),
                ]),
                CheckboxListTile(
                  value: suggest,
                  onChanged: (v) => setDlg(() => suggest = v == true),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  activeColor: _blue,
                  title: Text('Also suggest it to MiniGuru',
                      style: GoogleFonts.nunito(fontSize: 13, fontWeight: FontWeight.w700, color: _ink)),
                ),
                if (error != null)
                  Text(error!, style: GoogleFonts.nunito(color: _red, fontSize: 12)),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dlgCtx).pop(false),
              child: Text('Cancel', style: GoogleFonts.nunito()),
            ),
            ElevatedButton(
              onPressed: () {
                if (name.trim().length < 3) {
                  setDlg(() => error = 'Please enter at least 3 characters');
                  return;
                }
                Navigator.of(dlgCtx).pop(true);
              },
              style: ElevatedButton.styleFrom(backgroundColor: _blue),
              child: Text('Add', style: GoogleFonts.nunito(color: Colors.white, fontWeight: FontWeight.w700)),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;

    final item = MaterialItem.custom(name.trim(), goins);
    setState(() {
      _allMaterials = [..._allMaterials.where((m) => m.id != item.id), item];
      _quantities[item.id] = qty;
    });
    if (suggest) {
      // The material is added even if the suggestion cannot be sent.
      try {
        await MiniguruApi().suggestMaterial(
          suggestion: name.trim(),
          category: 'custom_material_request',
          requestedGoinsPrice: goins,
          projectContext: widget.projectContext,
        );
      } catch (_) {}
    }
  }

  // ─── Shortfall banner — informational only (Aug 2026) ────────
  // No button here anymore: the debt record is created automatically,
  // server-side, at video upload — not via a manual pre-request during
  // local planning. This just lets the child see it coming.
  Widget _buildShortfallBanner() {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 6),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7E6),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _amber.withOpacity(0.4)),
      ),
      child: Row(
        children: [
          const Text('🪙', style: TextStyle(fontSize: 20)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'This uses $_shortfall more Goins than you have',
                  style: GoogleFonts.nunito(
                      color: _ink, fontSize: 12, fontWeight: FontWeight.w800),
                ),
                Text(
                  'That\'s okay — keep going. You\'ll go into debt for it, paid back as you earn more Goins.',
                  style: GoogleFonts.nunito(
                      color: _muted, fontSize: 10, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearch() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: TextField(
        onChanged: (v) { _searchQuery = v; _applyFilter(); },
        style: GoogleFonts.nunito(color: _ink, fontSize: 14),
        decoration: InputDecoration(
          hintText: 'Search materials...',
          hintStyle: GoogleFonts.nunito(color: _muted, fontSize: 14),
          prefixIcon: const Icon(Icons.search, color: _muted, size: 18),
          filled: true,
          fillColor: _card,
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: _border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: _border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: _blue, width: 1.5),
          ),
        ),
      ),
    );
  }

  Widget _buildGroupRow() {
    if (_groups.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 40,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        itemCount: _groups.length,
        itemBuilder: (_, i) {
          final g = _groups[i];
          final active = _activeGroupId == g['id']?.toString();
          return GestureDetector(
            onTap: () => _setGroup(g['id'].toString()),
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(
                color: active ? _blue : _card,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: active ? _blue : _border),
              ),
              child: Text('${g['emoji'] ?? ''} ${g['name'] ?? ''}',
                  style: GoogleFonts.nunito(
                    color: active ? Colors.white : _muted,
                    fontSize: 12,
                    fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                  )),
            ),
          );
        },
      ),
    );
  }

  Widget _buildCategoryRow() {
    final all = [
      MaterialCategory(id: 'all', name: 'All', emoji: '🌟'),
      ..._categories,
    ];
    return SizedBox(
      height: 40,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        itemCount: all.length,
        itemBuilder: (_, i) {
          final cat    = all[i];
          final active = _activeGroupId.isEmpty && _activeCategoryId == cat.id;
          return GestureDetector(
            onTap: () => _setCategory(cat.id),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              margin: const EdgeInsets.symmetric(horizontal: 4),
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(
                color: active ? _blue : _card,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                    color: active ? _blue : _border),
              ),
              child: Text(
                '${cat.emoji} ${cat.name}',
                style: GoogleFonts.nunito(
                  color: active ? Colors.white : _muted,
                  fontSize: 12,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildLoader() =>
      const Center(child: CircularProgressIndicator(color: _blue));

  Widget _buildMaterialGrid() {
    if (_filtered.isEmpty) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('🔍', style: TextStyle(fontSize: 40)),
          const SizedBox(height: 10),
          Text('No materials found',
              style: GoogleFonts.nunito(color: _muted, fontSize: 14)),
        ]),
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        mainAxisExtent: 195.0, // portrait — image + name + qty all fit cleanly
      ),
      itemCount: _filtered.length,
      itemBuilder: (_, i) => _buildMaterialCard(_filtered[i]),
    );
  }

  Widget _buildMaterialCard(MaterialItem mat) {
    final options  = _optionsFor(mat);
    final isGroup  = options.length > 1;
    final qty      = isGroup
        ? options.fold<int>(0, (s, o) => s + (_quantities[o.id] ?? 0))
        : (_quantities[mat.id] ?? 0);
    final selected = qty > 0;
    final hasImage = mat.imageUrl != null && mat.imageUrl!.isNotEmpty;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      decoration: BoxDecoration(
        color: selected ? const Color(0xFFCFE3FF) : _card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: selected ? _blue : _border,
          width: selected ? 1.5 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [

          // ── Image area ─────────────────────────────────────────────────────
          ClipRRect(
            borderRadius:
                const BorderRadius.vertical(top: Radius.circular(13)),
            child: Container(
              height: 100,
              width: double.infinity,
              color: const Color(0xFFE3EEFF),
              child: hasImage
                  ? Image.network(
                      mat.imageUrl!,
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => const Center(
                        child: Text('📦', style: TextStyle(fontSize: 36)),
                      ),
                    )
                  : const Center(
                      child: Text('📦', style: TextStyle(fontSize: 36)),
                    ),
            ),
          ),

          // ── Info area ──────────────────────────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [

                // Name + Goins badge
                Row(children: [
                  Expanded(
                    child: Text(mat.name,
                        style: GoogleFonts.nunito(
                            color: _ink,
                            fontSize: 11,
                            fontWeight: FontWeight.w800),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis),
                  ),
                  const SizedBox(width: 4),

                ]),

                // Unit
                Text('🪙 ${mat.goinsPerUnit} Goins /${mat.unit}',
                    style: GoogleFonts.nunito(
                        color: const Color(0xFF8F5A00), fontSize: 10, fontWeight: FontWeight.w700),
                    maxLines: 1, overflow: TextOverflow.ellipsis),

                const SizedBox(height: 6),

                // Qty controls + running cost
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const SizedBox(width: 0),
                    isGroup
                        ? GestureDetector(
                            onTap: () => _openVariantSheet(mat),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                              decoration: BoxDecoration(
                                  color: _blue, borderRadius: BorderRadius.circular(8)),
                              child: Text(
                                  qty > 0
                                      ? 'Chosen: $qty · ${options.length} options'
                                      : 'Choose · ${options.length} options',
                                  style: GoogleFonts.nunito(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w800,
                                      color: Colors.white)),
                            ),
                          )
                        : Row(children: [
                      _qtyButton(Icons.remove,
                          () => _setQty(mat.id, -1),
                          enabled: qty > 0),
                      Padding(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 6),
                        child: Text('$qty',
                            style: GoogleFonts.nunito(
                                color: _ink,
                                fontSize: 14,
                                fontWeight: FontWeight.bold)),
                      ),
                      _qtyButton(Icons.add,
                          () => _setQty(mat.id, 1),
                          enabled: true),
                    ]),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _qtyButton(IconData icon, VoidCallback onTap,
      {bool enabled = true}) {
    return GestureDetector(
      onTap: enabled ? onTap : null,
      child: Container(
        width: 26, height: 26,
        decoration: BoxDecoration(
          color: enabled ? _blue.withOpacity(0.12) : _border,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
              color: enabled ? _blue.withOpacity(0.3) : _border),
        ),
        child: Icon(icon,
            size: 14, color: enabled ? _blue : _muted),
      ),
    );
  }

  Widget _buildConfirmBar() {
    final count = _pickedList.length;
    // Kept purely as a color cue for the total (red = over budget) — no
    // longer disables anything, since Confirm always works now.
    final overBudget = _overBudget;
    return SafeArea(
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
        decoration: const BoxDecoration(
          color: _card,
          border: Border(top: BorderSide(color: _border)),
        ),
        child: Row(children: [
          // Summary
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  count == 0
                      ? 'No materials selected'
                      : '$count material${count > 1 ? 's' : ''} selected',
                  style: GoogleFonts.nunito(
                      color: _muted, fontSize: 12, fontWeight: FontWeight.w700),
                ),
                if (_totalGoins > 0)
                  Text(
                    'Total: $_totalGoins Goins',
                    style: GoogleFonts.nunito(
                        color: overBudget ? _red : _amber,
                        fontSize: 13,
                        fontWeight: FontWeight.bold),
                  ),
              ],
            ),
          ),
          // Clear
          if (count > 0) ...[
            GestureDetector(
              onTap: () => setState(() {
                _quantities.clear();
              }),
              child: Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 14, vertical: 10),
                margin: const EdgeInsets.only(right: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFEEEE),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: _red.withOpacity(0.3)),
                ),
                child: Text('Clear',
                    style: GoogleFonts.nunito(
                        fontWeight: FontWeight.w900,
                        color: _red,
                        fontSize: 13)),
              ),
            ),
          ],
          // Confirm — always enabled now (Aug 2026 behavior change)
          GestureDetector(
            onTap: _confirm,
            child: Container(
              padding: const EdgeInsets.symmetric(
                  horizontal: 20, vertical: 10),
              decoration: BoxDecoration(
                color: _blue,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.check_rounded, color: Colors.white, size: 16),
                const SizedBox(width: 6),
                Text(
                  'Confirm',
                  style: GoogleFonts.nunito(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w700),
                ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}