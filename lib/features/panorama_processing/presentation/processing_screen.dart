import 'package:flutter/material.dart';

import '../../../core/di/mazphere_dependencies.dart';
import '../../../core/models/capture_models.dart';
import '../../../core/theme/mazphere_theme.dart';
import '../../../shared/widgets/mazphere_widgets.dart';
import '../../gallery/presentation/panorama_result_screen.dart';
import '../domain/stitching_models.dart';
import 'processing_controller.dart';

/// Displays real-time progress across the 9-stage stitching & equirectangular pipeline.
class ProcessingScreen extends StatefulWidget {
  const ProcessingScreen({
    super.key,
    required this.dependencies,
    required this.session,
  });

  final MazphereDependencies dependencies;
  final CaptureSession session;

  @override
  State<ProcessingScreen> createState() => _ProcessingScreenState();
}

class _ProcessingScreenState extends State<ProcessingScreen> {
  late final ProcessingController _controller;

  static const _pipelineStages = <StitchingStage>[
    StitchingStage.loading,
    StitchingStage.featureDetection,
    StitchingStage.featureMatching,
    StitchingStage.alignment,
    StitchingStage.warpingAndBlending,
    StitchingStage.exporting,
    StitchingStage.validatingOutput,
  ];

  @override
  void initState() {
    super.initState();
    _controller = ProcessingController(
      coordinator: widget.dependencies.stitchingCoordinator,
      session: widget.session,
    );
    _runPipeline();
  }

  Future<void> _runPipeline() async {
    final result = await _controller.startProcessing();
    if (!mounted) return;
    if (result.hasOutput && result.metadata != null) {
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => PanoramaResultScreen(
            dependencies: widget.dependencies,
            metadata: result.metadata!,
          ),
        ),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('PROCESSING PANORAMA'),
        automaticallyImplyLeading: false,
      ),
      body: SafeArea(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final result = _controller.result;
            if (result != null && !result.hasOutput) {
              return _buildFailureView(context, result);
            }
            return _buildActiveProgressView(context);
          },
        ),
      ),
    );
  }

  Widget _buildActiveProgressView(BuildContext context) {
    final p = _controller.progress;
    final pct = (p.progress * 100).round().clamp(0, 100);
    final activeIdx = _pipelineStages.indexOf(p.stage);

    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          const SizedBox(height: 12),
          SizedBox(
            width: 136,
            height: 136,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox(
                  width: 136,
                  height: 136,
                  child: CircularProgressIndicator(
                    value: p.progress > 0.02 ? p.progress : null,
                    strokeWidth: 6,
                    color: MazphereColors.electricCyan,
                    backgroundColor: MazphereColors.elevatedNavy,
                  ),
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '$pct%',
                      style: const TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w800,
                        color: MazphereColors.textPrimary,
                      ),
                    ),
                    Text(
                      '${widget.session.frames.length} frames',
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          Text(
            p.stage.label,
            style: Theme.of(context).textTheme.titleLarge,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 6),
          Text(
            p.message,
            style: Theme.of(context).textTheme.bodyMedium,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 28),
          Expanded(
            child: ListView.separated(
              itemCount: _pipelineStages.length,
              separatorBuilder: (_, __) => const SizedBox(height: 10),
              itemBuilder: (context, idx) {
                final stage = _pipelineStages[idx];
                final isDone = activeIdx > idx || p.stage == StitchingStage.completed;
                final isCurrent = activeIdx == idx;

                return Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: isCurrent
                        ? MazphereColors.electricCyan.withValues(alpha: 0.1)
                        : MazphereColors.surfaceNavy,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isCurrent
                          ? MazphereColors.electricCyan
                          : MazphereColors.borderNavy,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        isDone
                            ? Icons.check_circle
                            : isCurrent
                                ? Icons.radio_button_checked
                                : Icons.circle_outlined,
                        size: 18,
                        color: isDone
                            ? MazphereColors.success
                            : isCurrent
                                ? MazphereColors.electricCyan
                                : MazphereColors.textMuted,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          stage.label,
                          style: TextStyle(
                            color: isCurrent || isDone
                                ? MazphereColors.textPrimary
                                : MazphereColors.textMuted,
                            fontWeight:
                                isCurrent ? FontWeight.w600 : FontWeight.w400,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Original photographs in this session are kept read-only and unmodified.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.labelSmall,
          ),
        ],
      ),
    );
  }

  Widget _buildFailureView(BuildContext context, StitchingJobResult result) {
    final failure = result.failure;
    final diagText = failure == null || failure.diagnostics.isEmpty
        ? failure?.technicalDetails
        : failure.diagnostics.entries
            .map((e) => '${e.key}: ${e.value}')
            .join('\n');

    return MazphereErrorState(
      icon: Icons.error_outline,
      title: 'Stitching Failed (${failure?.stage ?? 'alignment'})',
      message:
          '${failure?.message ?? 'Frames could not be aligned reliably.'}\n\n'
          'No misleading panorama was generated. All ${widget.session.frames.length} original photographs remain safely preserved.',
      technicalDetails: diagText,
      primaryLabel: 'Retry Stitching',
      onPrimaryAction: _runPipeline,
      secondaryLabel: 'Return to Home',
      onSecondaryAction: () => Navigator.of(context).pop(),
    );
  }
}
