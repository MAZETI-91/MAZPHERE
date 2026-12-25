import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/di/mazphere_dependencies.dart';
import '../../../core/models/capture_models.dart';
import '../../../core/models/capture_profile.dart';
import '../../../core/models/panorama_models.dart';
import '../../../core/theme/mazphere_theme.dart';
import '../../../shared/widgets/mazphere_widgets.dart';
import '../../camera/presentation/camera_screen.dart';
import '../../panorama_capture/presentation/panorama_capture_screen.dart';
import '../../panorama_processing/presentation/processing_screen.dart';
import 'home_controller.dart';
import 'panorama_result_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.dependencies});

  final MazphereDependencies dependencies;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final HomeController _controller;
  CaptureEnvironmentProfile _selectedProfile =
      CaptureEnvironmentProfile.smallIndoor;

  @override
  void initState() {
    super.initState();
    _controller = HomeController(
      storageRepository: widget.dependencies.storageRepository,
    );
    _controller.loadDashboard(runRecovery: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _openGuidedCapture(CaptureMode mode) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PanoramaCaptureScreen(
          dependencies: widget.dependencies,
          initialMode: mode,
          initialProfile: _selectedProfile,
        ),
      ),
    );
    if (mounted) {
      await _controller.loadDashboard();
    }
  }

  Future<void> _openCameraScreen() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CameraScreen(dependencies: widget.dependencies),
      ),
    );
    if (mounted) {
      await _controller.loadDashboard();
    }
  }

  Future<void> _resumeSessionStitching(CaptureSession session) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ProcessingScreen(
          dependencies: widget.dependencies,
          session: session,
        ),
      ),
    );
    if (mounted) {
      await _controller.loadDashboard();
    }
  }

  Future<void> _openPanoramaResult(PanoramaMetadata metadata) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PanoramaResultScreen(
          dependencies: widget.dependencies,
          metadata: metadata,
        ),
      ),
    );
    if (mounted) {
      await _controller.loadDashboard();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            return RefreshIndicator(
              color: MazphereColors.electricCyan,
              backgroundColor: MazphereColors.surfaceNavy,
              onRefresh: () => _controller.loadDashboard(),
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  SliverToBoxAdapter(child: _buildHeader(context)),
                  SliverToBoxAdapter(child: _buildPrimaryCaptureHero(context)),
                  if (_controller.recoverableSessions.isNotEmpty)
                    SliverToBoxAdapter(
                      child: _buildRecoverableSessions(context),
                    ),
                  SliverToBoxAdapter(child: _buildGallerySectionHeader(context)),
                  if (_controller.isLoading && _controller.panoramas.isEmpty)
                    const SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.all(40),
                        child: Center(
                          child: CircularProgressIndicator(
                            color: MazphereColors.electricCyan,
                          ),
                        ),
                      ),
                    )
                  else if (_controller.panoramas.isEmpty)
                    SliverToBoxAdapter(child: _buildEmptyGallery(context))
                  else
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      sliver: SliverList.separated(
                        itemCount: _controller.panoramas.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 12),
                        itemBuilder: (context, index) => _PanoramaCard(
                          metadata: _controller.panoramas[index],
                          onTap: () =>
                              _openPanoramaResult(_controller.panoramas[index]),
                        ),
                      ),
                    ),
                  SliverToBoxAdapter(child: _buildStorageFooter(context)),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
      child: Row(
        children: [
          const MazphereBrandMark(size: 36),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  AppConstants.appName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: MazphereColors.textPrimary,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 2.2,
                  ),
                ),
                Text(
                  AppConstants.milestoneLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: 'Standalone Camera',
            onPressed: _openCameraScreen,
            style: IconButton.styleFrom(
              backgroundColor: MazphereColors.surfaceNavy,
              side: const BorderSide(color: MazphereColors.borderNavy),
            ),
            icon: const Icon(
              Icons.camera_alt_outlined,
              color: MazphereColors.electricCyan,
              size: 20,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPrimaryCaptureHero(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 20),
      child: Container(
        padding: const EdgeInsets.all(22),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color(0xFF14223F),
              Color(0xFF0D172B),
            ],
          ),
          border: Border.all(
            color: MazphereColors.electricCyan.withValues(alpha: 0.38),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const MazphereStatusBadge(
              label: '360° CAPTURE ENGINE',
              color: MazphereColors.electricCyan,
              icon: Icons.public,
            ),
            const SizedBox(height: 14),
            Text(
              'Capture a Spherical Panorama',
              style: Theme.of(context).textTheme.headlineMedium,
            ),
            const SizedBox(height: 8),
            Text(
              'Progressive dark-to-lit spherical preview, profile-adaptive angular spacing, Camera2 FOV calibration, OpenCV stitching, and validated 2:1 equirectangular export.',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: CaptureProfileCatalog.all.map((cfg) {
                final selected = cfg.profile == _selectedProfile;
                return ChoiceChip(
                  label: Text(cfg.profile.label),
                  selected: selected,
                  selectedColor:
                      MazphereColors.electricCyan.withValues(alpha: 0.2),
                  side: BorderSide(
                    color: selected
                        ? MazphereColors.electricCyan
                        : MazphereColors.borderNavy,
                  ),
                  labelStyle: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: selected
                        ? MazphereColors.electricCyan
                        : MazphereColors.textSecondary,
                  ),
                  onSelected: (_) =>
                      setState(() => _selectedProfile = cfg.profile),
                );
              }).toList(),
            ),
            const SizedBox(height: 6),
            Text(
              CaptureProfileCatalog.forProfile(_selectedProfile).subtitle,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: MazphereColors.electricCyan,
                  ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () =>
                    _openGuidedCapture(CaptureMode.horizontalRing360),
                icon: const Icon(Icons.panorama_photosphere, size: 20),
                label: const Text('Start Guided 360° Capture'),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () =>
                        _openGuidedCapture(CaptureMode.multiRowSphere),
                    icon: const Icon(
                      Icons.threesixty,
                      size: 18,
                      color: MazphereColors.electricCyan,
                    ),
                    label: const Text('Multi-Row Sphere'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _openCameraScreen,
                    icon: const Icon(
                      Icons.photo_camera_outlined,
                      size: 18,
                      color: MazphereColors.textSecondary,
                    ),
                    label: const Text('Camera Screen'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRecoverableSessions(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.restore,
                size: 16,
                color: MazphereColors.warning,
              ),
              const SizedBox(width: 6),
              Text(
                'RECOVERABLE CAPTURE SESSIONS',
                style: Theme.of(context)
                    .textTheme
                    .labelSmall
                    ?.copyWith(color: MazphereColors.warning),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ..._controller.recoverableSessions.map(
            (session) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${session.mode.shortLabel} · ${session.frames.length} raw frames',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 3),
                            Text(
                              session.lastError ??
                                  'Status: ${session.status.name}. Originals intact.',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.copyWith(fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: () => _resumeSessionStitching(session),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                        ),
                        child: const Text('Stitch'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGallerySectionHeader(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
      child: Row(
        children: [
          Text(
            'LOCAL PANORAMAS',
            style: Theme.of(context).textTheme.labelSmall,
          ),
          const Spacer(),
          Text(
            '${_controller.panoramas.length} saved',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: MazphereColors.electricCyan,
                ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyGallery(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 30),
        decoration: BoxDecoration(
          color: MazphereColors.surfaceNavy,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: MazphereColors.borderNavy),
        ),
        child: Column(
          children: [
            Icon(
              Icons.panorama_horizontal_outlined,
              size: 40,
              color: MazphereColors.textMuted.withValues(alpha: 0.7),
            ),
            const SizedBox(height: 12),
            Text(
              'No Panoramas Yet',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              'Capture a guided sequence to stitch your first 2:1 equirectangular panorama locally on device.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStorageFooter(BuildContext context) {
    final summary = _controller.storageSummary;
    if (summary == null) return const SizedBox(height: 32);

    String fmtMb(int bytes) =>
        '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 28),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: MazphereColors.deepNavy.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: MazphereColors.borderNavy),
        ),
        child: Wrap(
          spacing: 12,
          runSpacing: 4,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Text(
              'Local Storage · ${summary.sessionCount} sessions',
              style: Theme.of(context).textTheme.labelSmall,
            ),
            Text(
              'Raw ${fmtMb(summary.totalSourceBytes)} · Output ${fmtMb(summary.totalPanoramaBytes)}',
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: MazphereColors.textSecondary,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PanoramaCard extends StatelessWidget {
  const _PanoramaCard({required this.metadata, required this.onTap});

  final PanoramaMetadata metadata;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final previewPath =
        metadata.croppedPreviewPath ?? metadata.equirectangularPath;
    final previewFile = File(previewPath);
    final dateText =
        DateFormat('dd MMM yyyy · HH:mm').format(metadata.createdAt.toLocal());

    final badgeColor = switch (metadata.validation.coverageClassification) {
      CoverageClassification.completeSphere => MazphereColors.success,
      CoverageClassification.horizontal360Only => MazphereColors.electricCyan,
      CoverageClassification.partialPanorama => MazphereColors.warning,
      CoverageClassification.invalid => MazphereColors.danger,
    };

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 2.4,
              child: previewFile.existsSync()
                  ? Image.file(
                      previewFile,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => _fallbackBanner(),
                    )
                  : _fallbackBanner(),
            ),
            Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: MazphereStatusBadge(
                            label: metadata.validation.coverageClassification.label,
                            color: badgeColor,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${metadata.width}×${metadata.height}',
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    alignment: WrapAlignment.spaceBetween,
                    children: [
                      Text(
                        '${metadata.alignedFrameCount}/${metadata.sourceFrameCount} frames aligned',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text(
                        dateText,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _fallbackBanner() {
    return Container(
      color: MazphereColors.deepNavy,
      child: const Center(
        child: Icon(
          Icons.broken_image_outlined,
          color: MazphereColors.textMuted,
          size: 32,
        ),
      ),
    );
  }
}
