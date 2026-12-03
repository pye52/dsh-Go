import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../state/account_state.dart';
import '../../account/account_models.dart';
import '../../../ui/common/brief_notice.dart';
import '../../../ui/common/empty_view.dart';
import '../../../ui/remote/pairing_page.dart' show pairingScannerProvider;
import '../../../ui/shell/page_frame.dart';
import '../../../ui/theme/app_icons.dart';
import '../../../ui/theme/theme.dart';
import 'account_error.dart';

Future<bool?> openWebCrossPairing(BuildContext context) =>
    Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => const _WebCrossPairPage()));

class _WebCrossPairPage extends ConsumerStatefulWidget {
  const _WebCrossPairPage();

  @override
  ConsumerState<_WebCrossPairPage> createState() => _WebCrossPairPageState();
}

class _WebCrossPairPageState extends ConsumerState<_WebCrossPairPage> {
  PairClaim? _claim;
  Timer? _poll;
  String? _error;
  bool _claiming = false;

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _scan(String text) async {
    if (_claiming || _claim != null) return;
    final PairInvite invite;
    try {
      final origin = ref.read(webCrossAccountRepositoryProvider).origin;
      invite = PairInvite.parse(text, origin);
    } on FormatException {
      _retry('invalid-code');
      return;
    }
    setState(() {
      _claiming = true;
      _error = null;
    });
    final claim = await ref.read(webCrossAccountProvider.notifier).claim(invite);
    if (!mounted) return;
    _claiming = false;
    if (claim == null) {
      _retry(ref.read(webCrossAccountProvider).error ?? 'request-failed');
      return;
    }
    setState(() => _claim = claim);
    _poll = Timer(const Duration(seconds: 2), () => unawaited(_check(claim)));
  }

  Future<void> _check(PairClaim claim) async {
    final account = ref.read(webCrossAccountProvider.notifier);
    await account.refreshComputers();
    if (!mounted) return;
    final state = ref.read(webCrossAccountProvider);
    final computer = state.computers.where((computer) => computer.id == claim.id).firstOrNull;
    if (computer != null) {
      await account.chooseComputer(computer);
      if (!mounted) return;
      if (ref.read(webCrossAccountProvider).selected == computer) {
        Navigator.of(context).pop(true);
      } else {
        _retry('request-failed');
      }
      return;
    }
    if (!state.signedIn || !claim.expiresAt.isAfter(DateTime.now())) {
      _retry(state.signedIn ? 'not-found' : 'login-required');
      return;
    }
    _poll = Timer(const Duration(seconds: 2), () => unawaited(_check(claim)));
  }

  void _retry(String error) {
    setState(() {
      _claim = null;
      _error = error;
    });
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (mounted) await _scan(data?.text ?? '');
  }

  @override
  Widget build(BuildContext context) {
    final copy = context.l10n;
    final waiting = _claim != null || _claiming;
    return AppPage.list(
      title: copy.webCrossPair,
      subtitle: waiting ? null : Text(copy.webCrossPairHint),
      children: [
        if (waiting)
          EmptyView(icon: AppIcons.computer, title: copy.webCrossPairWaiting, message: copy.webCrossPairWaitingHint)
        else ...[
          if (_error case final error?)
            EmptyView(
              icon: AppIcons.warning,
              title: error == 'invalid-code' ? copy.webCrossPairInvalid : accountError(copy, error),
              actionLabel: copy.remotePairScanAgain,
              onAction: () => setState(() => _error = null),
            )
          else
            Align(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: ClipRSuperellipse(
                    borderRadius: AppShape.radiusLg,
                    child: AspectRatio(aspectRatio: 1, child: ref.watch(pairingScannerProvider)(context, _scan)),
                  ),
                ),
              ),
            ),
          Center(
            child: TextButton.icon(
              onPressed: () async {
                try {
                  await _paste();
                } on PlatformException {
                  if (context.mounted) showBriefNotice(context, copy.webCrossRequestFailed);
                }
              },
              icon: const Icon(AppIcons.paste),
              label: Text(copy.remotePairPasteLink),
            ),
          ),
        ],
      ],
    );
  }
}
