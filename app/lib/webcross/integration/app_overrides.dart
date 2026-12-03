import 'package:flutter_riverpod/misc.dart' show Override;

import '../../links/page_link_registry.dart';
import '../../performance/performance_state.dart';
import '../../runtime/runtime_state.dart' show localRuntimeProvider;
import '../../state/appearance_state.dart' show defaultThemePaletteProvider;
import '../../state/ask_ai.dart' show guideTargetResolverProvider;
import '../../state/connection_state.dart'
    show activeConnectionProvider, hostNameProvider, webRtcHostLinkFactoryProvider;
import '../../state/hosts_state.dart' show HostRef;
import '../../state/mention_state.dart' show workflowMentionLookupProvider;
import '../../state/ui_mode_state.dart';
import '../session/host_link.dart';
import '../session/workflow_mentions.dart';
import '../theme/palette.dart';
import '../ui/browser/browser_search_page.dart';
import 'guide.dart';
import 'unavailable_local_runtime.dart';

void registerWebCrossPageLinks() {
  registerPageLink('web-search', () => const WebCrossBrowserSearchPage());
}

List<Override> webCrossAppOverrides() => [
  defaultThemePaletteProvider.overrideWithValue(webCrossDefaultPalette),
  performanceDefaultsProvider.overrideWith(
    (ref) => PerformanceDefaults.resolve(
      ref.watch(performanceProvider),
      ref.watch(performancePrefsProvider),
      petEnabled: false,
    ),
  ),
  guideTargetResolverProvider.overrideWithValue(resolveWebCrossGuideTarget),
  uiModeProvider.overrideWith(_NativeUiModeController.new),
  localRuntimeProvider.overrideWith(UnavailableLocalRuntime.new),
  hostNameProvider(HostRef.local).overrideWithValue(null),
  webRtcHostLinkFactoryProvider.overrideWithValue(webCrossHostLink),
  workflowMentionLookupProvider.overrideWith((ref) {
    return () => listWebCrossWorkflowMentions(ref.read(activeConnectionProvider).value?.client);
  }),
];

// Pocket 固定原生首页，忽略旧网页偏好。
class _NativeUiModeController extends UiModeController {
  @override
  UiModeState build() => const UiModeState(loaded: true);

  @override
  Future<void> set(UiMode mode) async {}
}
