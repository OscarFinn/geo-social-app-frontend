import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/scene/panel_stack_provider.dart';
import '../../providers/sources/user_profile_provider.dart';
import '../../widgets/panel/panel_header.dart';

class UserProfileScreen extends ConsumerWidget {
  const UserProfileScreen({super.key, required this.userId, this.scrollController});

  final String userId;
  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(userProfileProvider(userId));

    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        children: [
          PanelHeader(
            title: '',
            onBack: () => ref.read(panelStackProvider.notifier).pop(),
          ),
          Expanded(
            child: state.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (_, _) =>
                  const Center(child: Text('Could not load profile')),
              data: (profile) => Center(
                child: Text(profile.displayName ?? profile.username),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
