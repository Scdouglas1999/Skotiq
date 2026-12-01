part of '../notification_routing_settings.dart';

class _WebhookTransportSection extends ConsumerStatefulWidget {
  const _WebhookTransportSection();

  @override
  ConsumerState<_WebhookTransportSection> createState() =>
      _WebhookTransportSectionState();
}

class _WebhookTransportSectionState
    extends ConsumerState<_WebhookTransportSection> {
  final _url = TextEditingController();
  final _body = TextEditingController();
  final _headers = TextEditingController();
  bool _initialized = false;
  bool _clearUrl = false;
  bool _clearHeaders = false;

  @override
  void dispose() {
    _url.dispose();
    _body.dispose();
    _headers.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cfgAsync = ref.watch(webhookTransportConfigProvider);
    return cfgAsync.when(
      skipLoadingOnReload: true,
      loading: () => const SizedBox.shrink(),
      error: (e, _) {
        _initialized = false;
        return _transportErrorSection(
          title: NotificationsRows.genericWebhook.title,
          error: e,
          onRetry: () => ref.invalidate(webhookTransportConfigProvider),
        );
      },
      data: (cfg) {
        // A linked client never reads the address or the headers, which can
        // carry a token: each is a secret it can replace or clear.
        final hidden = ref.watch(settingsAuthorityProvider).isClient;
        if (!_initialized) {
          _url.text = hidden ? '' : cfg.url;
          _body.text = cfg.bodyTemplate ?? '';
          _headers.text = hidden
              ? ''
              : cfg.headers.entries
                  .map((e) => '${e.key}: ${e.value}')
                  .join('\n');
          _clearUrl = false;
          _clearHeaders = false;
          _initialized = true;
        }
        Future<_PrepResult> saveConfig() async {
          final keepUrl = hidden && !_clearUrl && _url.text.trim().isEmpty;
          final url = keepUrl ? cfg.url : _url.text.trim();
          if (!keepUrl) {
            final urlError = _validateUrlField(url);
            if (urlError != null) return _PrepResult.fail(urlError);
          }
          final keepHeaders =
              hidden && !_clearHeaders && _headers.text.trim().isEmpty;
          final Map<String, String> headers;
          if (keepHeaders) {
            headers = cfg.headers;
          } else {
            final parsedHeaders = _parseHeaderLines(_headers.text);
            if (parsedHeaders.error != null) {
              return _PrepResult.fail(parsedHeaders.error);
            }
            headers = parsedHeaders.headers!;
          }
          final templateError = _validateWebhookBodyTemplate(_body.text);
          if (templateError != null) return _PrepResult.fail(templateError);
          final cfg2 = WebhookTransportConfig(
            url: url,
            headers: headers,
            bodyTemplate: _body.text.trim().isEmpty ? null : _body.text,
          );
          await ref.read(webhookTransportConfigProvider.notifier).save(cfg2);
          if (hidden) {
            _url.clear();
            _headers.clear();
            _clearUrl = false;
            _clearHeaders = false;
          }
          return const _PrepResult.ok();
        }

        return SettingsSection(
          title: NotificationsRows.genericWebhook.title,
          children: [
            if (hidden)
              _SecretFieldRow(
                title: NotificationsRows.url.title,
                subtitle: NotificationsRows.url.subtitle,
                controller: _url,
                hasStoredValue: cfg.url.isNotEmpty,
                hint: 'https://example.com/webhook',
                onChanged: (_) => _clearUrl = false,
                onClear: () => setState(() => _clearUrl = true),
              )
            else
              SettingRow(
                title: NotificationsRows.url.title,
                subtitle: NotificationsRows.url.subtitle,
                trailing: settingsTrailingTextInput(
                  context: context,
                  controller: _url,
                  hint: 'https://example.com/webhook',
                ),
              ),
            SettingRow(
              title: NotificationsRows.bodyTemplate.title,
              subtitle: r'Variables: ${title} ${body} ${category} ${timestamp}',
              trailing: settingsTrailingTextInput(
                context: context,
                controller: _body,
                hint: '{"text":"\${title}"}',
              ),
            ),
            if (hidden)
              _SecretFieldRow(
                title: NotificationsRows.headers.title,
                subtitle: NotificationsRows.headers.subtitle,
                controller: _headers,
                hasStoredValue: cfg.headers.isNotEmpty,
                hint: 'Authorization: Bearer …',
                onChanged: (_) => _clearHeaders = false,
                onClear: () => setState(() => _clearHeaders = true),
              )
            else
              SettingRow(
                title: NotificationsRows.headers.title,
                subtitle: NotificationsRows.headers.subtitle,
                trailing: settingsTrailingTextInput(
                  context: context,
                  controller: _headers,
                  hint: 'Authorization: Bearer …',
                ),
              ),
            SettingRow(
              title: NotificationsRows.saveWebhookConfig.title,
              trailing: _SaveButton(
                successMessage: 'Webhook config saved',
                onSave: saveConfig,
              ),
            ),
            SettingRow(
              title: NotificationsRows.testWebhook.title,
              trailing: _TestSendButton(
                kind: NotificationTransportKind.webhookGeneric,
                onBeforeSend: saveConfig,
              ),
            ),
          ],
        );
      },
    );
  }
}

// Pushover (routing-aware)
