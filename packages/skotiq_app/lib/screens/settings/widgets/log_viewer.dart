import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart' show XTypeGroup;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import 'package:skotiq_core/settings.dart' show LogsRows;

import '../../../services/file_download_service.dart';
import '../../../services/path_picker_port.dart';
import '../../../utils/exported_file_reveal.dart';
import 'admin_only.dart';
import 'settings_widgets.dart'
    show
        SettingsControlBox,
        SettingsFormScope,
        SettingsSearchTarget,
        settingsPagePaddingOf;
import '../../../utils/snackbar_helper.dart';
import '../settings_authority.dart';

part 'log_viewer_parts/_export_seams.dart';
part 'log_viewer_parts/_actions.dart';
part 'log_viewer_parts/_controls.dart';

/// Log viewer settings page with live-tailing, filtering, and export.
class LogViewer extends ConsumerStatefulWidget {
  const LogViewer({super.key});

  @override
  ConsumerState<LogViewer> createState() => _LogViewerState();
}

class _LogViewerState extends ConsumerState<LogViewer>
    with WidgetsBindingObserver {
  LogLevel _minLevel = LogLevel.debug;
  String? _sourceFilter;
  String _searchQuery = '';
  bool _autoScroll = true;
  // 1 Hz live-tail timer. Suspended when the app is backgrounded so a
  // hidden settings tab doesn't keep polling the log buffer.
  Timer? _refreshTimer;

  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();

  List<LogEntry> _filteredLogs = [];
  List<LogEntry> _allLogs = [];
  Set<String> _availableSources = {};
  ProviderSubscription<HostLogs?>? _hostSubscription;

  /// Log reads from the host; a host change drops the ones still answering.
  late final _hostReads = ref.backendScopes(alive: () => mounted);
  int _nextRefreshRequest = 0;
  int _lastAppliedRequest = 0;
  Object? _actionToken;
  bool _isExporting = false;
  bool _isClearing = false;
  bool _isDownloadingFile = false;

  bool get _isActionBusy => _actionToken != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // The logs half, not the backend: a backend listener runs before the
    // half is rebuilt and would read the previous host's log.
    _hostSubscription = ref.listenManual<HostLogs?>(
      linkedHostLogsProvider,
      (previous, next) {
        if (identical(previous, next) || !mounted) return;
        _hostReads.cancelAll();
        _lastAppliedRequest = 0;
        _actionToken = null;
        setState(() {
          _allLogs = [];
          _filteredLogs = [];
          _availableSources = {};
          _sourceFilter = null;
          _isExporting = false;
          _isClearing = false;
          _isDownloadingFile = false;
        });
        _refreshLogs();
      },
    );
    _refreshLogs();
    _startRefreshTimer();
  }

  void _startRefreshTimer() {
    _refreshTimer?.cancel();
    // Refresh every second for live tailing
    _refreshTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _refreshLogs();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_refreshTimer == null || !_refreshTimer!.isActive) {
        _refreshLogs();
        _startRefreshTimer();
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _refreshTimer?.cancel();
      _refreshTimer = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hostSubscription?.close();
    _refreshTimer?.cancel();
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _refreshLogs() {
    // Log tail — when the active backend is a NetworkBackend we
    // pull from /api/logs/recent so a remote session shows the host's
    // logs, not the local (empty) ring buffer. The local LoggingService
    // path is preserved for FFI / disconnected backends.
    final read = _hostReads.begin();
    final request = ++_nextRefreshRequest;
    if (ref.read(linkedHostLogsProvider) case final hostLogs?) {
      // Fire-and-forget refresh; the user's filters apply once the
      // response lands. Errors silently fall back to whatever was last
      // rendered — surfaced via the SnackBars on Clear/Export so the
      // operator still gets feedback when the action they triggered
      // failed.
      hostLogs.fetchRecentServerLogs(limit: 500).then((logs) {
        if (read.isStale || request < _lastAppliedRequest) return;
        _lastAppliedRequest = request;
        setState(() {
          _allLogs = logs;
          _availableSources =
              logs.where((e) => e.source != null).map((e) => e.source!).toSet();
          _applyFilters();
        });
        if (_autoScroll && _scrollController.hasClients) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_scrollController.hasClients) {
              _scrollController
                  .jumpTo(_scrollController.position.maxScrollExtent);
            }
          });
        }
      }).catchError((Object e) {
        // Keep the previous frame on-screen. The 1-Hz refresh timer will
        // retry on the next tick.
      });
      return;
    }

    final loggingService = ref.read(loggingServiceProvider);
    final logs = loggingService.getRecentLogs();

    if (read.isStale || request < _lastAppliedRequest) return;
    _lastAppliedRequest = request;

    setState(() {
      _allLogs = logs;
      _availableSources =
          logs.where((e) => e.source != null).map((e) => e.source!).toSet();
      _applyFilters();
    });

    if (_autoScroll && _scrollController.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollController.hasClients) {
          _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
        }
      });
    }
  }

  void _applyFilters() {
    _filteredLogs = _allLogs.where((entry) {
      if (entry.level.index < _minLevel.index) return false;
      if (_sourceFilter != null && entry.source != _sourceFilter) return false;
      if (_searchQuery.isNotEmpty) {
        final query = _searchQuery.toLowerCase();
        final matchesMessage = entry.message.toLowerCase().contains(query);
        final matchesSource =
            entry.source?.toLowerCase().contains(query) ?? false;
        if (!matchesMessage && !matchesSource) return false;
      }
      return true;
    }).toList();
  }

  bool _isCurrentAction(Object token, AsyncScope<SkotiqBackend> host) =>
      host.isCurrent && identical(_actionToken, token);

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    // The narrow layout's own header already says "Logs".
    final narrow = SettingsFormScope.narrowOf(context);

    return Padding(
      padding: settingsPagePaddingOf(context),
      child: LayoutBuilder(builder: (context, constraints) {
        // A short pane cannot hold the filter and action bars above a list
        // that fills the rest, so the page scrolls as one and the list keeps
        // a fixed height of its own.
        final short = constraints.maxHeight < _scrollingPageBelow;
        Widget listSlot(Widget list) => short
            ? SizedBox(height: _shortListHeight, child: list)
            : Expanded(child: list);
        final page = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!narrow) ...[
              Text(
                LogsRows.logs.title,
                style: SkotiqTypography.sectionTitle.copyWith(
                  color: colors.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'View application logs with filtering and export',
                style: SkotiqTypography.bodySm.copyWith(
                  color: colors.textSecondary,
                ),
              ),
              const SizedBox(height: 32),
            ],
            _buildFilterBar(colors),
            const SizedBox(height: 12),
            _buildActionBar(colors),
            const SizedBox(height: 12),
            // Log count indicator
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                '${_filteredLogs.length} of ${_allLogs.length} entries',
                style: SkotiqTypography.captionSm.copyWith(
                  color: colors.textMuted,
                ),
              ),
            ),
            // Log entries list
            listSlot(
              SkotiqPanel(
                child: _filteredLogs.isEmpty
                    ? Center(
                        child: Text(
                          _allLogs.isEmpty
                              ? 'No log entries yet'
                              : 'No entries match current filters',
                          style: SkotiqTypography.bodySm.copyWith(
                            color: colors.textMuted,
                          ),
                        ),
                      )
                    : ListView.builder(
                        controller: _scrollController,
                        padding: const EdgeInsets.all(8),
                        itemCount: _filteredLogs.length,
                        itemBuilder: (context, index) {
                          return _buildLogEntry(_filteredLogs[index], colors);
                        },
                      ),
              ),
            ),
          ],
        );
        return short ? SingleChildScrollView(child: page) : page;
      }),
    );
  }

  /// Below this pane height the page scrolls as one.
  static const double _scrollingPageBelow = 480;

  /// The log list's height on a page that scrolls as one.
  static const double _shortListHeight = 320;

  Widget _buildFilterBar(SkotiqColors colors) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _LevelFilterButton(
          label: 'All',
          isSelected: _minLevel == LogLevel.debug,
          onTap: () => setState(() {
            _minLevel = LogLevel.debug;
            _applyFilters();
          }),
        ),
        _LevelFilterButton(
          label: 'Warn+',
          isSelected: _minLevel == LogLevel.warning,
          color: colors.warning,
          onTap: () => setState(() {
            _minLevel = LogLevel.warning;
            _applyFilters();
          }),
        ),
        _LevelFilterButton(
          label: 'Error+',
          isSelected: _minLevel == LogLevel.error,
          color: colors.error,
          onTap: () => setState(() {
            _minLevel = LogLevel.error;
            _applyFilters();
          }),
        ),
        if (_availableSources.isNotEmpty) _buildSourceDropdown(),
        // Search field
        SettingsControlBox(
          width: 200,
          narrowWidth: 160,
          height: 32,
          child: TextField(
            controller: _searchController,
            style: SkotiqTypography.caption.copyWith(
              color: colors.textPrimary,
            ),
            decoration: InputDecoration(
              hintText: 'Search logs...',
              hintStyle: SkotiqTypography.caption.copyWith(
                color: colors.textMuted,
              ),
              prefixIcon:
                  Icon(LucideIcons.search, size: 14, color: colors.textMuted),
              prefixIconConstraints:
                  const BoxConstraints(minWidth: 32, maxWidth: 32),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(SkotiqTokens.radiusMd),
                borderSide: BorderSide(color: colors.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(SkotiqTokens.radiusMd),
                borderSide: BorderSide(color: colors.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(SkotiqTokens.radiusMd),
                borderSide: BorderSide(color: colors.primary),
              ),
              filled: true,
              fillColor: colors.well,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              isDense: true,
            ),
            onChanged: (value) => setState(() {
              _searchQuery = value;
              _applyFilters();
            }),
          ),
        ),
      ],
    );
  }

  Widget _buildSourceDropdown() {
    final sortedSources = _availableSources.toList()..sort();

    return SkotiqDropdown.of<String?>(
      value: _sourceFilter,
      options: [null, ...sortedSources],
      labelOf: (s) => s ?? 'All sources',
      onChanged: (value) => setState(() {
        _sourceFilter = value;
        _applyFilters();
      }),
      dense: true,
    );
  }

  Widget _buildActionBar(SkotiqColors colors) {
    final isRemote = ref.watch(settingsAuthorityProvider).isLinked;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        // Auto-scroll toggle
        _ActionToggle(
          icon: LucideIcons.arrowDownToLine,
          label: 'Auto-scroll',
          isActive: _autoScroll,
          onTap: () => setState(() => _autoScroll = !_autoScroll),
        ),
        SkotiqButton(
          label: 'Copy all',
          icon: LucideIcons.copy,
          variant: ButtonVariant.secondary,
          size: ButtonSize.small,
          onPressed: _filteredLogs.isEmpty ? null : _copyAllToClipboard,
        ),
        // Export asks which entries to write.
        SettingsSearchTarget(
          title: 'Export',
          standsInFor: const [LogsRows.entriesScreen, LogsRows.fullHistory],
          child: SkotiqButton(
            label: _isExporting ? 'Exporting...' : 'Export',
            icon: LucideIcons.download,
            variant: ButtonVariant.secondary,
            size: ButtonSize.small,
            isLoading: _isExporting,
            onPressed: _isActionBusy ? null : _exportLogs,
          ),
        ),
        // Full-file download only exists for a remote host — locally the
        // files are already on this machine and Export covers the need.
        if (isRemote)
          SkotiqButton(
            label: _isDownloadingFile ? 'Downloading...' : 'Download file',
            icon: LucideIcons.fileDown,
            variant: ButtonVariant.secondary,
            size: ButtonSize.small,
            isLoading: _isDownloadingFile,
            onPressed: _isActionBusy ? null : _downloadLogFile,
          ),
        AdminOnlyControl(
          text: 'Clear the logs on the imaging computer, or link with admin '
              'access.',
          child: SkotiqButton(
            label: _isClearing ? 'Clearing...' : 'Clear',
            icon: LucideIcons.trash2,
            variant: ButtonVariant.destructive,
            size: ButtonSize.small,
            isLoading: _isClearing,
            onPressed: _isActionBusy ? null : _confirmClearLogs,
          ),
        ),
      ],
    );
  }

  Widget _buildLogEntry(LogEntry entry, SkotiqColors colors) {
    final levelColor = _levelColor(entry.level);
    final levelLabel = _levelLabel(entry.level);
    final timeStr = ClockFormat.hmsMillis(entry.timestamp);

    final meta = <Widget>[
      Text(
        timeStr,
        style: SkotiqTypography.readoutXs.copyWith(color: colors.textMuted),
      ),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
        decoration: SkotiqDecorations.chip(colors, tone: levelColor),
        child: Text(
          levelLabel,
          style: SkotiqTypography.monoCaption.copyWith(
            fontWeight: FontWeight.w700,
            color: levelColor,
          ),
        ),
      ),
      if (entry.source != null)
        Text(
          '[${entry.source}]',
          style: SkotiqTypography.readoutXs.copyWith(
            color: colors.primary.withValues(alpha: 0.8),
            fontWeight: FontWeight.w600,
          ),
        ),
    ];
    final message = Text(
      entry.message,
      style: SkotiqTypography.readoutXs.copyWith(
        color: entry.level.index >= LogLevel.error.index
            ? levelColor
            : colors.textPrimary,
      ),
    );

    // A narrow pane puts time, level and source on their own line, which
    // wraps, and gives the message the full width below it.
    if (SettingsFormScope.narrowOf(context)) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: SkotiqTokens.spaceXs),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: SkotiqTokens.spaceSm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: meta,
            ),
            message,
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final item in meta) ...[item, const SizedBox(width: 8)],
          Expanded(child: message),
        ],
      ),
    );
  }
}
