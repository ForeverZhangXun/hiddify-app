import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/utils/utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

class NoActiveProfileDialog extends HookConsumerWidget {
  const NoActiveProfileDialog({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final help = t.dialogs.noActiveProfile.helpBtn;
    final failed = useState(false);
    return AlertDialog(
      title: Text(t.dialogs.noActiveProfile.title),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(t.dialogs.noActiveProfile.msg),
          if (failed.value) ...[
            const SizedBox(height: 16),
            Text(t.pages.profiles.failedToLoad, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            SelectableText(help.url),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () async {
            final uri = Uri.tryParse(help.url);
            final opened = uri != null && await UriUtils.tryLaunch(uri);
            if (context.mounted) failed.value = !opened;
          },
          child: Text(help.label),
        ),
        TextButton(onPressed: () => context.pop(), child: Text(t.common.ok)),
      ],
    );
  }
}
