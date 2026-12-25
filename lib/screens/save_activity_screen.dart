import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../models/activity.dart';
import '../models/activity_type.dart';
import '../models/gear.dart';
import '../services/database_service.dart';
import '../services/health_service.dart';
import '../utils/activity_ui.dart';
import '../utils/format.dart';
import '../widgets/stat_row.dart';

/// Post-activity save screen: title, notes, perceived exertion, gear.
///
/// With [isEditing], the same form edits an already-saved activity: fields
/// are prefilled, there's no discard, and the screen pops `true` on save.
class SaveActivityScreen extends StatefulWidget {
  const SaveActivityScreen({
    super.key,
    required this.activity,
    this.isEditing = false,
  });

  final Activity activity;
  final bool isEditing;

  @override
  State<SaveActivityScreen> createState() => _SaveActivityScreenState();
}

class _SaveActivityScreenState extends State<SaveActivityScreen> {
  late final TextEditingController _title;
  late final TextEditingController _description;
  late ActivityType _type;
  int _exertion = 5;
  bool _exertionSet = false;
  late final Set<String> _gearIds;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final activity = widget.activity;
    _type = activity.type;
    _gearIds = {...activity.gearIds};
    if (widget.isEditing) {
      _title = TextEditingController(text: activity.title);
      _description = TextEditingController(text: activity.description);
      _exertionSet = activity.perceivedExertion != null;
      _exertion = activity.perceivedExertion ?? 5;
    } else {
      _title = TextEditingController(text: _defaultTitle(_type));
      _description = TextEditingController();
    }
  }

  String _defaultTitle(ActivityType type) {
    final hour = widget.activity.startTime.toLocal().hour;
    final part = switch (hour) {
      >= 5 && < 12 => 'Morning',
      >= 12 && < 17 => 'Afternoon',
      >= 17 && < 21 => 'Evening',
      _ => 'Night',
    };
    return '$part ${type.label}';
  }

  void _setType(ActivityType type) {
    setState(() {
      // Keep an untouched auto-title in sync; never clobber a custom one.
      if (_title.text.trim() == _defaultTitle(_type)) {
        _title.text = _defaultTitle(type);
      }
      _type = type;
    });
  }

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    super.dispose();
  }

  /// Active gear for the chosen type, plus whatever is already selected —
  /// an edited activity may reference gear that's since been retired.
  List<Gear> get _availableGear => DatabaseService.instance.allGear
      .where((g) =>
          _gearIds.contains(g.id) || (!g.retired && g.appliesTo(_type)))
      .toList();

  Future<void> _addGear() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('New gear'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'e.g. Pegasus 41'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    // Offered for every activity type: a backpack added on a walk is just as
    // likely to come along on a run. Settings > Manage gear can narrow it.
    final gear = Gear(
      id: const Uuid().v4(),
      name: name,
      createdAt: DateTime.now().toUtc(),
    );
    await DatabaseService.instance.saveGear(gear);
    if (!mounted) return;
    setState(() => _gearIds.add(gear.id));
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final activity = widget.activity;
    activity.type = _type;
    activity.title =
        _title.text.trim().isEmpty ? _defaultTitle(_type) : _title.text.trim();
    activity.description =
        _description.text.trim().isEmpty ? null : _description.text.trim();
    activity.perceivedExertion = _exertionSet ? _exertion : null;
    activity.gearIds = _gearIds.toList();

    final db = DatabaseService.instance;
    try {
      await db.saveActivity(activity);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Could not save: $e')));
      return;
    }

    // Health Connect is write-only from here and already holds the original
    // session; re-syncing an edit would create a duplicate.
    if (widget.isEditing) {
      if (mounted) Navigator.of(context).pop(true);
      return;
    }

    await db.clearDraft();

    var healthOk = true;
    if (db.healthSyncEnabled) {
      healthOk = await HealthService.instance.syncActivity(activity);
    }

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          healthOk
              ? 'Activity saved'
              : 'Saved locally — Health Connect sync failed',
        ),
      ),
    );
    Navigator.of(context).pop();
  }

  Future<void> _discard() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard activity?'),
        content: const Text('The recording will be permanently lost.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep'),
          ),
          FilledButton(
            style: destructiveButtonStyle,
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    await DatabaseService.instance.clearDraft();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final activity = widget.activity;
    final gear = _availableGear;

    // Going back from a new recording would throw it away, so it asks first.
    return PopScope(
      canPop: widget.isEditing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_saving) _discard();
      },
      child: _buildForm(context, activity, gear),
    );
  }

  Widget _buildForm(BuildContext context, Activity activity, List<Gear> gear) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isEditing ? 'Edit activity' : 'Save activity'),
        automaticallyImplyLeading: widget.isEditing,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: StatRow(
                leading: Icon(_type.icon, color: _type.color, size: 32),
                stats: [
                  (
                    label: 'Distance',
                    value: Fmt.distance(activity.distanceMeters),
                  ),
                  (
                    label: 'Time',
                    value: Fmt.duration(activity.movingTimeSeconds),
                  ),
                  (
                    label: _type.usesPace ? 'Pace' : 'Speed',
                    value: _type.usesPace
                        ? Fmt.pace(activity.avgPaceSecondsPerKm)
                        : Fmt.speed(activity.avgSpeedMps),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            children: [
              for (final type in ActivityType.values)
                ChoiceChip(
                  avatar: Icon(
                    type.icon,
                    color: _type == type ? Colors.white : type.color,
                  ),
                  label: Text(type.label),
                  selected: _type == type,
                  selectedColor: type.color,
                  onSelected: (_) => _setType(type),
                ),
            ],
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _title,
            decoration: const InputDecoration(
              labelText: 'Title',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _description,
            maxLines: 3,
            decoration: const InputDecoration(
              labelText: 'Description / notes',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 24),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Perceived exertion: ${_exertionSet ? _exertion : 'not set'}',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              if (_exertionSet)
                TextButton(
                  onPressed: () => setState(() => _exertionSet = false),
                  child: const Text('Clear'),
                ),
            ],
          ),
          Slider(
            value: _exertion.toDouble(),
            min: 1,
            max: 10,
            divisions: 9,
            label: '$_exertion',
            onChanged: (v) => setState(() {
              _exertion = v.round();
              _exertionSet = true;
            }),
          ),
          const SizedBox(height: 16),
          Text(
            'Gear (pick everything you used)',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              for (final g in gear)
                FilterChip(
                  label: Text(g.name),
                  selected: _gearIds.contains(g.id),
                  onSelected: (on) => setState(() {
                    on ? _gearIds.add(g.id) : _gearIds.remove(g.id);
                  }),
                ),
              ActionChip(
                avatar: const Icon(Icons.add, size: 18),
                label: const Text('Add gear'),
                onPressed: _addGear,
              ),
            ],
          ),
          const SizedBox(height: 32),
          FilledButton.icon(
            icon: const Icon(Icons.save),
            label: Text(widget.isEditing ? 'Save changes' : 'Save'),
            onPressed: _saving ? null : _save,
          ),
          if (!widget.isEditing) ...[
            const SizedBox(height: 8),
            TextButton(
              onPressed: _saving ? null : _discard,
              child: const Text('Discard'),
            ),
          ],
        ],
      ),
    );
  }
}
