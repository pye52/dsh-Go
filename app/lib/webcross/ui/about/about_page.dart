import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../../state/app_info.dart';
import '../../../state/star_prompt.dart' show starLinkOpenerProvider, starProjectPage;
import '../../../ui/settings/about_page.dart' show installedVersionLabel;
import '../../../ui/settings/settings_widgets.dart';
import '../../../ui/shell/brand_mark.dart';
import '../../../ui/shell/page_frame.dart';
import '../../../ui/theme/app_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../config/app_config.dart';

const _productName = 'WebCross Pocket';
final _upstream = Uri.https('github.com', '/ccch1mneyyy/dsh-go');
final _author = Uri.parse(AppInfo.authorGithubUrl);
final _website = _configuredWebsite();

Uri? _configuredWebsite() {
  try {
    return WebCrossAppConfig.fromEnvironment().websiteUrl;
  } on WebCrossConfigException {
    return null;
  }
}

class WebCrossAboutPage extends ConsumerWidget {
  const WebCrossAboutPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final copy = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final version = installedVersionLabel(ref);
    final website = _website;
    final secondaryStyle = theme.textTheme.bodyMedium!.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return AppPage.list(
      title: copy.webCrossAboutTitle,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 28),
          child: Column(
            children: [
              const ExcludeSemantics(child: BrandMark(size: 52)),
              const SizedBox(height: 14),
              Text(_productName, style: theme.textTheme.titleLarge, textAlign: TextAlign.center),
              const SizedBox(height: 4),
              SpotAnchor(
                spot: Spots.version,
                child: Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 6,
                  children: [
                    Text(copy.commonVersion, style: secondaryStyle),
                    Text(version, style: AppType.tabular(secondaryStyle)),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Text(copy.webCrossAboutDescription, style: secondaryStyle, textAlign: TextAlign.center),
            ],
          ),
        ),
        SettingsSection(
          children: [
            if (website != null)
              _externalLink(context, ref, copy.webCrossAboutWebsite, website, subtitle: website.host),
            _externalLink(
              context,
              ref,
              Spots.pocketRepository.title(copy),
              starProjectPage,
              subtitle: '${starProjectPage.host}${starProjectPage.path}',
              spot: Spots.pocketRepository,
            ),
          ],
        ),
        SettingsSection(
          title: copy.webCrossAboutProjects,
          children: [
            _externalLink(
              context,
              ref,
              Spots.aboutUpstream.title(copy),
              _upstream,
              subtitle: copy.webCrossAboutUpstreamHint,
              spot: Spots.aboutUpstream,
            ),
            _externalLink(context, ref, copy.webCrossAboutAuthor, _author, subtitle: AppInfo.author),
            SettingsTile(
              spot: Spots.licenses,
              onTap: () => showLicensePage(
                context: context,
                applicationName: _productName,
                applicationVersion: version,
                applicationIcon: const Padding(padding: EdgeInsets.all(12), child: BrandMark(size: 48)),
                applicationLegalese: copy.stateAppDisclaimer,
              ),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 4, 24, 0),
          child: Text(
            copy.stateAppDisclaimer,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary, height: 1.55),
          ),
        ),
      ],
    );
  }

  Widget _externalLink(
    BuildContext context,
    WidgetRef ref,
    String title,
    Uri url, {
    String? subtitle,
    SettingSpot? spot,
  }) => Semantics(
    link: true,
    child: SettingsTile(
      spot: spot,
      title: title,
      subtitle: subtitle,
      trailing: Icon(AppIcons.openExternal, size: 18, color: Theme.of(context).colorScheme.onSurfaceVariant),
      onTap: () => unawaited(_openLink(context, ref, url)),
    ),
  );

  Future<void> _openLink(BuildContext context, WidgetRef ref, Uri url) async {
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      if (await ref.read(starLinkOpenerProvider)(url)) return;
    } catch (_) {
      // The clipboard remains available when the browser cannot open.
    }
    var copied = true;
    try {
      await Clipboard.setData(ClipboardData(text: url.toString()));
    } catch (_) {
      copied = false;
    }
    if (messenger != null && messenger.mounted) {
      messenger.showSnackBar(SnackBar(content: Text(copied ? l10n.shellBrowserUrlCopied : l10n.stateBrowserOpenFailed)));
    }
  }
}
