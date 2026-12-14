import 'package:app_links/app_links.dart';
import 'package:hiddify/core/router/deep_linking/url_protocol/api.dart';
import 'package:hiddify/utils/utils.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'my_app_links.g.dart';

@riverpod
Stream<String> myAppLinks(Ref ref) async* {
  // Native OHOS deep-link delivery is not wired yet; do not call an unregistered plugin.
  if (PlatformUtils.isHarmonyOS) return;
  if (PlatformUtils.isWindows) {
    for (final protocol in LinkParser.protocols) {
      registerProtocolHandler(protocol);
    }
  }
  yield* AppLinks().uriLinkStream.map((event) => event.toString());
}
