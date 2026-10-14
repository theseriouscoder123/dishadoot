import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../ble/guide_link.dart';
import '../ble/protocol.dart';
import '../theme.dart';
import '../trails/trail_library.dart';
import '../trek/log_cache.dart';
import '../trek/trek_summary.dart';
import '../widgets/brand.dart';
import '../widgets/trek_controls.dart';
import 'summary_screen.dart';

/// What is on the Guide's SD card: one file per trek, plus one for any SOS
/// raised between treks. This is the evidence trail -- where everyone was,
/// when, and when an alert fired -- and the place to clear the card.
class LogScreen extends StatefulWidget {
  const LogScreen({super.key});

  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  GuideLink get _link => GuideLink.instance;

  @override
  void initState() {
    super.initState();
    // List the card the first time the tab is opened on a connection.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_link.connected && _link.sdReady && _link.logFiles == null) {
        _link.refreshLogs();
      }
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: GuideLink.instance,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final link = _link;
    final files = link.logFiles;
    final treks = files?.where((f) => !f.isOutsideTreks).toList() ?? const [];
    final outside = files?.where((f) => f.isOutsideTreks).toList() ?? const [];

    return CustomScrollView(
      slivers: [
        SliverAppBar(
          floating: true,
          leading: const BrandLeading(),
          leadingWidth: BrandLeading.width,
          title: const Text('Log'),
          actions: [
            IconButton(
              tooltip: 'Refresh',
              onPressed: link.sdReady && !link.listingLogs
                  ? link.refreshLogs
                  : null,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
          sliver: SliverList.list(
            children: [
              _CardPanel(files: files),
              const SizedBox(height: 16),
              if (!link.sdReady)
                const _Note(
                  'No SD card on the Guide. Nothing is being recorded, so '
                  'there is nothing to list.',
                )
              else if (files == null)
                const _Note('Listing the card...')
              else if (files.isEmpty)
                const _Note(
                  'The card is empty. Each trek gets its own file from the '
                  'moment you press Start trek.',
                )
              else ...[
                for (final f in treks) _LogTile(file: f),
                if (outside.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  for (final f in outside) _LogTile(file: f),
                ],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Card usage and the clear-everything button.
class _CardPanel extends StatelessWidget {
  const _CardPanel({required this.files});

  final List<LogFileInfo>? files;

  @override
  Widget build(BuildContext context) {
    final link = GuideLink.instance;
    final used = link.sdUsedKb, total = link.sdTotalKb;
    final count = files?.where((f) => !f.isOutsideTreks).length;
    final locked = link.trekRunning;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.sd_card_outlined, color: TrekColors.textDim),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    !link.sdReady
                        ? 'No card in the Guide'
                        : count == null
                        ? 'Guide\'s SD card'
                        : '$count ${count == 1 ? 'trek' : 'treks'} on the card',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (link.listingLogs)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            if (used != null && total != null && total > 0) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(
                value: (used / total).clamp(0.0, 1.0),
                minHeight: 4,
                color: TrekColors.trail,
                backgroundColor: TrekColors.surfaceHigh,
                borderRadius: BorderRadius.circular(2),
              ),
              const SizedBox(height: 6),
              Text(
                '${formatBytes(used * 1024)} used of ${formatBytes(total * 1024)}',
                style: monoDigits.copyWith(
                  fontSize: 12,
                  color: TrekColors.textDim,
                ),
              ),
            ],
            const SizedBox(height: 12),
            if (locked) const TrekLockedNote(what: 'Clearing the card is'),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: TrekColors.sos,
                side: BorderSide(color: TrekColors.sos.withValues(alpha: 0.5)),
              ),
              onPressed: locked || !link.sdReady || (files?.isEmpty ?? true)
                  ? null
                  : () => _confirmClear(context),
              icon: const Icon(Icons.delete_sweep_outlined),
              label: const Text('Clear the card'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmClear(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: TrekColors.surfaceHigh,
        title: const Text('Clear the SD card?'),
        content: const Text(
          'Every trek log on the Guide is deleted. Summaries already opened on '
          'this phone are deleted too. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep them'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: TrekColors.sos),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (ok == true) await GuideLink.instance.deleteLog(GuideBle.allLogs);
  }
}

class _LogTile extends StatelessWidget {
  const _LogTile({required this.file});

  final LogFileInfo file;

  String get _title {
    if (file.isOutsideTreks) return 'Alerts outside treks';
    final name = file.trailName.isNotEmpty
        ? file.trailName
        : TrailLibrary.instance.byId(file.trailId)?.name;
    return name == null ? 'Trek ${file.trekNo}' : 'Trek ${file.trekNo} · $name';
  }

  @override
  Widget build(BuildContext context) {
    final when = file.startedAt;
    final sub = [
      if (file.isOutsideTreks)
        'SOS raised while no trek was running'
      else
        when == null ? 'time not recorded' : formatWhen(when),
      formatBytes(file.sizeBytes),
    ].join('  ·  ');

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
        leading: Icon(
          file.isOutsideTreks ? Icons.sos_outlined : Icons.hiking,
          color: file.inProgress ? TrekColors.guide : TrekColors.textDim,
        ),
        title: Text(
          _title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          file.inProgress ? 'In progress  ·  $sub' : sub,
          style: TextStyle(
            fontSize: 12.5,
            color: file.inProgress ? TrekColors.guide : TrekColors.textDim,
          ),
        ),
        onTap: file.isOutsideTreks
            ? () => _share(context)
            : () => openTrekSummary(context, trekNo: file.trekNo),
        trailing: PopupMenuButton<String>(
          onSelected: (v) => switch (v) {
            'summary' => openTrekSummary(context, trekNo: file.trekNo),
            'share' => _share(context),
            'delete' => _delete(context),
            _ => null,
          },
          itemBuilder: (_) => [
            if (!file.isOutsideTreks)
              const PopupMenuItem(value: 'summary', child: Text('Summary')),
            const PopupMenuItem(value: 'share', child: Text('Share CSV')),
            PopupMenuItem(
              value: 'delete',
              enabled: !file.inProgress && !GuideLink.instance.trekRunning,
              child: const Text('Delete'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _share(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final path = await withTrekLog<String>(
      context,
      file.trekNo,
      workLabel: 'Preparing the file...',
      work: (csv) async {
        final dir = await getTemporaryDirectory();
        final f = File(
          '${dir.path}/${file.isOutsideTreks ? 'alerts' : 'trek-${file.trekNo}'}.csv',
        );
        await f.writeAsString(csv);
        return f.path;
      },
    );
    if (path == null) return;
    try {
      await SharePlus.instance.share(
        ShareParams(files: [XFile(path)], subject: _title),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Share failed: $e')));
    }
  }

  Future<void> _delete(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: TrekColors.surfaceHigh,
        title: Text('Delete ${_title.split(' · ').first}?'),
        content: const Text('Its log is removed from the Guide\'s card.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: TrekColors.sos),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) await GuideLink.instance.deleteLog(file.trekNo);
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontSize: 12.5,
          color: TrekColors.stale,
          height: 1.5,
        ),
      ),
    );
  }
}
