import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../core/di/mazphere_dependencies.dart';
import '../../../core/models/capture_models.dart';
import '../../../core/models/panorama_models.dart';
import '../../../core/theme/mazphere_theme.dart';
import '../../../shared/widgets/mazphere_widgets.dart';

/// Displays the stitched panorama, interactive zoom/pan inspection,
/// honest 2:1 equirectangular validation telemetry, and original source frames.
class PanoramaResultScreen extends StatefulWidget {
  const PanoramaResultScreen({
    super.key,
    required this.dependencies,
    required this.metadata,
  });

  final MazphereDependencies dependencies;
  final PanoramaMetadata metadata;

  @override
  State<PanoramaResultScreen> createState() => _PanoramaResultScreenState();
}

class _PanoramaResultScreenState extends State<PanoramaResultScreen> {
  bool _showCroppedPreview = false;
  CaptureSession? _sourceSession;

  bool get _hasCroppedPreview =>
      widget.metadata.croppedPreviewPath != null &&
      File(widget.metadata.croppedPreviewPath!).existsSync();

  @override
  void initState() {
    super.initState();
    _loadSourceSession();
  }

  Future<void> _loadSourceSession() async {
    final session = await widget.dependencies.storageRepository
        .getSession(widget.metadata.sessionId);
    if (mounted) {
      setState(() => _sourceSession = session);
    }
  }

  Future<void> _confirmDeletePanorama() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: MazphereColors.surfaceNavy,
        title: const Text('Delete Panorama?'),
        content: const Text(
          'This removes the exported panorama image only. Original source photographs remain intact inside the capture session.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: MazphereColors.danger,
              foregroundColor: Colors.white,
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await widget.dependencies.storageRepository
          .deletePanorama(widget.metadata.id);
      if (mounted) Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final meta = widget.metadata;
    final val = meta.validation;
    final activePath = (_showCroppedPreview && _hasCroppedPreview)
        ? meta.croppedPreviewPath!
        : meta.equirectangularPath;
    final activeFile = File(activePath);

    final statusColor = switch (meta.status) {
      StitchingStatus.success => MazphereColors.success,
      StitchingStatus.partial => MazphereColors.warning,
      StitchingStatus.failed => MazphereColors.danger,
    };

    final coverageColor = switch (val.coverageClassification) {
      CoverageClassification.completeSphere => MazphereColors.success,
      CoverageClassification.horizontal360Only => MazphereColors.electricCyan,
      CoverageClassification.partialPanorama => MazphereColors.warning,
      CoverageClassification.invalid => MazphereColors.danger,
    };

    return Scaffold(
      appBar: AppBar(
        title: const Text('PANORAMA RESULT'),
        actions: [
          IconButton(
            tooltip: 'Delete Panorama Output',
            onPressed: _confirmDeletePanorama,
            icon: const Icon(
              Icons.delete_outline,
              color: MazphereColors.textSecondary,
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
          children: [
            // Interactive Panorama Preview
            Container(
              decoration: BoxDecoration(
                color: MazphereColors.deepNavy,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: MazphereColors.borderNavy),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  AspectRatio(
                    aspectRatio: 2.0,
                    child: activeFile.existsSync()
                        ? InteractiveViewer(
                            minScale: 1.0,
                            maxScale: 5.0,
                            child: Image.file(
                              activeFile,
                              fit: BoxFit.contain,
                            ),
                          )
                        : const Center(
                            child: Text('Panorama output file not found.'),
                          ),
                  ),
                  if (_hasCroppedPreview)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          ChoiceChip(
                            label: const Text('2:1 Equirectangular'),
                            selected: !_showCroppedPreview,
                            onSelected: (_) =>
                                setState(() => _showCroppedPreview = false),
                          ),
                          ChoiceChip(
                            label: const Text('Cropped Band'),
                            selected: _showCroppedPreview,
                            onSelected: (_) =>
                                setState(() => _showCroppedPreview = true),
                          ),
                          const Text(
                            'Pinch to zoom',
                            style: TextStyle(
                              fontSize: 11,
                              color: MazphereColors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // Honest Status & Coverage Badges
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                MazphereStatusBadge(
                  label: meta.status.label.toUpperCase(),
                  color: statusColor,
                  icon: meta.status == StitchingStatus.success
                      ? Icons.check_circle_outline
                      : Icons.warning_amber_rounded,
                ),
                MazphereStatusBadge(
                  label: val.coverageClassification.label,
                  color: coverageColor,
                  icon: Icons.public,
                ),
                MazphereStatusBadge(
                  label: val.matchesTwoToOneRatio
                      ? '2:1 Ratio Valid'
                      : 'Non-2:1 Ratio',
                  color: val.matchesTwoToOneRatio
                      ? MazphereColors.electricCyan
                      : MazphereColors.danger,
                ),
              ],
            ),

            const SizedBox(height: 16),

            // Equirectangular Validation Metrics Grid
            Text(
              'EQUIRECTANGULAR VALIDATION',
              style: Theme.of(context).textTheme.labelSmall,
            ),
            const SizedBox(height: 10),
            GridView.count(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: 2,
              childAspectRatio: 1.65,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              children: [
                MazphereMetricTile(
                  label: 'Dimensions',
                  value:
                      '${val.width}×${val.height} (${val.aspectRatio.toStringAsFixed(2)}:1)',
                ),
                MazphereMetricTile(
                  label: 'Aligned Frames',
                  value: '${meta.alignedFrameCount} / ${meta.sourceFrameCount}',
                  valueColor: meta.alignedFrameCount == meta.sourceFrameCount
                      ? MazphereColors.success
                      : MazphereColors.warning,
                ),
                MazphereMetricTile(
                  label: 'Horizontal Span',
                  value: '${val.horizontalCoverageDeg.toStringAsFixed(1)}° / 360°',
                ),
                MazphereMetricTile(
                  label: 'Vertical Span',
                  value: '${val.verticalCoverageDeg.toStringAsFixed(1)}° / 180°',
                ),
                MazphereMetricTile(
                  label: 'Blank / Uncovered',
                  value: '${(val.missingAreaRatio * 100).toStringAsFixed(1)}%',
                  valueColor: val.missingAreaRatio <= 0.05
                      ? MazphereColors.success
                      : MazphereColors.warning,
                ),
                MazphereMetricTile(
                  label: 'Wraparound Seam',
                  value: !val.wraparoundChecked
                      ? 'Not wrapped'
                      : val.wraparoundContinuityPassed
                          ? 'Pass (Δ${val.wraparoundMeanEdgeDiff.toStringAsFixed(1)})'
                          : 'Seam gap (Δ${val.wraparoundMeanEdgeDiff.toStringAsFixed(1)})',
                  valueColor: val.wraparoundContinuityPassed
                      ? MazphereColors.success
                      : MazphereColors.warning,
                ),
              ],
            ),

            const SizedBox(height: 16),

            // Validation Notes (Explicit documentation of missing caps / partial seams)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'VALIDATION NOTES',
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                    const SizedBox(height: 8),
                    ...val.notes.map(
                      (note) => Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Padding(
                              padding: EdgeInsets.only(top: 5),
                              child: Icon(
                                Icons.circle,
                                size: 6,
                                color: MazphereColors.electricCyan,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                note,
                                style: Theme.of(context)
                                    .textTheme
                                    .bodyMedium
                                    ?.copyWith(fontSize: 13),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (meta.failedFrameIndices.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          'Unmatched source frame indices: ${meta.failedFrameIndices.join(', ')}',
                          style: const TextStyle(
                            color: MazphereColors.warning,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 16),

            // Per-Pair Overlap Diagnostics Card (Milestone 1.1 Task C)
            if (meta.pairDiagnostics.isNotEmpty) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            'PAIRWISE OVERLAP DIAGNOSTICS',
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                          const Spacer(),
                          Text(
                            '${meta.pairDiagnostics.where((d) => d.aligned).length}/${meta.pairDiagnostics.length} aligned · '
                            '${meta.connectedComponentCount} graph comp.',
                            style: const TextStyle(
                              fontSize: 11,
                              color: MazphereColors.electricCyan,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ...meta.pairDiagnostics.take(12).map((d) {
                        final catColor = d.aligned
                            ? (d.category ==
                                    OverlapDiagnosticCategory
                                        .incorrectOrientationEstimate
                                ? MazphereColors.warning
                                : MazphereColors.success)
                            : MazphereColors.danger;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: MazphereColors.deepNavy.withValues(alpha: 0.6),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: catColor.withValues(alpha: 0.35),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Text(
                                      'Frame #${d.frameIndexA + 1} ↔ #${d.frameIndexB + 1}',
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: MazphereColors.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Align(
                                        alignment: Alignment.centerRight,
                                        child: MazphereStatusBadge(
                                          label: d.category.label,
                                          color: catColor,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Feat ${d.featuresA}/${d.featuresB} · '
                                  'Match ${d.descriptorMatches} · '
                                  'Inliers ${d.ransacInliers} (${(d.inlierRatio * 100).round()}%) · '
                                  'Conf ${(d.estimatedOverlapConfidence * 100).round()}%',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: MazphereColors.textSecondary,
                                  ),
                                ),
                                if (d.note.isNotEmpty) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    d.note,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      color: MazphereColors.textMuted,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        );
                      }),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
            ],

            // Processing & Storage Metadata
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'PIPELINE DIAGNOSTICS & LOCAL FILE',
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                    const SizedBox(height: 8),
                    _infoRow('Engine', meta.engineUsed),
                    _infoRow('Capture Mode', meta.captureMode.label),
                    _infoRow(
                      'Focal Length Est.',
                      '${meta.estimatedFocalLengthPx.toStringAsFixed(1)} px',
                    ),
                    _infoRow(
                      'Processing Time',
                      '${(meta.processingDurationMs / 1000).toStringAsFixed(2)} s',
                    ),
                    _infoRow(
                      'File Size',
                      '${(meta.fileSizeBytes / 1024).toStringAsFixed(1)} KB',
                    ),
                    _infoRow(
                      'Saved At',
                      DateFormat('yyyy-MM-dd HH:mm:ss')
                          .format(meta.createdAt.toLocal()),
                    ),
                  ],
                ),
              ),
            ),

            // Preserved Original Source Frames Strip
            if (_sourceSession != null && _sourceSession!.frames.isNotEmpty) ...[
              const SizedBox(height: 18),
              Text(
                'PRESERVED ORIGINAL SOURCE FRAMES (${_sourceSession!.frames.length})',
                style: Theme.of(context).textTheme.labelSmall,
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 76,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _sourceSession!.frames.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, idx) {
                    final f = _sourceSession!.frames[idx];
                    final file = File(f.filePath);
                    return ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: SizedBox(
                        width: 68,
                        height: 76,
                        child: file.existsSync()
                            ? Image.file(file, fit: BoxFit.cover)
                            : Container(
                                color: MazphereColors.elevatedNavy,
                                child: const Icon(Icons.image_not_supported),
                              ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Text(
            label,
            style: const TextStyle(
              color: MazphereColors.textMuted,
              fontSize: 12,
            ),
          ),
          const Spacer(),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: MazphereColors.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
