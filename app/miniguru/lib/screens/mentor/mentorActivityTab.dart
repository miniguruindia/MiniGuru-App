import 'package:flutter/material.dart' hide Text;
import 'package:miniguru/widgets/mgText.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:miniguru/constants.dart';
import 'package:miniguru/models/ChildProfile.dart';
import 'package:miniguru/models/Projects.dart';
import 'package:miniguru/network/MiniguruApi.dart';
import 'package:miniguru/models/User.dart';
import 'package:miniguru/repository/projectRepository.dart';
import 'package:miniguru/screens/projectDetailsScreen.dart';
import 'package:miniguru/repository/draftsRepository.dart';
import 'package:miniguru/screens/addDraftScreen.dart';
import 'package:miniguru/state/sessionState.dart';
import 'package:miniguru/screens/homeScreen.dart';
import 'package:miniguru/screens/mentor/goinsTopUpRequestsScreen.dart';
import 'package:miniguru/screens/mentor/addChildScreen.dart';
import 'package:miniguru/screens/mentor/bulkAddStudentsScreen.dart';
import 'package:miniguru/screens/mentor/pinEntryScreen.dart';

class MentorActivityTab extends StatefulWidget {
  const MentorActivityTab({super.key});

  @override
  State<MentorActivityTab> createState() => _MentorActivityTabState();
}

class _MentorActivityTabState extends State<MentorActivityTab> {
  late MiniguruApi _api;
  late ProjectRepository _projectRepo;
  final _draftRepo = DraftRepository();
  List<ChildProfile> _children = [];
  List<Project> _projects = [];
  User? _user;
  bool _isLoading = true;
  String? _selectedChildId; // null = all children
  int _pendingTopUpCount = 0;
  String _search = ''; // search by project name or learner name
  Map<String, int> _views = {}; // YouTube views by video id (for the 'Top by YouTube views' box)

  // Merged in from the old separate "Learners" tab (MentorChildrenTab).
  final List<List<Color>> _learnerGradients = const [
    [Color(0xFF0A6CFF), Color(0xFF7DB2FF)],
    [Color(0xFFFFB800), Color(0xFFFFD84D)],
    [Color(0xFF12B24A), Color(0xFF5FD58A)],
    [Color(0xFFE74C3C), Color(0xFFFF3B30)],
    [Color(0xFF4C94FF), Color(0xFFA9CBFF)],
  ];

  @override
  void initState() {
    super.initState();
    _api = MiniguruApi();
    _projectRepo = ProjectRepository();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final userResult = await _api.getUserData();
      final childrenResult = await _api.getMentorChildren();
      final projectsResult = await _api.getMentorChildrenProjects();
      final topUpRequests = await _api.getMentorPendingTopUpRequests();
      if (mounted) {
        setState(() {
          _user = userResult;
          _children = childrenResult;
          _projects = projectsResult;
          _pendingTopUpCount = topUpRequests.length;
          _isLoading = false;
        });
        _loadViews();
      }
    } catch (e) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  static String _ytIdOf(String raw) {
    final m = RegExp(r'(?:v=|youtu\.be/|embed/|shorts/)([A-Za-z0-9_-]{11})').firstMatch(raw);
    return m?.group(1) ?? '';
  }

  Future<void> _loadViews() async {
    final ids = _projects.map((p) => _ytIdOf(p.video)).where((i) => i.isNotEmpty).toSet().toList();
    final got = <String, int>{};
    for (var i = 0; i < ids.length; i += 50) {
      got.addAll(await _api.fetchYoutubeViews(ids.sublist(i, i + 50 > ids.length ? ids.length : i + 50)));
    }
    if (mounted) setState(() => _views = got);
  }

  // Applies the learner chip, then the search box (project name, category or learner name).
  List<Project> _filteredProjects() {
    final base = _childFilteredProjects();
    final q = _search.trim().toLowerCase();
    if (q.isEmpty) return base;
    final nameByUser = <String, String>{
      for (final c in _children)
        if (c.linkedUserId != null) c.linkedUserId!: c.name.toLowerCase(),
    };
    return base.where((p) =>
        p.title.toLowerCase().contains(q) ||
        p.author.toLowerCase().contains(q) ||
        p.category.toLowerCase().contains(q) ||
        (nameByUser[p.userId] ?? '').contains(q)).toList();
  }

  Widget _buildSearchBox() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: TextField(
        onChanged: (v) => setState(() => _search = v),
        decoration: InputDecoration(
          hintText: 'Search a project or learner name...',
          prefixIcon: const Icon(Icons.search, size: 20),
          isDense: true,
          filled: true,
          fillColor: Colors.white,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: Colors.grey.shade300),
          ),
        ),
      ),
    );
  }

  List<Project> _childFilteredProjects() {
    if (_selectedChildId == null) return _projects;
    final child = _children.firstWhere(
      (c) => c.id == _selectedChildId,
      orElse: () => _children.first,
    );
    // BUGFIX: was matching by checking if the project TITLE started with
    // the child's name — fragile and often wrong. Now matches real
    // ownership via the child's independent-login user id. A child with
    // no linkedUserId yet (not independently registered) has no way to
    // be matched to a project owner, so they correctly show none here.
    if (child.linkedUserId == null) return [];
    return _projects.where((p) => p.userId == child.linkedUserId).toList();
  }

  // ── Batch snapshot — used by _buildBatchSnapshot() below ─────────────
  ChildProfile? _topPerformer() {
    if (_children.isEmpty) return null;
    final sorted = [..._children]..sort((a, b) => b.score.compareTo(a.score));
    return sorted.first;
  }

  void _showUploadDialog() {
    final Set<String> selected = {};
    String searchQuery = '';
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Container(
          height: MediaQuery.of(ctx).size.height * 0.85,
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: EdgeInsets.only(
            left: 24, right: 24, top: 20,
            bottom: MediaQuery.of(ctx).viewInsets.bottom + 24,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40, height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey[300],
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Text('Upload Video for...',
                  style: GoogleFonts.nunito(
                      fontSize: 20, fontWeight: FontWeight.w900)),
              const SizedBox(height: 6),
              Text('Select which learner(s) this video belongs to',
                  style: GoogleFonts.nunito(
                      fontSize: 13, color: Colors.grey[700])),
              const SizedBox(height: 16),
              TextField(
                onChanged: (q) => setSheet(() => searchQuery = q),
                decoration: InputDecoration(
                  hintText: 'Search learner by name...',
                  prefixIcon: const Icon(Icons.search, size: 20),
                  filled: true,
                  fillColor: Colors.grey[50],
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: _children.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Text('No children added yet.',
                            style: GoogleFonts.nunito(color: Colors.grey[400])),
                      )
                    : Builder(builder: (context) {
                        final visibleChildren = searchQuery.isEmpty
                            ? _children
                            : _children
                                .where((c) => c.name
                                    .toLowerCase()
                                    .contains(searchQuery.toLowerCase()))
                                .toList();
                        if (visibleChildren.isEmpty) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            child: Text('No learner matches "$searchQuery".',
                                style:
                                    GoogleFonts.nunito(color: Colors.grey[400])),
                          );
                        }
                        return ListView.builder(
                        itemCount: visibleChildren.length,
                        itemBuilder: (context, index) {
                          final child = visibleChildren[index];
                          final isSelected = selected.contains(child.id);
                          return GestureDetector(
                            onTap: () => setSheet(() {
                              if (isSelected) {
                                selected.remove(child.id);
                              } else {
                                selected.add(child.id);
                              }
                            }),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 150),
                              margin: const EdgeInsets.only(bottom: 10),
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? pastelBlueText.withOpacity(0.08)
                                    : Colors.grey[50],
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: isSelected
                                      ? pastelBlueText
                                      : Colors.grey[200]!,
                                  width: isSelected ? 2 : 1,
                                ),
                              ),
                              child: Row(
                                children: [
                                  CircleAvatar(
                                    radius: 20,
                                    backgroundColor:
                                        pastelBlueText.withOpacity(0.15),
                                    child: Text(child.name[0].toUpperCase(),
                                        style: GoogleFonts.nunito(
                                            fontWeight: FontWeight.w900,
                                            color: pastelBlueText)),
                                  ),
                                  const SizedBox(width: 12),
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(child.name,
                                          style: GoogleFonts.nunito(
                                              fontSize: 15,
                                              fontWeight: FontWeight.w800)),
                                      if (child.grade != null)
                                        Text('Grade ${child.grade}',
                                            style: GoogleFonts.nunito(
                                                fontSize: 12,
                                                color: Colors.grey[700])),
                                    ],
                                  ),
                                  const Spacer(),
                                  AnimatedContainer(
                                    duration: const Duration(milliseconds: 150),
                                    width: 24,
                                    height: 24,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: isSelected
                                          ? pastelBlueText
                                          : Colors.transparent,
                                      border: Border.all(
                                        color: isSelected
                                            ? pastelBlueText
                                            : Colors.grey[300]!,
                                        width: 2,
                                      ),
                                    ),
                                    child: isSelected
                                        ? const Icon(Icons.check,
                                            color: Colors.white, size: 14)
                                        : null,
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                        );
                      }),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: ElevatedButton(
                  onPressed: selected.isEmpty
                      ? null
                      : () {
                          Navigator.pop(ctx);
                          _proceedToUpload(selected.toList());
                        },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: pastelBlueText,
                    disabledBackgroundColor: Colors.grey[300],
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                  child: Text(
                    selected.isEmpty
                        ? 'Select at least one learner'
                        : 'Continue with ${selected.length} learner${selected.length > 1 ? 's' : ''}',
                    style: GoogleFonts.nunito(
                        fontSize: 15, fontWeight: FontWeight.w800),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _proceedToUpload(List<String> childIds) async {
    // Set session to first selected child
    final child = _children.firstWhere((c) => childIds.contains(c.id));
    SessionState.setChild(child.id, child.name, child.avatar);

    // Any OTHER selected children become real collaborators on this project
    // (equal Goins split on approval — same mechanism a child uses when
    // adding a friend themselves). Children without an independent login
    // yet (no linkedUserId) can't be added this way — skipped with a note.
    final extraChildren =
        _children.where((c) => childIds.contains(c.id) && c.id != child.id).toList();
    final presetCollaborators = extraChildren
        .where((c) => c.linkedUserId != null)
        .map((c) => {'id': c.linkedUserId!, 'name': c.name})
        .toList();
    final skippedChildren =
        extraChildren.where((c) => c.linkedUserId == null).map((c) => c.name).toList();

    // Offer this child's existing local drafts (if any exist on THIS
    // device) alongside starting a fresh project. Drafts are local-storage
    // only and never synced to the backend, so this only finds drafts the
    // child made on this same device/browser.
    final drafts = await _draftRepo.getDrafts(
      childKey: child.id,
      alsoMatchKeys: child.linkedUserId != null ? [child.linkedUserId!] : null,
    );

    if (!mounted) {
      SessionState.clearChild();
      return;
    }

    final choice = await showModalBottomSheet<int?>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('Upload for ${child.name}',
                style:
                    GoogleFonts.nunito(fontSize: 18, fontWeight: FontWeight.w900)),
            const SizedBox(height: 12),
            ListTile(
              leading: const Icon(Icons.add_circle_outline),
              title: const Text('Start a new project'),
              onTap: () => Navigator.pop(ctx, -1),
            ),
            if (drafts.isNotEmpty) const Divider(),
            if (drafts.isNotEmpty)
              Text('Or continue an existing draft on this device:',
                  style: GoogleFonts.nunito(fontSize: 12, color: Colors.grey[700])),
            ...drafts.map((d) => ListTile(
                  leading: const Icon(Icons.description_outlined),
                  title: Text(d.title),
                  subtitle: Text(d.category),
                  onTap: () => Navigator.pop(ctx, d.id),
                )),
          ]),
        ),
      ),
    );

    if (choice == null) {
      SessionState.clearChild();
      return;
    }

    if (!mounted) {
      SessionState.clearChild();
      return;
    }

    if (skippedChildren.isNotEmpty && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            "${skippedChildren.join(', ')} could not be added as a collaborator "
            "(no independent login set up yet) — ask an admin to complete their account."),
      ));
    }

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AddDraftScreen(
          draftId: choice == -1 ? null : choice,
          presetCollaborators: presetCollaborators,
        ),
      ),
    );
    SessionState.clearChild();
    _loadData();
  }

  Future<void> _addExistingChildDialog() async {
    final idCtrl = TextEditingController();
    final gradeCtrl = TextEditingController();
    String? error;
    Map<String, dynamic>? found;
    bool busy = false;
    await showDialog(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(builder: (ctx, setD) {
        Future<void> find() async {
          setD(() { busy = true; error = null; found = null; });
          final r = await _api.lookupExistingChild(idCtrl.text.trim());
          setD(() {
            busy = false;
            if (r['error'] != null) { error = r['error'].toString(); } else { found = r; }
          });
        }
        Future<void> add() async {
          setD(() { busy = true; error = null; });
          final r = await _api.addExistingChild(idCtrl.text.trim(), grade: gradeCtrl.text.trim());
          if (r['error'] != null) {
            setD(() { busy = false; error = r['error'].toString(); });
            return;
          }
          if (dialogCtx.mounted) Navigator.pop(dialogCtx);
          if (!mounted) return;
          await showDialog(
            context: context,
            builder: (c2) => AlertDialog(
              title: Text('Child added', style: GoogleFonts.nunito(fontWeight: FontWeight.w900)),
              content: Text(
                '${found?['name'] ?? 'The child'} is now in your list.\n\n'
                'Their own login, Goins and projects are unchanged.\n'
                'PIN for your view of this child: ${r['pin']}\n(write it down — it is shown only now)',
                style: GoogleFonts.nunito()),
              actions: [TextButton(onPressed: () => Navigator.pop(c2), child: const Text('OK'))],
            ),
          );
          _loadData();
        }
        return AlertDialog(
          title: Text('Add existing child', style: GoogleFonts.nunito(fontWeight: FontWeight.w900)),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text("Type the child's MiniGuru login ID (for example riya.sharma@miniguru.in).",
                  style: GoogleFonts.nunito(fontSize: 13, color: Colors.grey[700])),
              const SizedBox(height: 12),
              TextField(
                controller: idCtrl,
                enabled: found == null && !busy,
                decoration: const InputDecoration(labelText: 'Login ID', border: OutlineInputBorder()),
                onSubmitted: (_) { if (found == null && !busy) find(); },
              ),
              if (found != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: const Color(0xFFC8F2D4), borderRadius: BorderRadius.circular(12)),
                  child: Text('Found: ${found!['name']} (age ${found!['age']})\nAdd this child to your school?',
                      style: GoogleFonts.nunito(fontWeight: FontWeight.w800)),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: gradeCtrl,
                  decoration: const InputDecoration(labelText: 'Grade / class (optional)', border: OutlineInputBorder()),
                ),
              ],
              if (error != null) ...[
                const SizedBox(height: 12),
                Text(error!, style: GoogleFonts.nunito(color: const Color(0xFFFF3B30), fontWeight: FontWeight.w700)),
              ],
            ]),
          ),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(dialogCtx), child: const Text('Cancel')),
            if (found == null)
              ElevatedButton(onPressed: busy ? null : find, child: Text(busy ? 'Searching...' : 'Find child'))
            else
              ElevatedButton(onPressed: busy ? null : add, child: Text(busy ? 'Adding...' : 'Yes, add')),
          ],
        );
      }),
    );
  }

  Widget _buildLearnersSection() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('My Learners',
                    style: GoogleFonts.nunito(
                        fontSize: 16, fontWeight: FontWeight.w900, color: Colors.black87)),
              ),
              TextButton.icon(
                onPressed: _showAddLearnerOptions,
                icon: const Icon(Icons.person_add, size: 18, color: pastelBlueText),
                label: Text('Add Learner',
                    style: GoogleFonts.nunito(
                        fontWeight: FontWeight.w800, color: pastelBlueText, fontSize: 13)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          if (_children.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text('No learners yet — tap "Add Learner" to get started',
                  style: GoogleFonts.nunito(fontSize: 13, color: Colors.grey[700])),
            )
          else
            SizedBox(
              height: 176,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _children.length,
                separatorBuilder: (_, __) => const SizedBox(width: 12),
                itemBuilder: (context, index) => SizedBox(
                  width: 132,
                  child: _buildLearnerCard(_children[index], index),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildLearnerCard(ChildProfile child, int index) {
    final colors = _learnerGradients[index % _learnerGradients.length];
    // BUGFIX/SMOOTHING (Aug 2026): "teacher uploading video on behalf of
    // student is not smooth" — the only way to reach the upload flow used
    // to be the FAB → a full search-and-select-again sheet, duplicating a
    // child the teacher is already looking at right here on the card.
    // Added a small camera-badge shortcut that jumps straight into
    // _proceedToUpload([child.id]) for the single-child case (by far the
    // common one), skipping both the PIN prompt (uploading doesn't need
    // it — the teacher is already authenticated as mentor, same
    // authorization boundary the FAB flow already uses) and the
    // search/select step. The full card tap still goes through PinEntry to
    // VIEW the child's own session, unchanged.
    return Stack(
      clipBehavior: Clip.none,
      children: [
        GestureDetector(
          onTap: () async {
            final verified = await Navigator.push<bool>(
              context,
              MaterialPageRoute(builder: (_) => PinEntryScreen(child: child)),
            );
            if (verified == true && mounted) {
              SessionState.setChild(child.id, child.name, child.avatar);
              Navigator.of(context).pushAndRemoveUntil(
                MaterialPageRoute(builder: (_) => const HomeScreen()),
                (route) => false,
              );
            }
          },
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18),
              boxShadow: [
                BoxShadow(
                    color: Colors.black.withOpacity(0.06),
                    blurRadius: 10,
                    offset: const Offset(0, 3)),
              ],
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(colors: colors),
                    shape: BoxShape.circle,
                  ),
                  child: Center(
                    child: Text(child.name[0].toUpperCase(),
                        style: GoogleFonts.nunito(
                            fontSize: 22, fontWeight: FontWeight.w900, color: Colors.white)),
                  ),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text(child.name,
                      style: GoogleFonts.nunito(
                          fontSize: 13, fontWeight: FontWeight.w900, color: Colors.black87),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ),
                if (child.grade != null) ...[
                  const SizedBox(height: 2),
                  Text('Grade ${child.grade}',
                      style: GoogleFonts.nunito(fontSize: 11, color: Colors.grey[700])),
                ],
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFEFA8),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('🪙', style: TextStyle(fontSize: 10)),
                      const SizedBox(width: 3),
                      Text('${child.score}',
                          style: GoogleFonts.nunito(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              color: const Color(0xFFFFB800))),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        Positioned(
          top: -6,
          right: -6,
          child: GestureDetector(
            onTap: () => _proceedToUpload([child.id]),
            child: Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: pastelBlueText,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
                boxShadow: [
                  BoxShadow(
                      color: Colors.black.withOpacity(0.12),
                      blurRadius: 4,
                      offset: const Offset(0, 2)),
                ],
              ),
              child: const Icon(Icons.videocam, color: Colors.white, size: 15),
            ),
          ),
        ),
      ],
    );
  }

  void _showAddLearnerOptions() {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('Add Learners',
              style: GoogleFonts.nunito(fontSize: 18, fontWeight: FontWeight.w900)),
          const SizedBox(height: 20),
          ListTile(
            leading: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                  color: pastelBlueText.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(12)),
              child: const Icon(Icons.person_add, color: pastelBlueText),
            ),
            title: Text('Add One Child',
                style: GoogleFonts.nunito(fontWeight: FontWeight.w800)),
            subtitle: Text('Enter details manually',
                style: GoogleFonts.nunito(fontSize: 12, color: Colors.grey)),
            onTap: () async {
              Navigator.pop(context);
              await Navigator.push(
                  context, MaterialPageRoute(builder: (_) => const AddChildScreen()));
              _loadData();
            },
          ),
          const SizedBox(height: 8),
          ListTile(
            leading: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                  color: Colors.green.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(12)),
              child: const Icon(Icons.table_chart, color: Colors.green),
            ),
            title: Text('Bulk Add (School)',
                style: GoogleFonts.nunito(fontWeight: FontWeight.w800)),
            subtitle: Text('Paste from Excel — add entire class at once',
                style: GoogleFonts.nunito(fontSize: 12, color: Colors.grey)),
            onTap: () async {
              Navigator.pop(context);
              await Navigator.push(context,
                  MaterialPageRoute(builder: (_) => const BulkAddStudentsScreen()));
              _loadData();
            },
          ),
          const SizedBox(height: 8),
          ListTile(
            leading: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                  color: const Color(0xFFFFB800).withOpacity(0.12),
                  borderRadius: BorderRadius.circular(12)),
              child: const Icon(Icons.link, color: Color(0xFFFFB800)),
            ),
            title: Text('Add Existing Child',
                style: GoogleFonts.nunito(fontWeight: FontWeight.w800)),
            subtitle: Text('Child already registered on their own — add by login ID',
                style: GoogleFonts.nunito(fontSize: 12, color: Colors.grey)),
            onTap: () {
              Navigator.pop(context);
              _addExistingChildDialog();
            },
          ),
          const SizedBox(height: 12),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredProjects();
    final wide = MediaQuery.of(context).size.width >= 900;

    return Scaffold(
      backgroundColor: backgroundWhite,
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _loadData,
          color: pastelBlueText,
          child: CustomScrollView(
            slivers: [
              // Header
              SliverToBoxAdapter(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      colors: [Color(0xFF0A6CFF), Color(0xFF7DB2FF)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius:
                        BorderRadius.vertical(bottom: Radius.circular(24)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Children\'s Activity',
                                style: GoogleFonts.nunito(
                                    fontSize: 24,
                                    fontWeight: FontWeight.w900,
                                    color: Colors.white)),
                            const SizedBox(height: 4),
                            Text(
                              '${_projects.length} project${_projects.length == 1 ? '' : 's'} total',
                              style: GoogleFonts.nunito(
                                  fontSize: 14,
                                  color: Colors.white.withOpacity(0.85)),
                            ),
                          ],
                        ),
                      ),
                      _buildTopUpBell(),
                    ],
                  ),
                ),
              ),

              // ── LAPTOP / DESKTOP: two columns. Learners + batch snapshot on the
              // left, search + filter + projects on the right. ──────────────────
              if (wide && _isLoading)
                const SliverToBoxAdapter(
                  child: Center(
                      child: Padding(
                    padding: EdgeInsets.only(top: 40),
                    child: CircularProgressIndicator(color: pastelBlueText),
                  )),
                ),
              if (wide && !_isLoading)
                SliverToBoxAdapter(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1200),
                      child: Column(children: [
                        _buildLearnersSection(),
                        if (_children.isNotEmpty) _statsCard(),
                        // Filter, search and quick actions: full width on top.
                        _controlsBox(),
                        // Latest projects on the left; Goins and YouTube views stacked on the right.
                        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Expanded(flex: 6, child: _latestBox(filtered)),
                          Expanded(
                            flex: 4,
                            child: Column(children: [
                              if (_children.isNotEmpty) _goinsBox(),
                              if (_children.isNotEmpty) _viewsBox(),
                            ]),
                          ),
                        ]),
                      ]),
                    ),
                  ),
                ),

              // ── PHONE / NARROW: the original single column, plus the search box ──
              if (!wide) ...[
              // My Learners — merged in from the old separate "Learners" tab
              // (MentorChildrenTab), which used to be its own bottom-nav tab.
              // Shown as a compact horizontal strip here (rather than the old
              // full-page 2-column grid) to keep this already-busy merged
              // page from being pushed too far down by a long child list.
              if (!_isLoading)
                SliverToBoxAdapter(child: _buildLearnersSection()),

              // Batch Snapshot — replaces the old duplicate Goins lists that
              // used to live on the Profile tab (Family Goins bar chart +
              // My Learners score list). One clear summary here instead.
              if (_children.isNotEmpty) SliverToBoxAdapter(child: _statsCard()),
              if (_children.isNotEmpty) SliverToBoxAdapter(child: _goinsBox()),
              if (_children.isNotEmpty) SliverToBoxAdapter(child: _viewsBox()),

              // Filter chips
              if (_children.isNotEmpty)
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: 52,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 8),
                      children: [
                        _filterChip('All', null),
                        ..._children.map((c) => _filterChip(c.name, c.id)),
                      ],
                    ),
                  ),
                ),

              SliverToBoxAdapter(child: _buildSearchBox()),
              const SliverToBoxAdapter(child: SizedBox(height: 8)),

              // Loading
              if (_isLoading)
                const SliverToBoxAdapter(
                  child: Center(
                      child: Padding(
                    padding: EdgeInsets.only(top: 40),
                    child: CircularProgressIndicator(color: pastelBlueText),
                  )),
                )
              // Empty
              else if (filtered.isEmpty)
                SliverToBoxAdapter(
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 48),
                      child: Column(
                        children: [
                          const Text('📁',
                              style: TextStyle(fontSize: 56)),
                          const SizedBox(height: 16),
                          Text('No projects yet',
                              style: GoogleFonts.nunito(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w900)),
                          const SizedBox(height: 8),
                          Text(
                              'Projects created by your children\nwill appear here',
                              textAlign: TextAlign.center,
                              style: GoogleFonts.nunito(
                                  fontSize: 14,
                                  color: Colors.grey[700])),
                        ],
                      ),
                    ),
                  ),
                )
              // Projects list
              else
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) =>
                          _buildProjectCard(filtered[index]),
                      childCount: filtered.length,
                    ),
                  ),
                ),

              ],

              const SliverToBoxAdapter(child: SizedBox(height: 100)),
            ],
          ),
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showUploadDialog,
        backgroundColor: pastelBlueText,
        icon: const Icon(Icons.video_call, color: Colors.white),
        label: Text('Upload Video',
            style: GoogleFonts.nunito(
                color: Colors.white, fontWeight: FontWeight.w800)),
      ),
    );
  }

  Widget _buildBatchSnapshot() {
    final totalGoins = _children.fold<int>(0, (sum, c) => sum + c.score);
    final ranked = List<ChildProfile>.from(_children)
      ..sort((a, b) => b.score.compareTo(a.score));
    final top15 = ranked.take(15).toList();
    final maxScore = top15.isEmpty ? 1 : top15.first.score.clamp(1, 1 << 30);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          boxShadow: [
            BoxShadow(color: Colors.black.withOpacity(0.05), blurRadius: 8, offset: const Offset(0, 3)),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Compact stat row — was a full separate card before.
            Row(
              children: [
                Expanded(child: _snapshotStat('👥', '${_children.length}', 'Learners')),
                Expanded(child: _snapshotStat('🎬', '${_projects.length}', 'Projects')),
                Expanded(child: _snapshotStat('🪙', '$totalGoins', 'Total Goins')),
              ],
            ),
            if (top15.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Divider(height: 1),
              const SizedBox(height: 10),
              Text('Top ${top15.length} by Goins',
                  style: GoogleFonts.nunito(fontSize: 12, fontWeight: FontWeight.w800, color: Colors.grey[700])),
              const SizedBox(height: 8),
              // Compact horizontal bar chart — replaces a tall, detailed
              // list. Each row is a fixed 22px, so even 15 learners fit in
              // a small, glanceable area.
              ...top15.asMap().entries.map((entry) {
                final rank = entry.key;
                final child = entry.value;
                final barFraction = child.score <= 0 ? 0.0 : child.score / maxScore;
                final barColor = rank == 0
                    ? const Color(0xFFFFB800)
                    : rank == 1
                        ? const Color(0xFF9CA3AF)
                        : rank == 2
                            ? const Color(0xFF8F5A00)
                            : const Color(0xFF0A6CFF);
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2.5),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 74,
                        child: Text(child.name,
                            style: GoogleFonts.nunito(fontSize: 11, fontWeight: FontWeight.w700, color: Colors.black87),
                            overflow: TextOverflow.ellipsis, maxLines: 1),
                      ),
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: barFraction,
                            minHeight: 10,
                            backgroundColor: const Color(0xFFF3F4F6),
                            valueColor: AlwaysStoppedAnimation(barColor),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      SizedBox(
                        width: 34,
                        child: Text('${child.score}',
                            textAlign: TextAlign.right,
                            style: GoogleFonts.nunito(fontSize: 11, fontWeight: FontWeight.w800, color: barColor)),
                      ),
                    ],
                  ),
                );
              }),
            ],
          ],
        ),
      ),
    );
  }

  // ── School dashboard blocks (Nov 2026) ─────────────────────────────────
  Widget _dashCard({required String title, required Widget child, EdgeInsets margin = const EdgeInsets.fromLTRB(16, 12, 16, 0)}) {
    return Padding(
      padding: margin,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.05), blurRadius: 8, offset: const Offset(0, 3))],
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: GoogleFonts.nunito(fontSize: 15, fontWeight: FontWeight.w900, color: Colors.black87)),
          const SizedBox(height: 8),
          child,
        ]),
      ),
    );
  }

  Widget _statsCard() {
    final totalGoins = _children.fold<int>(0, (sum, c) => sum + c.score);
    return _dashCard(
      title: 'At a glance',
      child: Row(children: [
        Expanded(child: _snapshotStat('👥', '${_children.length}', 'Learners')),
        Expanded(child: _snapshotStat('🎬', '${_projects.length}', 'Projects')),
        Expanded(child: _snapshotStat('🪙', '$totalGoins', 'Total Goins')),
      ]),
    );
  }

  Widget _rankRow(int rank, String name, double fraction, String value, Color color) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        SizedBox(width: 24, child: Text('${rank + 1}', style: GoogleFonts.nunito(fontWeight: FontWeight.w900, color: pastelBlueText))),
        SizedBox(width: 110, child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: GoogleFonts.nunito(fontSize: 12, fontWeight: FontWeight.w700))),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: LinearProgressIndicator(
              value: fraction.clamp(0.0, 1.0), minHeight: 9,
              backgroundColor: const Color(0xFFEEF1FA), valueColor: AlwaysStoppedAnimation(color)),
          ),
        ),
        SizedBox(width: 52, child: Text(value, textAlign: TextAlign.right,
            style: GoogleFonts.nunito(fontSize: 12, fontWeight: FontWeight.w800, color: color))),
      ]),
    );
  }

  Widget _goinsBox() {
    final ranked = List<ChildProfile>.from(_children)..sort((a, b) => b.score.compareTo(a.score));
    final top = ranked.take(15).toList();
    final max = top.isEmpty ? 1 : top.first.score.clamp(1, 1 << 30);
    return _dashCard(
      title: '🪙 Top ${top.length} by Goins',
      child: SizedBox(
        height: 210,
        child: top.isEmpty
            ? Text('Add learners to see the ranking.', style: GoogleFonts.nunito(fontSize: 13, color: Colors.grey[700]))
            : ListView(children: [
                for (var i = 0; i < top.length; i++)
                  _rankRow(i, top[i].name, top[i].score / max, '${top[i].score}', const Color(0xFF12B24A)),
              ]),
      ),
    );
  }

  Widget _viewsBox() {
    final rows = <MapEntry<Project, int>>[];
    for (final p in _projects) {
      final v = _views[_ytIdOf(p.video)];
      if (v != null) rows.add(MapEntry(p, v));
    }
    rows.sort((a, b) => b.value.compareTo(a.value));
    final top = rows.take(15).toList();
    final max = top.isEmpty ? 1 : top.first.value.clamp(1, 1 << 30);
    return _dashCard(
      title: '▶ Top by YouTube views',
      child: SizedBox(
        height: 210,
        child: top.isEmpty
            ? Text('Views appear here once your children\'s videos are on YouTube.',
                style: GoogleFonts.nunito(fontSize: 13, color: Colors.grey[700]))
            : ListView(children: [
                for (var i = 0; i < top.length; i++)
                  _rankRow(i, top[i].key.title, top[i].value / max, '${top[i].value}', const Color(0xFFC79A00)),
              ]),
      ),
    );
  }

  Widget _latestBox(List<Project> filtered) {
    final list = List<Project>.from(filtered)..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return _dashCard(
      title: '🎬 Latest projects (scroll for older)',
      child: SizedBox(
        height: 560,
        child: list.isEmpty
            ? Center(child: Text(
                _search.trim().isEmpty ? 'No projects yet.\nProjects created by your children will appear here' : 'No project or learner matches "$_search"',
                textAlign: TextAlign.center, style: GoogleFonts.nunito(fontSize: 14, color: Colors.grey[700])))
            : ListView(children: list.map(_buildProjectCard).toList()),
      ),
    );
  }

  Widget _controlsBox() {
    return _dashCard(
      title: '🔎 Find and filter',
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (_children.isNotEmpty)
          SizedBox(
            height: 46,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              _filterChip('All', null),
              ..._children.map((c) => _filterChip(c.name, c.id)),
            ]),
          ),
        _buildSearchBox(),
        const SizedBox(height: 4),
        Wrap(spacing: 8, runSpacing: 8, children: [
          ActionChip(
            avatar: const Icon(Icons.video_call, size: 18),
            label: Text('Upload video', style: GoogleFonts.nunito(fontWeight: FontWeight.w800)),
            onPressed: _showUploadDialog,
          ),
          ActionChip(
            avatar: const Icon(Icons.inbox_rounded, size: 18),
            label: Text(_pendingTopUpCount > 0 ? 'Goins requests ($_pendingTopUpCount)' : 'Goins requests',
                style: GoogleFonts.nunito(fontWeight: FontWeight.w800)),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const GoinsTopUpRequestsScreen())).then((_) => _loadData()),
          ),
        ]),
      ]),
    );
  }

  Widget _snapshotStat(String emoji, String value, String label) {
    return Column(
      children: [
        Text(emoji, style: const TextStyle(fontSize: 20)),
        const SizedBox(height: 4),
        Text(value, style: GoogleFonts.nunito(fontSize: 18, fontWeight: FontWeight.w900, color: Colors.black87)),
        Text(label, style: GoogleFonts.nunito(fontSize: 11, color: Colors.grey[700])),
      ],
    );
  }

  Widget _buildTopUpBell() {
    return GestureDetector(
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const GoinsTopUpRequestsScreen()),
        ).then((_) => _loadData());
      },
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.18),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.inbox_rounded, color: Colors.white, size: 22),
          ),
          if (_pendingTopUpCount > 0)
            Positioned(
              right: -2,
              top: -2,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: const Color(0xFFFF3B30),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.white, width: 1.5),
                ),
                constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                alignment: Alignment.center,
                child: Text(
                  _pendingTopUpCount > 9 ? '9+' : '$_pendingTopUpCount',
                  style: GoogleFonts.nunito(
                      fontSize: 10, fontWeight: FontWeight.w900, color: Colors.white),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _filterChip(String label, String? childId) {
    final selected = _selectedChildId == childId;
    return GestureDetector(
      onTap: () => setState(() => _selectedChildId = childId),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        margin: const EdgeInsets.only(right: 8),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? pastelBlueText : Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
              color: selected ? pastelBlueText : Colors.grey[300]!),
        ),
        child: Text(label,
            style: GoogleFonts.nunito(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: selected ? Colors.white : Colors.grey[700])),
      ),
    );
  }

  Widget _buildProjectCard(Project project) {
    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => ProjectDetailsScreen(
              project: project,
              backgroundColor: const Color(0xFF0A6CFF),
              user: _user!,
              canReplaceStudentVideo: true,
            )),
      ),
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
                color: Colors.black.withOpacity(0.05),
                blurRadius: 8,
                offset: const Offset(0, 3)),
          ],
        ),
        child: Row(
          children: [
            // Thumbnail
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: project.thumbnail.isNotEmpty
                  ? Image.network(
                      project.thumbnail,
                      width: 64,
                      height: 64,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => _thumbPlaceholder(),
                    )
                  : _thumbPlaceholder(),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(project.title,
                      style: GoogleFonts.nunito(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: Colors.black87),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      // status not available,
                      const SizedBox(width: 8),
                      Text(project.category ?? '',
                          style: GoogleFonts.nunito(
                              fontSize: 11, color: Colors.grey[400])),
                    ],
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right, color: Colors.grey),
          ],
        ),
      ),
    );
  }

  Widget _thumbPlaceholder() {
    return Container(
      width: 64,
      height: 64,
      decoration: BoxDecoration(
        color: Colors.grey[100],
        borderRadius: BorderRadius.circular(10),
      ),
      child: const Icon(Icons.folder, color: Colors.grey, size: 28),
    );
  }

  Widget _statusChip(String status) {
    Color color;
    switch (status.toLowerCase()) {
      case 'approved':
        color = Colors.green;
        break;
      case 'pending':
        color = Colors.orange;
        break;
      case 'rejected':
        color = Colors.red;
        break;
      default:
        color = Colors.grey;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(status,
          style: GoogleFonts.nunito(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: color)),
    );
  }
}
