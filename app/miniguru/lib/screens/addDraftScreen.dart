// lib/screens/addDraftScreen.dart
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart' hide Text;
import 'package:miniguru/widgets/mgText.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:miniguru/network/web_video_helper_stub.dart'
    if (dart.library.html) 'package:miniguru/network/web_video_helper_web.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:miniguru/state/sessionState.dart';
import 'package:http/http.dart' as http;
import 'package:miniguru/models/MaterialItem.dart';
import 'package:miniguru/models/ProjectCategory.dart';
import 'package:miniguru/repository/draftsRepository.dart';
import 'package:miniguru/network/MiniguruApi.dart';
import 'package:miniguru/repository/projectRepository.dart';
import 'package:miniguru/repository/userDataRepository.dart';
import 'package:miniguru/repository/GoinsRepository.dart';
import 'package:miniguru/widgets/material_picker_widget.dart';
import 'package:miniguru/widgets/sketchPad.dart';
import 'package:miniguru/utils/planSheetHtml.dart';
import 'package:miniguru/utils/printHelper_stub.dart'
    if (dart.library.html) 'package:miniguru/utils/printHelper_web.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:miniguru/secrets.dart';
import 'homeScreen.dart';
import 'package:url_launcher/url_launcher.dart';

// ── Light theme colours ───────────────────────────────────────────────────────
const _blue      = Color(0xFF0A6CFF);
const _green     = Color(0xFF12B24A);
const _amber     = Color(0xFFFFB800);
const _red       = Color(0xFFFF3B30);
const _purple    = Color(0xFF4C94FF);
const _bg        = Color(0xFFE3EEFF);   // was _bgDark 0xFF0F172A
const _card      = Color(0xFFFFFFFF);   // was 0xFF1E293B
const _cardBorder= Color(0xFFCFE3FF);  // was _cardLight 0xFF334155
const _ink       = Color(0xFF1A1A2E);
const _muted     = Color(0xFF5F5F88);
const _accent    = Color(0xFF0A6CFF);   // appbar — was _navy 0xFF1E3A8A

class AddDraftScreen extends StatefulWidget {
  final int? draftId;
  final List<Map<String, String>>? presetCollaborators;
  final String? presetChallengeId;
  const AddDraftScreen({super.key, this.draftId, this.presetCollaborators, this.presetChallengeId});
  @override
  State<AddDraftScreen> createState() => _AddDraftScreenState();
}

class _AddDraftScreenState extends State<AddDraftScreen>
    with TickerProviderStateMixin {
  final _formKey   = GlobalKey<FormState>();
  final _draftRepo = DraftRepository();
  final _goinsRepo = GoinsRepository();
  final _picker    = ImagePicker();

  List<String>         _categories         = [];
  List<PickedMaterial> _pickedMaterials     = [];
  // Shared/group projects — collaborators added while planning only.
  // Confirmed product decision: planning-only, instant-add, equal Goins
  // split on approval. Each entry: {'id': userId, 'name': displayName}.
  final List<Map<String, String>> _collaborators = [];

  // ── Planning-sheet ID + optional sketch (Nov 2026) ────────────────────
  // The ID (e.g. MG-SSK-PK-0042) is given by the server the first time the sheet is
  // saved or submitted. The sketch stays on the sheet only — it is NEVER sent with the video.
  String? _planId;
  String? _planCreatedAt;
  String? _sketchB64;

  Future<void> _ensurePlanId() async {
    if (_planId != null) return;
    final r = await MiniguruApi().allocatePlanId();
    if (r != null && mounted) {
      setState(() { _planId = r['code']; _planCreatedAt = r['createdAt']; });
    }
  }

  static const _mon = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
  String _fmtPlanTime(String? iso) {
    final d = DateTime.tryParse(iso ?? '')?.toLocal();
    if (d == null) return '';
    final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
    return '${d.day} ${_mon[d.month - 1]} ${d.year}, $h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'am' : 'pm'}';
  }

  Future<void> _drawSketch() async {
    Uint8List? bg;
    try { if (_sketchB64 != null) bg = base64Decode(_sketchB64!); } catch (_) {}
    final bytes = await showSketchPad(context, background: bg);
    if (bytes != null && mounted) setState(() => _sketchB64 = base64Encode(bytes));
  }

  Future<void> _pickSketchPhoto() async {
    try {
      final f = await _picker.pickImage(
          source: ImageSource.gallery, maxWidth: 640, maxHeight: 640, imageQuality: 60);
      if (f == null) return;
      final bytes = await f.readAsBytes();
      if (bytes.length > 250 * 1024) {
        _showSnack('That picture is too big. Please choose a smaller one.', isError: true);
        return;
      }
      if (mounted) setState(() => _sketchB64 = base64Encode(bytes));
    } catch (e) {
      _showSnack('Could not add the picture.', isError: true);
    }
  }

  Future<void> _printSheet() async {
    final maker = await MiniguruApi().fetchPlanMaker();
    if (_planId == null) await _ensurePlanId();
    final d = PlanSheetData(
      planId: _planId,
      planCreatedAt: DateTime.tryParse(_planCreatedAt ?? '')?.toLocal(),
      maker: maker['name'] ?? '',
      school: maker['school'] ?? '',
      title: _titleCtrl.text.trim(),
      description: _descCtrl.text.trim(),
      category: _categoryCtrl.text.trim(),
      startDate: _startDate,
      endDate: _endDate,
      materials: [for (final m in _pickedMaterials) MapEntry(m.item.name, m.quantity)],
      sketchB64: _sketchB64,
    );
    final ok = await printHtmlDocument(buildPlanSheetHtml(d));
    if (!ok) _showSnack('Printing works in the web app: open miniguru.in in a browser.', isError: true);
  }

  bool _sharing = false;

  Future<void> _shareIdea() async {
    if (_sharing) return;
    if (_titleCtrl.text.trim().length < 3 || _descCtrl.text.trim().length < 10) {
      _showSnack('Please write a title and a few lines about your idea first.', isError: true);
      return;
    }
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('💡 Share this idea?', style: GoogleFonts.nunito(fontWeight: FontWeight.w900)),
        content: Text(
          'Other children will see your title, description, sketch and materials, with your first name and the ID. '
          'They can try your idea, and you get a few Goins when they do.\n\n'
          "The sketch is your own. MiniGuru has no direct say in it.\n\n"
          'MiniGuru staff do not read ideas; they are only checked automatically. Please do not write phone numbers, addresses or links.',
          style: GoogleFonts.nunito(fontSize: 13),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not now')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Share')),
        ],
      ),
    );
    if (go != true) return;
    setState(() => _sharing = true);
    await _ensurePlanId();
    final r = await MiniguruApi().shareIdea({
      'planId': _planId,
      'title': _titleCtrl.text.trim(),
      'description': _descCtrl.text.trim(),
      'category': _categoryCtrl.text.trim(),
      if (_sketchB64 != null) 'sketch': _sketchB64,
      'materials': [for (final m in _pickedMaterials) {'id': m.item.id, 'name': m.item.name, 'quantity': m.quantity}],
    });
    if (!mounted) return;
    setState(() => _sharing = false);
    if (r['ok'] == true) {
      _showSnack('Your idea is in the Idea Pool! 💡');
    } else {
      _showSnack(r['error']?.toString() ?? 'Could not share the idea right now.', isError: true);
    }
  }

  Widget _buildPlanId() {
    if (_planId == null) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: const Color(0xFFF1F6FF), borderRadius: BorderRadius.circular(12)),
        child: Text('🆔 Your planning sheet gets its own ID when you save it.',
            style: GoogleFonts.nunito(fontSize: 12, fontWeight: FontWeight.w700, color: _muted)),
      );
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      decoration: BoxDecoration(color: const Color(0xFFEAF3FF), borderRadius: BorderRadius.circular(12), border: Border.all(color: _cardBorder)),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('🆔 $_planId', style: GoogleFonts.nunito(fontSize: 16, fontWeight: FontWeight.w900, color: _accent)),
            if (_fmtPlanTime(_planCreatedAt).isNotEmpty)
              Text('Planned on ${_fmtPlanTime(_planCreatedAt)}',
                  style: GoogleFonts.nunito(fontSize: 11, fontWeight: FontWeight.w700, color: _muted)),
          ]),
        ),
        TextButton.icon(
          onPressed: _printSheet,
          icon: const Text('🖨️'),
          label: Text('Print / PDF', style: GoogleFonts.nunito(fontWeight: FontWeight.w900, fontSize: 12)),
        ),
        IconButton(
          tooltip: 'Copy ID',
          icon: const Icon(Icons.copy_rounded, size: 18, color: _accent),
          onPressed: () {
            Clipboard.setData(ClipboardData(text: _planId!));
            _showSnack('ID copied ✅');
          },
        ),
      ]),
    );
  }

  Widget _buildSketch() {
    Uint8List? img;
    try { if (_sketchB64 != null) img = base64Decode(_sketchB64!); } catch (_) {}
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Draw or add a picture of your idea. This is only for your planning sheet — it is not shown with your video.\nThis is your own sketch. MiniGuru has no direct say in it.',
          style: GoogleFonts.nunito(fontSize: 12, fontWeight: FontWeight.w700, color: _muted)),
      const SizedBox(height: 10),
      if (img != null) ...[
        ClipRRect(borderRadius: BorderRadius.circular(12), child: Image.memory(img, height: 180, fit: BoxFit.contain)),
        const SizedBox(height: 10),
      ],
      Wrap(spacing: 8, runSpacing: 8, children: [
        OutlinedButton.icon(
          onPressed: _drawSketch,
          icon: const Text('✏️'),
          label: Text(img == null ? 'Draw' : 'Edit drawing', style: GoogleFonts.nunito(fontWeight: FontWeight.w800)),
        ),
        OutlinedButton.icon(
          onPressed: _pickSketchPhoto,
          icon: const Text('🖼️'),
          label: Text('Add picture', style: GoogleFonts.nunito(fontWeight: FontWeight.w800)),
        ),
        if (img != null)
          TextButton(
            onPressed: () => setState(() => _sketchB64 = null),
            child: Text('Remove', style: GoogleFonts.nunito(fontWeight: FontWeight.w800, color: _red)),
          ),
      ]),
      const SizedBox(height: 12),
      const Divider(height: 1),
      const SizedBox(height: 10),
      Text('Not going to build this one? Let another child try it.',
          style: GoogleFonts.nunito(fontSize: 12, fontWeight: FontWeight.w700, color: _muted)),
      const SizedBox(height: 6),
      ElevatedButton.icon(
        onPressed: _sharing ? null : _shareIdea,
        icon: const Text('💡'),
        label: Text(_sharing ? 'Sharing…' : 'Share this idea for others to try',
            style: GoogleFonts.nunito(fontWeight: FontWeight.w900)),
        style: ElevatedButton.styleFrom(
            backgroundColor: _amber, foregroundColor: _ink, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
      ),
    ]);
  }

  // STEAM Challenge join (optional) -- see mg_award_challenge_bonus_on_approval.py
  List<Map<String, dynamic>> _openChallenges = [];
  String? _selectedChallengeId;
  String _desiredPrivacyStatus = 'PUBLIC'; // 'PUBLIC' | 'UNLISTED' | 'PRIVATE'
  // Optional "how it went" answers (Nov 2026). All three can be left empty.
  String? _feeling; // 'LOVED' | 'LIKED' | 'OKAY' | 'HARD' | 'JUST_FINISHED'
  final TextEditingController _hoursCtrl = TextEditingController();
  final TextEditingController _wentWrongCtrl = TextEditingController();
  bool _collabSearching = false;
  final TextEditingController _collabCtrl = TextEditingController();
  // Type-ahead suggestions for the friend box (same school first).
  List<Map<String, dynamic>> _collabSuggestions = [];
  Timer? _collabDebounce;
  int _collabQuerySeq = 0;
  bool                 _loading             = true;
  bool                 _submitting          = false;
  // Unique code for this upload. Kept after a failed try so a retry is recognised by the server; cleared after success.
  String?              _uploadKey;
  String _newUploadKey() {
    final r = math.Random.secure();
    return 'u${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}${List.generate(12, (_) => r.nextInt(36).toRadixString(36)).join()}';
  }
  int                  _draftId             = -1;
  DateTime?            _startDate;
  // Persistent large-video warning (Sept 2026) — upgraded from a one-off
  // SnackBar (which disappears in a few seconds and is easy to miss) to a
  // banner that stays visible for as long as that video is selected,
  // including for the whole duration of the actual upload — the moment
  // it's most useful, since a multi-minute upload is exactly when someone
  // might close the tab thinking nothing is happening.
  int? _videoSizeBytes;
  static const int _largeVideoThresholdBytes = 150 * 1024 * 1024; // 150MB
  bool get _isLargeVideo => (_videoSizeBytes ?? 0) > _largeVideoThresholdBytes;
  DateTime?            _endDate;
  XFile?               _video;
  // Web only — a real browser File object (never its bytes) obtained via
  // dart:html directly. This is what makes large uploads actually work on
  // web (see web_video_helper_web.dart) — package:http's own web upload
  // path was found NOT to stream at all, a documented bug, not something
  // fixable by "streaming" through it. Set instead of _video when picking
  // on web. See _pickVideo() and the submit handler below.
  WebFilePick?         _webNativePick;
  XFile?               _thumbnail;

  final _titleCtrl    = TextEditingController();
  final _descCtrl     = TextEditingController();
  final _categoryCtrl = TextEditingController();

  late final AnimationController _fadeCtrl = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 500));

  static const _defaultCategories = [
    'Robotics', 'Mechanics', 'ArtCraft', 'Science'
  ];

  @override
  void initState() {
    super.initState();
    if (widget.draftId != null && widget.draftId! > 0) {
      _draftId = widget.draftId!;
    }
    if (widget.presetCollaborators != null) {
      _collaborators.addAll(widget.presetCollaborators!);
    }
    _loadInitialData();
    _loadOpenChallenges();
  }

  Future<void> _loadOpenChallenges() async {
    final raw = await MiniguruApi().getChallenges();
    if (!mounted) return;
    setState(() {
      _openChallenges = raw
          .cast<Map<String, dynamic>>()
          .where((c) => c['lifecycleStatus'] != 'past')
          .toList();
      // Came from tapping "Join Challenge" on the Community screen —
      // pre-select it if it's still open, so the tap genuinely joins them
      // instead of just opening a blank new-project screen.
      if (widget.presetChallengeId != null &&
          _openChallenges.any((c) => c['id'] == widget.presetChallengeId)) {
        _selectedChallengeId = widget.presetChallengeId;
      }
    });
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _categoryCtrl.dispose();
    _fadeCtrl.dispose();
    _collabDebounce?.cancel();
    _collabCtrl.dispose();
    _hoursCtrl.dispose();
    _wentWrongCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadInitialData() async {
    await Future.wait([
      _loadCategories().catchError((_) {
        if (mounted) setState(() { _categories = _defaultCategories; _loading = false; });
      }),
      if (_draftId > 0) _loadExistingDraft(_draftId),
    ]);
    if (mounted) _fadeCtrl.forward();
  }

  Future<void> _loadCategories() async {
    // BUGFIX (Aug 2026): ProjectRepository().getProjectCategories() reads
    // ONLY from local SQLite — it never fetches. The one method that
    // actually refreshes that cache (fetchAndStoreProjectCategory()) is
    // only ever called from the old Library/Projects tabs, both retired
    // from navigation sessions ago. So this screen was permanently showing
    // whatever categories existed the very first time that cache was ever
    // seeded — "old" categories, exactly as reported, regardless of how
    // many categories admin has added or renamed since. Fixed to call the
    // same live, no-auth GET /project/categories endpoint the logged-in
    // home screen's category chips already correctly use.
    try {
      final cats  = await MiniguruApi().getPublicCategories();
      final names = cats
          .map((c) => (c['name'] as String?) ?? '')
          .where((n) => n.isNotEmpty)
          .toList();
      if (mounted) setState(() {
        _categories = names.isNotEmpty ? names : _defaultCategories;
        _loading    = false;
      });
    } catch (_) {
      if (mounted) setState(() { _categories = _defaultCategories; _loading = false; });
    }
  }

  Future<void> _loadExistingDraft(int id) async {
    try {
      final draft = await _draftRepo.getDraftById(id);
      if (draft == null || !mounted) return;
      _titleCtrl.text    = draft.title;
      _descCtrl.text     = draft.description;
      _categoryCtrl.text = draft.category;
      _startDate         = draft.startDate;
      _endDate           = draft.endDate;
      _planId            = draft.planId;
      _planCreatedAt     = draft.planCreatedAt;
      _sketchB64         = draft.sketch;
      if (draft.materials.isNotEmpty) {
        final all    = await _goinsRepo.getMaterials();
        final picked = <PickedMaterial>[];
        draft.materials.forEach((id, qty) {
          try {
            picked.add(PickedMaterial(
                item: MaterialItem.fromCustomId(id) ?? all.firstWhere((m) => m.id == id),
                quantity: qty));
          } catch (_) {}
        });
        if (mounted) setState(() => _pickedMaterials = picked);
      }
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint('load draft error: $e');
    }
  }

  // ── VIDEO PICKER ─────────────────────────────────────────
  Future<void> _pickVideo() async {
    try {
      if (kIsWeb) {
        // FIXED PROPERLY (Sept 2026): the previous fix here used
        // FilePicker + a "streamed" http request — but package:http's
        // StreamedRequest turned out NOT to actually stream on web at all
        // (a documented upstream bug: dart-lang/http#1030). Using the
        // browser's own native file input + raw XHR (see
        // web_video_helper_web.dart) is the real fix — the browser moves
        // the file using its own disk-backed mechanism, never as one big
        // Dart/JS array, which is what was crashing on large videos.
        final pick = await pickVideoFileWeb();
        if (pick != null) {
          setState(() {
            _webNativePick = pick;
            _video = null;
            _videoSizeBytes = pick.size;
          });
          _showSnack('Video selected: ${pick.name}');
        }
      } else {
        await [Permission.storage].request();
        final f = await _picker.pickVideo(source: ImageSource.gallery);
        if (f != null) {
          // .length() works on both native XFile paths and in-memory
          // picks; wrapped defensively since it's best-effort — a failed
          // size read should never block picking the video itself.
          int? size;
          try { size = await f.length(); } catch (_) {}
          setState(() {
            _video = f;
            _webNativePick = null;
            _videoSizeBytes = size;
          });
        }
      }
    } catch (e) {
      _showSnack('Could not pick video: $e', isError: true);
    }
  }

  bool get _hasVideo => _video != null || _webNativePick != null;
  String? get _pickedVideoName => _webNativePick?.name ?? _video?.name;

  Future<void> _pickThumbnail() async {
    try {
      if (kIsWeb) {
        final result = await FilePicker.platform.pickFiles(
            type: FileType.image, allowMultiple: false,
            withData: false, withReadStream: true);
        if (result != null && result.files.isNotEmpty) {
          final f = result.files.first;
          final builder2 = BytesBuilder(copy: false);
          await for (final chunk in f.readStream!) {
            builder2.add(chunk);
          }
          final bytes2 = builder2.takeBytes();
          setState(() => _thumbnail =
              XFile.fromData(bytes2, name: f.name, mimeType: 'image/jpeg'));
        }
      } else {
        await [Permission.storage].request();
        final f = await _picker.pickImage(source: ImageSource.gallery);
        if (f != null) setState(() => _thumbnail = f);
      }
    } catch (e) {
      _showSnack('Could not pick image: $e', isError: true);
    }
  }

  Future<void> _pickDate(bool isStart) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: (isStart ? _startDate : _endDate) ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate:  DateTime(2101),
      builder: (ctx, child) => Theme(
        data: Theme.of(ctx).copyWith(
          colorScheme: ColorScheme.light(
            primary: _blue,
            onPrimary: Colors.white,
            surface: _card,
            onSurface: _ink,
          ),
        ),
        child: child!,
      ),
    );
    if (picked != null) {
      setState(() => isStart ? _startDate = picked : _endDate = picked);
    }
  }

  Future<void> _openMaterialPicker() async {
    // Rule 25 reversed (Aug 2026, confirmed) — Goins are spent on
    // materials again, with debt allowed if it goes negative. Real balance
    // now passed so the picker's shortfall banner reflects reality instead
    // of always reporting "plenty of Goins" via the old 999999 placeholder.
    final myUserData = await UserRepository().getUserDataFromLocalDb();
    final title = _titleCtrl.text.trim();
    final category = _categoryCtrl.text.trim();
    final draftContext = title.isEmpty
        ? null
        : 'Project: "$title"${category.isNotEmpty ? ' ($category)' : ''}';
    final result = await showMaterialPicker(
        context: context,
        currentGoinsBalance: myUserData?.score ?? 0,
        existingPicked: _pickedMaterials,
        projectContext: draftContext);
    if (result != null) setState(() => _pickedMaterials = result);
  }

  String? _validateDraft() {
    if (_titleCtrl.text.trim().isEmpty)    return 'Title is required.';
    if (_categoryCtrl.text.trim().isEmpty) return 'Category is required.';
    if (_descCtrl.text.trim().isEmpty)     return 'Description is required.';
    return null;
  }

  String? _validateFinal() {
    final d = _validateDraft();
    if (d != null) return d;
    if (_startDate == null) return 'Start date is required.';
    if (_endDate == null)   return 'End date is required.';
    if (!_hasVideo)          return 'Please pick a project video.';
    return null;
  }

  Future<void> _handleSubmit({required bool isDraft}) async {
    if (_submitting) return; // already sending: ignore any second tap
    final error = isDraft ? _validateDraft() : _validateFinal();
    if (error != null) { _showSnack(error, isError: true); return; }
    final materialsMap = {for (final m in _pickedMaterials) m.item.id: m.quantity};

    if (isDraft) {
      // BUGFIX: this used to tag every non-mentor-session draft with the
      // literal string 'self' — the SAME value for every child who has
      // ever logged in on this device/browser. That made the childKey
      // filter in projects.dart's draft list completely useless for
      // telling siblings/classmates apart on a shared device — everyone's
      // drafts looked identically "mine". Use the real logged-in account's
      // own id instead, so each child's drafts are actually their own.
      final myUserData = await UserRepository().getUserDataFromLocalDb();
      final myOwnKey = myUserData?.id;
      await _ensurePlanId();

      _draftId = await _draftRepo.saveOrUpdateDraft(
        id:          _draftId > 0 ? _draftId : null,
        title:       _titleCtrl.text,
        description: _descCtrl.text,
        category:    _categoryCtrl.text,
        startDate:   _startDate,
        endDate:     _endDate,
        materials:   materialsMap,
        childKey:    SessionState.isChildSession
            ? SessionState.activeChildProfileId
            : myOwnKey,
        planId:        _planId,
        planCreatedAt: _planCreatedAt,
        sketch:        _sketchB64,
      );
      _showSnack('Saved as draft! ✅');
      // BEHAVIOR CHANGE (founder request): sending the materials-to-buy
      // list to a parent only makes sense NOW, while the project is still
      // being planned — not after the video is already uploaded and the
      // building is done. This reuses the real email-confirm flow that
      // already existed but was never actually wired to anything.
      if (_pickedMaterials.isNotEmpty && mounted) {
        await _showSendKitToParent();
      }
      if (mounted) {
        Navigator.pushNamedAndRemoveUntil(context, HomeScreen.id, (r) => false);
      }
      return;
    }

    setState(() => _submitting = true);
    _uploadKey ??= _newUploadKey();
    showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => const _UploadingDialog());

    try {
      await _ensurePlanId();
      final projectData = {
        if (_planId != null) 'planId': _planId,
        'uploadKey': _uploadKey,
        if (_sketchB64 != null) 'planSketch': _sketchB64,
        'title':       _titleCtrl.text,
        'description': _descCtrl.text,
        'startDate':   _startDate,
        'endDate':     _endDate,
        'category':    _categoryCtrl.text,
        'materials':   materialsMap,
        'collaboratorIds': _collaborators.map((c) => c['id']!).toList(),
        if (_selectedChallengeId != null) 'challengeId': _selectedChallengeId,
        'desiredPrivacyStatus': _desiredPrivacyStatus,
        if (_feeling != null) 'feeling': _feeling,
        if ((int.tryParse(_hoursCtrl.text.trim()) ?? 0) >= 1) 'hoursTaken': int.parse(_hoursCtrl.text.trim()).clamp(1, 500),
        if (_wentWrongCtrl.text.trim().isNotEmpty) 'wentWrong': _wentWrongCtrl.text.trim(),
      };
      // Web with a large-file-safe stream reference still available ->
      // stream it straight through, never buffering the whole video.
      // Web with a native file pick -> the real fix, native browser
      // upload (see web_video_helper_web.dart). Otherwise (mobile) -> the
      // original path, unchanged.
      final statusCode = _webNativePick != null
          ? await _draftRepo.uploadProjectsWebNative(projectData, _webNativePick!, _thumbnail)
          : await _draftRepo.uploadProjects(projectData, _video!, _thumbnail);
      if (mounted) Navigator.pop(context);

      if (statusCode == 201) {
        _uploadKey = null;
        if (_draftId > 0) await _draftRepo.deleteDraft(_draftId);
        if (mounted) await _showUploadCompleteDialog();
      } else {
        _showSnack('Upload failed. Please try again.', isError: true);
      }
    } catch (e) {
      if (mounted) Navigator.pop(context);
      _showSnack('Error: $e', isError: true);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  bool _isSendingKit = false;

  // Real two-option confirmation after upload (founder request) — replaces
  // the old silent "submitted" snackbar + auto-navigate-home.
  Future<void> _showUploadCompleteDialog() async {
    if (!mounted) return;
    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Column(children: [
          const Text('🎉', style: TextStyle(fontSize: 40)),
          const SizedBox(height: 8),
          Text('Project Uploaded!',
              style: GoogleFonts.nunito(fontWeight: FontWeight.w900, fontSize: 18)),
        ]),
        content: Text(
          'Your project is being reviewed. You\'ll be notified once it\'s approved.',
          textAlign: TextAlign.center,
          style: GoogleFonts.nunito(color: Colors.black54),
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              if (mounted) {
                // Start a fresh project right away.
                Navigator.of(context).pushReplacement(
                  MaterialPageRoute(builder: (_) => const AddDraftScreen()),
                );
              }
            },
            child: Text('Plan Another Project',
                style: GoogleFonts.nunito(fontWeight: FontWeight.w700)),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              if (mounted) {
                Navigator.pushNamedAndRemoveUntil(context, HomeScreen.id, (r) => false);
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF0A6CFF),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            child: Text('Done', style: GoogleFonts.nunito(fontWeight: FontWeight.w800, color: Colors.white)),
          ),
        ],
      ),
    );
  }

  Future<void> _showSendKitToParent() async {
    if (_pickedMaterials.isEmpty) return;
    // Pre-fill from the account's saved guardianEmail if set, so the child
    // can just confirm rather than typing it from scratch every time.
    final myUserData = await UserRepository().getUserDataFromLocalDb();
    final emailCtrl = TextEditingController(text: myUserData?.guardianEmail ?? '');
    if (!mounted) return;
    // BUGFIX (Aug 2026): sending/sent/err used to be declared INSIDE the
    // StatefulBuilder's builder callback below, which re-runs on every
    // setSt() rebuild — silently resetting all three to false/false/null
    // the instant doSend() tried to show a spinner/error/success state.
    // The button looked completely unresponsive even when a real request
    // was firing in the background. Same fix as the identical copy-pasted
    // bug in shop.dart's _showSendSheet(): declare these once, here,
    // outside the rebuilding closure.
    bool sending = false;
    bool sent = false;
    String? err;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: Container(
          decoration: const BoxDecoration(
            color: Color(0xFF1E293B),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
          child: StatefulBuilder(builder: (ctx2, setSt) {
            Future<void> doSend() async {
              if (_isSendingKit) return;
              final email = emailCtrl.text.trim();
              if (email.isEmpty || !email.contains('@')) {
                setSt(() => err = 'Please enter a valid email address');
                return;
              }
              _isSendingKit = true;
              setSt(() { sending = true; err = null; });
              try {
                final items = _pickedMaterials.map((p) => {
                  'name':    p.item.name,
                  'qty':     p.quantity,
                  'unit':    p.item.unit,
                  'icon':    p.item.icon ?? '🔩',
                  'amazonASIN': p.item.amazonUrl ?? '',
                  'amazonUrl':  p.item.amazonUrl ?? '',
                  'imageUrl':   p.item.imageUrl  ?? '',
                  'priceEstimate': null,
                }).toList();
                final res = await http.post(
                  Uri.parse('$apiBaseUrl/shop/send-to-parent'),
                  headers: {'Content-Type': 'application/json'},
                  body: jsonEncode({
                    'parentEmail': email,
                    'childName':   SessionState.activeChildName ?? 'Your child',
                    'items':       items,
                    'cartUrl':     '',
                  }),
                );
                _isSendingKit = false;
                if (res.statusCode == 200) {
                  setSt(() { sent = true; sending = false; });
                  await Future.delayed(const Duration(milliseconds: 300));
                  if (ctx2.mounted) Navigator.pop(ctx2);
                  if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text('Materials sent to $email ✓',
                        style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w700)),
                    backgroundColor: const Color(0xFF12B24A),
                    behavior: SnackBarBehavior.floating,
                    duration: const Duration(seconds: 4),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ));
                } else {
                  setSt(() { err = 'Failed to send. Try again.'; sending = false; });
                }
              } catch (e) {
                _isSendingKit = false;
                setSt(() { err = 'Network error. Try again.'; sending = false; });
              }
            }

            return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Center(child: Container(width: 40, height: 4,
                  decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2)))),
              const SizedBox(height: 16),
              Row(children: [
                const Text('🛒', style: TextStyle(fontSize: 22)),
                const SizedBox(width: 10),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Send Materials to Parent',
                      style: GoogleFonts.poppins(fontSize: 17, fontWeight: FontWeight.bold, color: Colors.white)),
                  Text('${_pickedMaterials.length} items — parent gets Amazon buy link',
                      style: GoogleFonts.poppins(fontSize: 12, color: Colors.white54)),
                ])),
                IconButton(icon: const Icon(Icons.close_rounded, color: Colors.white54),
                    onPressed: () => Navigator.pop(ctx2)),
              ]),
              const Divider(color: Colors.white12, height: 24),
              Text("Parent's email address",
                  style: GoogleFonts.poppins(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.white)),
              const SizedBox(height: 8),
              TextField(
                controller: emailCtrl,
                keyboardType: TextInputType.emailAddress,
                style: GoogleFonts.poppins(fontSize: 14, color: Colors.white),
                decoration: InputDecoration(
                  hintText: 'parent@example.com',
                  hintStyle: GoogleFonts.poppins(color: Colors.white38, fontSize: 14),
                  prefixIcon: const Icon(Icons.email_outlined, color: Colors.white38, size: 20),
                  filled: true, fillColor: const Color(0xFF0F172A),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                  errorText: err,
                  errorStyle: GoogleFonts.poppins(color: const Color(0xFFFF3B30)),
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: (sending || sent) ? null : doSend,
                  icon: sending
                      ? const SizedBox(width: 16, height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Text('🛒', style: TextStyle(fontSize: 16)),
                  label: Text(sending ? 'Sending...' : 'Send to Parent',
                      style: GoogleFonts.poppins(fontWeight: FontWeight.w700, fontSize: 14)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: sending ? Colors.grey : const Color(0xFFFF9900),
                    foregroundColor: Colors.white,
                    minimumSize: const Size(double.infinity, 50),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
                )),
            ]);
          }),
        ),
      ),
    );
  }

  void _showSnack(String msg, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg,
          style: GoogleFonts.nunito(
              color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700)),
      backgroundColor: isError ? _red : _green,
      behavior:        SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      margin: const EdgeInsets.all(12),
    ));
  }

  // ── BUILD ─────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark, // dark icons on light background
      child: Scaffold(
        backgroundColor: _bg,
        appBar: _buildAppBar(),
        body: _loading
            ? const Center(child: CircularProgressIndicator(color: _blue))
            : FadeTransition(
                opacity: _fadeCtrl,
                child: Form(
                  key: _formKey,
                  child: CustomScrollView(slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
                      sliver: SliverList(
                        delegate: SliverChildListDelegate([
                          _section(
                              emoji: '📋',
                              title: 'Project Details',
                              child: _buildDetails()),
                          const SizedBox(height: 12),
                          _section(
                              emoji: '✏️',
                              title: 'Sketch (optional)',
                              child: _buildSketch()),
                          const SizedBox(height: 12),
                          _buildMaterials(),
                          const SizedBox(height: 12),
                          _buildCollaborators(),
                          if (_openChallenges.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            _buildChallengePicker(),
                          ],
                          const SizedBox(height: 20),
                          // Part 2 (Nov 2026): these come after the project is finished and filmed.
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                            decoration: BoxDecoration(
                              color: const Color(0xFFEAF3FF),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: _cardBorder),
                            ),
                            child: Text(
                              '🎬 Finished making it? Add your video and tell us how it went.',
                              style: GoogleFonts.nunito(color: _ink, fontWeight: FontWeight.w900, fontSize: 14),
                            ),
                          ),
                          const SizedBox(height: 12),
                          _section(
                              emoji: '🎬',
                              title: 'Media',
                              child: _buildMedia()),
                          const SizedBox(height: 12),
                          _section(
                              emoji: '📅',
                              title: 'Timeline',
                              child: _buildTimeline()),
                          const SizedBox(height: 12),
                          _buildHowItWentCard(),
                          const SizedBox(height: 12),
                          _buildPrivacyStatusSelector(),
                        ]),
                      ),
                    ),
                  ]),
                ),
              ),
        bottomNavigationBar: _buildBottomBar(),
      ),
    );
  }

  PreferredSizeWidget _buildAppBar() => AppBar(
        backgroundColor: _accent,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded,
              color: Colors.white, size: 18),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          _draftId > 0 ? 'Edit Draft' : 'New Project',
          style: GoogleFonts.nunito(
              color: Colors.white,
              fontWeight: FontWeight.w900,
              fontSize: 18),
        ),
        actions: const [],
      );

  Widget _section(
          {required String emoji,
          required String title,
          required Widget child}) =>
      Container(
        decoration: BoxDecoration(
          color:        _card,
          borderRadius: BorderRadius.circular(16),
          border:       Border.all(color: _cardBorder),
          boxShadow: [
            BoxShadow(
              color:  Colors.black.withOpacity(0.04),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(emoji, style: const TextStyle(fontSize: 16)),
            const SizedBox(width: 8),
            Text(title,
                style: GoogleFonts.nunito(
                    color:      _ink,
                    fontWeight: FontWeight.w900,
                    fontSize:   14)),
          ]),
          const SizedBox(height: 14),
          child,
        ]),
      );

  Widget _buildDetails() => Column(children: [
        _buildPlanId(),
        const SizedBox(height: 12),
        _field(
            ctrl:  _titleCtrl,
            label: 'Title',
            hint:  'What did you build?',
            icon:  Icons.title_rounded),
        const SizedBox(height: 12),
        _field(
            ctrl:     _descCtrl,
            label:    'Description',
            hint:     'Describe your project and what you learned...',
            icon:     Icons.description_rounded,
            maxLines: 3),
        const SizedBox(height: 12),
        _buildCategoryDropdown(),
      ]);

  Widget _field({
    required TextEditingController ctrl,
    required String label,
    required String hint,
    required IconData icon,
    int maxLines = 1,
  }) =>
      TextFormField(
        controller: ctrl,
        maxLines:   maxLines,
        style: GoogleFonts.nunito(
            color: _ink, fontSize: 14, fontWeight: FontWeight.w700),
        cursorColor: _blue,
        decoration: InputDecoration(
          labelText: label,
          hintText:  hint,
          labelStyle: GoogleFonts.nunito(color: _muted, fontSize: 13),
          hintStyle:  GoogleFonts.nunito(color: const Color(0xFFCCCCDD), fontSize: 13),
          prefixIcon: Icon(icon, color: _muted, size: 18),
          filled:     true,
          fillColor:  const Color(0xFFE3EEFF),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide:   const BorderSide(color: Color(0xFFCFE3FF)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide:   const BorderSide(color: _blue, width: 1.5),
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        ),
      );

  Widget _buildCategoryDropdown() => DropdownButtonFormField<String>(
        value: (_categoryCtrl.text.isNotEmpty &&
                _categories.contains(_categoryCtrl.text))
            ? _categoryCtrl.text
            : null,
        dropdownColor: _card,
        style: GoogleFonts.nunito(
            color: _ink, fontSize: 14, fontWeight: FontWeight.w700),
        icon: const Icon(Icons.keyboard_arrow_down_rounded, color: _muted),
        decoration: InputDecoration(
          labelText: 'Category',
          labelStyle: GoogleFonts.nunito(color: _muted, fontSize: 13),
          prefixIcon: const Icon(Icons.category_rounded, color: _muted, size: 18),
          filled:    true,
          fillColor: const Color(0xFFE3EEFF),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide:   const BorderSide(color: Color(0xFFCFE3FF)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide:   const BorderSide(color: _blue, width: 1.5),
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        ),
        items: _categories
            .map((c) => DropdownMenuItem(
                  value: c,
                  child: Text(c,
                      style: GoogleFonts.nunito(color: _ink, fontSize: 14)),
                ))
            .toList(),
        onChanged: (v) => setState(() => _categoryCtrl.text = v ?? ''),
      );

  Widget _buildTimeline() => Row(children: [
        Expanded(child: _dateTile('Start Date', _startDate, () => _pickDate(true))),
        const SizedBox(width: 10),
        const Icon(Icons.arrow_forward_rounded, color: _muted, size: 18),
        const SizedBox(width: 10),
        Expanded(child: _dateTile('End Date', _endDate, () => _pickDate(false))),
      ]);

  Widget _dateTile(String label, DateTime? date, VoidCallback onTap) =>
      GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          decoration: BoxDecoration(
            color:        const Color(0xFFE3EEFF),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
                color: date != null ? _blue.withOpacity(0.5) : _cardBorder),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label,
                style: GoogleFonts.nunito(color: _muted, fontSize: 10)),
            const SizedBox(height: 4),
            Row(children: [
              Icon(Icons.calendar_today_rounded,
                  size:  13,
                  color: date != null ? _blue : _muted),
              const SizedBox(width: 6),
              Text(
                date != null
                    ? '${date.day}/${date.month}/${date.year}'
                    : 'Pick date',
                style: GoogleFonts.nunito(
                    color: date != null ? _ink : _muted,
                    fontSize:   12,
                    fontWeight: date != null
                        ? FontWeight.w700
                        : FontWeight.normal),
              ),
            ]),
          ]),
        ),
      );

  Widget _buildMedia() => Column(children: [
        _mediaTile(
          Icons.video_library_rounded,
          'Project Video',
          _hasVideo ? '✅ ${_pickedVideoName}' : 'Tap to pick a video file',
          _hasVideo,
          _pickVideo,
          _purple,
        ),
        if (_hasVideo && _isLargeVideo) _largeVideoBanner(),
        const SizedBox(height: 10),
      ]);

  // Stays visible for as long as a large video remains selected — through
  // picking AND through the actual upload — rather than a SnackBar that
  // vanishes after a few seconds and is easy to miss on a slow connection.
  Widget _largeVideoBanner() {
    final mb = ((_videoSizeBytes ?? 0) / (1024 * 1024)).round();
    final uploading = _submitting;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: uploading ? Colors.orange.withOpacity(0.12) : const Color(0xFFFFEFA8),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.orange.withOpacity(0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(uploading ? Icons.cloud_upload_rounded : Icons.info_outline_rounded,
              color: Colors.orange[800], size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              uploading
                  ? 'Uploading a large video ($mb MB) — please keep this tab open. '
                    'Closing it now will cancel the upload.'
                  : 'This video is large ($mb MB). Uploads can take several minutes — '
                    'keep this tab open and stay on a strong connection.',
              style: GoogleFonts.nunito(
                color: Colors.orange[900],
                fontSize: 12,
                fontWeight: uploading ? FontWeight.w700 : FontWeight.normal,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _mediaTile(IconData icon, String label, String sub, bool hasFile,
      VoidCallback onTap, Color accent) =>
      GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color:        const Color(0xFFE3EEFF),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
                color: hasFile ? accent.withOpacity(0.5) : _cardBorder),
          ),
          child: Row(children: [
            Container(
              width:  44, height: 44,
              decoration: BoxDecoration(
                color:        accent.withOpacity(0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: accent, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label,
                        style: GoogleFonts.nunito(
                            color:      _ink,
                            fontSize:   13,
                            fontWeight: FontWeight.w700)),
                    Text(sub,
                        style: GoogleFonts.nunito(
                            color:    hasFile ? accent : _muted,
                            fontSize: 11),
                        maxLines:  1,
                        overflow:  TextOverflow.ellipsis),
                  ]),
            ),
            Icon(Icons.chevron_right_rounded, color: _muted, size: 20),
          ]),
        ),
      );

  void _onCollabChanged(String text) {
    _collabDebounce?.cancel();
    final q = text.trim();
    if (q.isEmpty) {
      setState(() => _collabSuggestions = []);
      return;
    }
    _collabDebounce = Timer(const Duration(milliseconds: 300), () async {
      final seq = ++_collabQuerySeq;
      final results = await MiniguruApi().searchCollaborators(q);
      if (!mounted || seq != _collabQuerySeq) return;
      setState(() {
        _collabSuggestions = results
            .where((r) => !_collaborators.any((c) => c['id'] == r['id']))
            .toList();
      });
    });
  }

  void _pickCollabSuggestion(Map<String, dynamic> s) {
    final id = s['id'] as String;
    if (_collaborators.any((c) => c['id'] == id)) return;
    setState(() {
      _collaborators.add({'id': id, 'name': s['name'] as String});
      _collabSuggestions = [];
      _collabCtrl.clear();
    });
  }

  Future<void> _addCollaborator(String miniguruId) async {
    if (miniguruId.trim().isEmpty) return;
    if (_collaborators.any((c) => c['id'] == miniguruId.trim())) return;
    setState(() => _collabSearching = true);
    final result = await MiniguruApi().findCollaborator(miniguruId.trim());
    if (!mounted) return;
    setState(() => _collabSearching = false);
    if (result == null) {
      _showSnack(
        "Couldn't find that account. Ask your friend to open their own "
        "Profile page, tap their MiniGuru ID to copy it, and send you the "
        "exact text — it's easy to mistype or misremember.",
        isError: true,
      );
      return;
    }
    final id = result['id'] as String;
    if (_collaborators.any((c) => c['id'] == id)) {
      _showSnack('Already added.', isError: true);
      return;
    }
    setState(() {
      _collaborators.add({'id': id, 'name': result['name'] as String});
    });
  }

  Widget _buildChallengePicker() {
    return Container(
      decoration: BoxDecoration(
        color:        _card,
        borderRadius: BorderRadius.circular(16),
        border:       Border.all(color: _cardBorder),
        boxShadow: [
          BoxShadow(
            color:      Colors.black.withOpacity(0.04),
            blurRadius: 8,
            offset:     const Offset(0, 2),
          ),
        ],
      ),
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Text('🏆', style: TextStyle(fontSize: 16)),
          const SizedBox(width: 8),
          Text('Join a STEAM Challenge? (optional)',
              style: GoogleFonts.nunito(
                  color: _ink, fontWeight: FontWeight.w900, fontSize: 14)),
        ]),
        const SizedBox(height: 4),
        Text(
          "Pick a challenge and complete this project for it — you'll earn "
          'bonus Goins on top of the usual reward once your project is approved.',
          style: GoogleFonts.nunito(color: _muted, fontSize: 12),
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          value: _selectedChallengeId,
          isExpanded: true,
          decoration: InputDecoration(
            isDense: true,
            filled: true,
            fillColor: Colors.white,
            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: _cardBorder),
            ),
          ),
          hint: Text('None — just a regular project', style: GoogleFonts.nunito(fontSize: 13, color: _muted)),
          items: [
            DropdownMenuItem<String>(
              value: null,
              child: Text('None — just a regular project', style: GoogleFonts.nunito(fontSize: 13)),
            ),
            ..._openChallenges.map((c) => DropdownMenuItem<String>(
                  value: c['id'] as String,
                  child: Text(
                    "${c['categoryEmoji'] ?? '🏆'} ${c['title']} (+${c['goinsReward']} Goins)",
                    style: GoogleFonts.nunito(fontSize: 13),
                    overflow: TextOverflow.ellipsis,
                  ),
                )),
          ],
          onChanged: (v) => setState(() => _selectedChallengeId = v),
        ),
      ]),
    );
  }

  // Optional questions about the making (Nov 2026). Nothing here is required.
  Widget _buildHowItWentCard() {
    InputDecoration deco(String hint) => InputDecoration(
          hintText: hint,
          hintStyle: GoogleFonts.nunito(color: Colors.black38, fontSize: 13),
          counterText: '',
          isDense: true,
          filled: true,
          fillColor: const Color(0xFFE3EEFF),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
        );
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _cardBorder),
        boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.04), blurRadius: 8, offset: const Offset(0, 2))],
      ),
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Text('🛠️', style: TextStyle(fontSize: 16)),
          const SizedBox(width: 8),
          Expanded(child: Text('How did it go? (optional)',
              style: GoogleFonts.nunito(color: _ink, fontWeight: FontWeight.w900, fontSize: 14))),
        ]),
        const SizedBox(height: 4),
        Text('Skip any of these. Your answers may be shown with your video and help other children plan their own projects.',
            style: GoogleFonts.nunito(color: Colors.black54, fontSize: 12)),
        const SizedBox(height: 12),
        Text('How did you feel making it?', style: GoogleFonts.nunito(color: _ink, fontWeight: FontWeight.w800, fontSize: 13)),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 0, children: [
          for (final o in const [
            ['LOVED', '😍 Loved it'],
            ['LIKED', '😊 Liked working on it'],
            ['OKAY', '🙂 It was okay'],
            ['HARD', '😓 It was hard work'],
            ['JUST_FINISHED', '🏁 Just finished it'],
          ])
            ChoiceChip(
              label: Text(o[1], style: GoogleFonts.nunito(fontWeight: FontWeight.w800, fontSize: 13)),
              selected: _feeling == o[0],
              onSelected: (v) => setState(() => _feeling = v ? o[0] : null),
            ),
        ]),
        const SizedBox(height: 12),
        Text('About how many hours did the making take?', style: GoogleFonts.nunito(color: _ink, fontWeight: FontWeight.w800, fontSize: 13)),
        const SizedBox(height: 6),
        TextField(
          controller: _hoursCtrl,
          keyboardType: TextInputType.number,
          maxLength: 3,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          style: GoogleFonts.nunito(fontSize: 14),
          decoration: deco('e.g. 6'),
        ),
        const SizedBox(height: 12),
        Text('What went wrong, or what did you learn?', style: GoogleFonts.nunito(color: _ink, fontWeight: FontWeight.w800, fontSize: 13)),
        const SizedBox(height: 6),
        TextField(
          controller: _wentWrongCtrl,
          maxLength: 300,
          maxLines: 3,
          style: GoogleFonts.nunito(fontSize: 14),
          decoration: deco('e.g. The glue did not hold, so I used tape. Next time I will wait for it to dry.'),
        ),
        const SizedBox(height: 4),
        Text('Please do not write phone numbers, emails or addresses.',
            style: GoogleFonts.nunito(color: Colors.black45, fontSize: 11)),
      ]),
    );
  }

  // Required by YouTube API Services' Required Minimum Functionality —
  // the uploader must be able to set the video's privacy status
  // themselves, not have it decided entirely behind the scenes. PRIVATE
  // genuinely means "stays Unlisted on YouTube forever" (see
  // publishAndAwardProject on the backend) — this isn't cosmetic.
  Widget _buildPrivacyStatusSelector() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _cardBorder),
        boxShadow: [
          BoxShadow(color: Colors.black.withOpacity(0.04), blurRadius: 8, offset: const Offset(0, 2)),
        ],
      ),
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Text('🔒', style: TextStyle(fontSize: 16)),
          const SizedBox(width: 8),
          Text('Privacy Status — who can see this video?',
              style: GoogleFonts.nunito(color: _ink, fontWeight: FontWeight.w900, fontSize: 14)),
        ]),
        const SizedBox(height: 10),
        _privacyOption(
          value: 'PUBLIC',
          title: 'Public',
          subtitle: 'Our team checks every video first. Once approved, anyone can find and watch it on MiniGuru and YouTube.',
        ),
        const SizedBox(height: 8),
        _privacyOption(
          value: 'UNLISTED',
          title: 'Unlisted',
          subtitle: 'Only people with the exact video link can watch it. It will never appear in search or on public listings, even after review.',
        ),
        const SizedBox(height: 8),
        _privacyOption(
          value: 'PRIVATE',
          title: 'Private',
          subtitle: 'Only you and your reviewer can watch it — the most restricted option. Never shown publicly, even after review.',
        ),
      ]),
    );
  }

  Widget _privacyOption({required String value, required String title, required String subtitle}) {
    final selected = _desiredPrivacyStatus == value;
    return GestureDetector(
      onTap: () => setState(() => _desiredPrivacyStatus = value),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFFCFE3FF) : Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: selected ? const Color(0xFF0A6CFF) : _cardBorder, width: selected ? 1.5 : 1),
        ),
        child: Row(children: [
          Icon(selected ? Icons.radio_button_checked : Icons.radio_button_off,
              size: 20, color: selected ? const Color(0xFF0A6CFF) : _muted),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: GoogleFonts.nunito(fontSize: 13, fontWeight: FontWeight.w800, color: _ink)),
              Text(subtitle, style: GoogleFonts.nunito(fontSize: 11, color: _muted)),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _buildCollaborators() {
    return Container(
      decoration: BoxDecoration(
        color:        _card,
        borderRadius: BorderRadius.circular(16),
        border:       Border.all(color: _cardBorder),
        boxShadow: [
          BoxShadow(
            color:      Colors.black.withOpacity(0.04),
            blurRadius: 8,
            offset:     const Offset(0, 2),
          ),
        ],
      ),
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Text('🤝', style: TextStyle(fontSize: 16)),
          const SizedBox(width: 8),
          Text('Working with a friend? (optional)',
              style: GoogleFonts.nunito(
                  color: _ink, fontWeight: FontWeight.w900, fontSize: 14)),
        ]),
        const SizedBox(height: 4),
        Text(
          'Type a few letters of your friend\'s name — friends from your school '
          'show first. Goins from this project will be split equally between '
          'everyone added. Can only be added before you submit.',
          style: GoogleFonts.nunito(color: _muted, fontSize: 12),
        ),
        const SizedBox(height: 12),
        if (_collaborators.isNotEmpty) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _collaborators
                .map((c) => Chip(
                      label: Text(c['name']!,
                          style: GoogleFonts.nunito(
                              fontSize: 12, fontWeight: FontWeight.w700)),
                      backgroundColor: const Color(0xFFE3EEFF),
                      deleteIcon: const Icon(Icons.close, size: 16),
                      onDeleted: () =>
                          setState(() => _collaborators.remove(c)),
                    ))
                .toList(),
          ),
          const SizedBox(height: 12),
        ],
        Row(children: [
          Expanded(
            child: TextField(
              controller: _collabCtrl,
              style: GoogleFonts.nunito(fontSize: 13),
              decoration: InputDecoration(
                hintText: 'Type a name, or a full MiniGuru ID',
                hintStyle: GoogleFonts.nunito(fontSize: 12, color: _muted),
                isDense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: _cardBorder)),
              ),
              onChanged: _onCollabChanged,
              onSubmitted: (v) {
                _addCollaborator(v);
                _collabCtrl.clear();
                setState(() => _collabSuggestions = []);
              },
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            height: 40,
            child: ElevatedButton(
              onPressed: _collabSearching
                  ? null
                  : () {
                      _addCollaborator(_collabCtrl.text);
                      _collabCtrl.clear();
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: _blue,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
              child: _collabSearching
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.add, color: Colors.white, size: 20),
            ),
          ),
        ]),
        if (_collabSuggestions.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: _cardBorder),
            ),
            child: Column(
              children: _collabSuggestions.map((s) {
                final same = s['sameSchool'] == true;
                final name = (s['name'] ?? '').toString();
                return InkWell(
                  onTap: () => _pickCollabSuggestion(s),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    child: Row(children: [
                      CircleAvatar(
                        radius: 14,
                        backgroundColor: const Color(0xFFE3EEFF),
                        child: Text(
                          name.isNotEmpty ? name[0].toUpperCase() : '?',
                          style: GoogleFonts.nunito(
                              fontSize: 12, fontWeight: FontWeight.w800, color: _ink),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(name,
                                style: GoogleFonts.nunito(
                                    fontSize: 13, fontWeight: FontWeight.w800, color: _ink)),
                            Text((s['loginId'] ?? '').toString(),
                                style: GoogleFonts.nunito(fontSize: 11, color: _muted)),
                          ],
                        ),
                      ),
                      if (same)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: const Color(0xFFE6F7EC),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text('Your school',
                              style: GoogleFonts.nunito(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  color: const Color(0xFF0E9A3F))),
                        ),
                    ]),
                  ),
                );
              }).toList(),
            ),
          ),
        ],
      ]),
    );
  }

  Widget _buildMaterials() {
    return Container(
      decoration: BoxDecoration(
        color:        _card,
        borderRadius: BorderRadius.circular(16),
        border:       Border.all(color: _cardBorder),
        boxShadow: [
          BoxShadow(
            color:      Colors.black.withOpacity(0.04),
            blurRadius: 8,
            offset:     const Offset(0, 2),
          ),
        ],
      ),
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Text('🧰', style: TextStyle(fontSize: 16)),
          const SizedBox(width: 8),
          Text('Materials',
              style: GoogleFonts.nunito(
                  color: _ink, fontWeight: FontWeight.w900, fontSize: 14)),
        ]),
        const SizedBox(height: 14),
        if (_pickedMaterials.isEmpty)
          GestureDetector(
            onTap: _openMaterialPicker,
            child: Container(
              width:   double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 20),
              decoration: BoxDecoration(
                color:        const Color(0xFFE3EEFF),
                borderRadius: BorderRadius.circular(12),
                border:       Border.all(
                    color: _cardBorder, style: BorderStyle.solid),
              ),
              child: Column(children: [
                const Text('📦', style: TextStyle(fontSize: 32)),
                const SizedBox(height: 8),
                Text('No materials selected yet',
                    style: GoogleFonts.nunito(color: _muted, fontSize: 13)),
                const SizedBox(height: 4),
                Text('Tap to pick materials for your project',
                    style: GoogleFonts.nunito(
                        color: _blue, fontSize: 12, fontWeight: FontWeight.w700)),
              ]),
            ),
          )
        else ...[
          ..._pickedMaterials.map((pm) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(children: [
                  Container(
                    width:  36, height: 36,
                    decoration: BoxDecoration(
                        color:        const Color(0xFFE3EEFF),
                        borderRadius: BorderRadius.circular(8)),
                    child: pm.item.imageUrl != null &&
                            pm.item.imageUrl!.isNotEmpty
                        ? ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.network(pm.item.imageUrl!,
                                fit:          BoxFit.contain,
                                errorBuilder: (_, __, ___) => const Center(
                                    child: Text('📦',
                                        style: TextStyle(fontSize: 16)))))
                        : const Center(
                            child:
                                Text('📦', style: TextStyle(fontSize: 16))),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(pm.item.name,
                              style: GoogleFonts.nunito(
                                  color:      _ink,
                                  fontSize:   13,
                                  fontWeight: FontWeight.w700)),
                          Text('×${pm.quantity} ${pm.item.unit}',
                              style: GoogleFonts.nunito(
                                  color: _muted, fontSize: 11)),
                        ]),
                  ),
                ]),
              )),
          const SizedBox(height: 8),
        ],
        const SizedBox(height: 4),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: _openMaterialPicker,
            icon:  const Icon(Icons.add_rounded, size: 18),
            label: Text(
              _pickedMaterials.isEmpty
                  ? 'Pick Materials'
                  : 'Edit Materials',
              style: GoogleFonts.nunito(
                  fontWeight: FontWeight.w800, fontSize: 13),
            ),
            style: OutlinedButton.styleFrom(
              foregroundColor: _blue,
              side:            const BorderSide(color: _blue),
              padding:         const EdgeInsets.symmetric(vertical: 12),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _buildBottomBar() => SafeArea(
        child: Container(
          padding:   const EdgeInsets.fromLTRB(16, 10, 16, 12),
          decoration: BoxDecoration(
            color:  _card,
            border: const Border(top: BorderSide(color: Color(0xFFCFE3FF))),
            boxShadow: [
              BoxShadow(
                color:      Colors.black.withOpacity(0.05),
                blurRadius: 12,
                offset:     const Offset(0, -3),
              ),
            ],
          ),
          child: Row(children: [
            // Materials summary — Goins are earned only on admin approval,
            // never spent here (Rule 25). This is informational only.
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize:       MainAxisSize.min,
                  children: [
                    Text('Materials selected · Goins cost',
                        style: GoogleFonts.nunito(
                            color: _muted, fontSize: 11)),
                    Text(
                      _pickedMaterials.isEmpty
                          ? 'None yet'
                          : '${_pickedMaterials.length} item${_pickedMaterials.length > 1 ? 's' : ''} · ${_pickedMaterials.fold<int>(0, (s, m) => s + m.totalGoins)} Goins',
                      style: GoogleFonts.nunito(
                          color:      _blue,
                          fontSize:   13,
                          fontWeight: FontWeight.w800),
                    ),
                  ]),
            ),
            // Save draft
            GestureDetector(
              onTap: () => _handleSubmit(isDraft: true),
              child: Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 14, vertical: 10),
                margin: const EdgeInsets.only(right: 8),
                decoration: BoxDecoration(
                  color:        const Color(0xFFE3EEFF),
                  borderRadius: BorderRadius.circular(12),
                  border:       Border.all(color: _cardBorder),
                ),
                child: Text('Save Draft',
                    style: GoogleFonts.nunito(
                        color:      _blue,
                        fontSize:   13,
                        fontWeight: FontWeight.w800)),
              ),
            ),
            // Submit
            GestureDetector(
              onTap: _submitting ? null : () => _handleSubmit(isDraft: false),
              child: Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 18, vertical: 10),
                decoration: BoxDecoration(
                  color:        _blue,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(
                    Icons.upload_rounded,
                    color: Colors.white,
                    size:  16,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    _submitting ? 'Uploading...' : 'Submit',
                    style: GoogleFonts.nunito(
                        color:      Colors.white,
                        fontSize:   13,
                        fontWeight: FontWeight.w800),
                  ),
                ]),
              ),
            ),
          ]),
        ),
      );
}

// ── Uploading dialog ──────────────────────────────────────────────────────────
class _UploadingDialog extends StatefulWidget {
  const _UploadingDialog();
  @override
  State<_UploadingDialog> createState() => _UploadingDialogState();
}

class _UploadingDialogState extends State<_UploadingDialog> {
  Timer? _slowTimer;
  bool _slow = false;

  @override
  void initState() {
    super.initState();
    _slowTimer = Timer(const Duration(seconds: 45), () {
      if (mounted) setState(() => _slow = true);
    });
  }

  @override
  void dispose() {
    _slowTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: _card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const CircularProgressIndicator(color: _blue, strokeWidth: 3),
          const SizedBox(height: 20),
          Text('Uploading your project...',
              style: GoogleFonts.nunito(
                  color:      _ink,
                  fontSize:   15,
                  fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text(_slow ? "Still working, please don't tap again 🙏\nBig videos can take a few minutes." : 'This may take a minute 🎬',
              textAlign: TextAlign.center,
              style: GoogleFonts.nunito(color: _muted, fontSize: 12)),
        ]),
      ),
    );
  }
}

// ── Project Kit Popup ─────────────────────────────────────────────────────────
Future<void> showProjectKitPopup({
  required BuildContext context,
  required List<PickedMaterial> pickedMaterials,
}) async {
  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _ProjectKitSheet(pickedMaterials: pickedMaterials),
  );
}

class _ProjectKitSheet extends StatelessWidget {
  final List<PickedMaterial> pickedMaterials;
  const _ProjectKitSheet({required this.pickedMaterials});

  static const _bg     = Color(0xFFE3EEFF);
  static const _accent = Color(0xFF0A6CFF);
  static const _amber  = Color(0xFFFFB800);
  static const _ink    = Color(0xFF1A1A2E);
  static const _muted  = Color(0xFF5F5F88);

  @override
  Widget build(BuildContext context) {
    final withLink    = pickedMaterials.where((m) => (m.item.amazonUrl ?? '').isNotEmpty).toList();
    final withoutLink = pickedMaterials.where((m) => (m.item.amazonUrl ?? '').isEmpty).toList();

    return Container(
      decoration: const BoxDecoration(
        color: _bg,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Handle bar
          Center(
            child: Container(
              width: 40, height: 4,
              decoration: BoxDecoration(
                color: Colors.black12,
                borderRadius: BorderRadius.circular(2)),
            ),
          ),
          const SizedBox(height: 16),

          // Header
          Row(children: [
            const Text('🛒', style: TextStyle(fontSize: 22)),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Your Project Kit',
                  style: GoogleFonts.nunito(
                    fontSize: 18, fontWeight: FontWeight.w900, color: _ink)),
                Text('Materials needed to build your project',
                  style: GoogleFonts.nunito(fontSize: 12, color: _muted)),
              ]),
            ),
            IconButton(
              icon: const Icon(Icons.close_rounded, color: _muted),
              onPressed: () => Navigator.pop(context),
            ),
          ]),

          const SizedBox(height: 4),
          const Divider(),
          const SizedBox(height: 8),

          // Materials with Amazon links
          if (withLink.isNotEmpty) ...[
            Text('Buy on Amazon',
              style: GoogleFonts.nunito(
                fontSize: 12, fontWeight: FontWeight.w800,
                color: _accent)),
            const SizedBox(height: 8),
            ...withLink.map((m) => _KitItem(picked: m, hasLink: true)),
            const SizedBox(height: 12),
          ],

          // Materials without Amazon links
          if (withoutLink.isNotEmpty) ...[
            Text('Buy locally / stationery store',
              style: GoogleFonts.nunito(
                fontSize: 12, fontWeight: FontWeight.w800,
                color: _muted)),
            const SizedBox(height: 8),
            ...withoutLink.map((m) => _KitItem(picked: m, hasLink: false)),
            const SizedBox(height: 12),
          ],

          // Send to parent button
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: () {
                Navigator.pop(context);
                // TODO: wire to send-to-parent flow
              },
              icon: const Icon(Icons.send_rounded, size: 16),
              label: Text('Send Kit to Parent',
                style: GoogleFonts.nunito(
                  fontWeight: FontWeight.w800, fontSize: 14)),
              style: ElevatedButton.styleFrom(
                backgroundColor: _accent,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _KitItem extends StatelessWidget {
  final PickedMaterial picked;
  final bool hasLink;
  const _KitItem({required this.picked, required this.hasLink});

  static const _accent = Color(0xFF0A6CFF);
  static const _amber  = Color(0xFFFFB800);
  static const _ink    = Color(0xFF1A1A2E);
  static const _muted  = Color(0xFF5F5F88);

  @override
  Widget build(BuildContext context) {
    final imageUrl = picked.item.imageUrl ?? '';
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: hasLink
            ? _accent.withOpacity(0.2)
            : Colors.black.withOpacity(0.06)),
      ),
      child: Row(children: [
        // Image or emoji
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Container(
            width: 44, height: 44,
            color: const Color(0xFFF0F0FF),
            child: imageUrl.isNotEmpty
              ? Image.network(imageUrl, fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) =>
                    Center(child: Text(picked.item.icon ?? '📦',
                      style: const TextStyle(fontSize: 22))))
              : Center(child: Text(picked.item.icon ?? '📦',
                  style: const TextStyle(fontSize: 22))),
          ),
        ),
        const SizedBox(width: 12),

        // Name + qty
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(picked.item.name,
              style: GoogleFonts.nunito(
                fontSize: 13, fontWeight: FontWeight.w700, color: _ink),
              maxLines: 1, overflow: TextOverflow.ellipsis),
            Text('Qty: ${picked.quantity}  •  ${picked.item.unit ?? "piece"}',
              style: GoogleFonts.nunito(fontSize: 11, color: _muted)),
          ]),
        ),

        // Action button
        if (hasLink)
          GestureDetector(
            onTap: () async {
              final url = picked.item.amazonUrl ?? '';
              if (url.isNotEmpty) {
                final uri = Uri.parse(url);
                if (await canLaunchUrl(uri)) launchUrl(uri,
                  mode: LaunchMode.externalApplication);
              }
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFFFF9900),
                borderRadius: BorderRadius.circular(8)),
              child: Text('Amazon →',
                style: GoogleFonts.nunito(
                  fontSize: 11, fontWeight: FontWeight.w800,
                  color: Colors.white)),
            ),
          )
        else
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.black.withOpacity(0.05),
              borderRadius: BorderRadius.circular(8)),
            child: Text('Local shop',
              style: GoogleFonts.nunito(
                fontSize: 11, fontWeight: FontWeight.w700,
                color: _muted)),
          ),
      ]),
    );
  }
}