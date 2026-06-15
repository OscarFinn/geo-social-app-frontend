import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/relationship.dart';
import '../../models/user_card.dart';
import '../../providers/derived/relationship_provider.dart';
import '../../providers/scene/panel_stack_provider.dart';
import '../../providers/sources/friend_graph_provider.dart';
import '../../providers/sources/user_profile_provider.dart';
import '../../widgets/panel/panel_header.dart';

class UserSearchScreen extends ConsumerStatefulWidget {
  const UserSearchScreen({super.key, this.scrollController});

  final ScrollController? scrollController;

  @override
  ConsumerState<UserSearchScreen> createState() => _UserSearchScreenState();
}

class _UserSearchScreenState extends ConsumerState<UserSearchScreen> {
  final _controller = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final results = ref.watch(userSearchProvider(_query));

    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        children: [
          PanelHeader(
            title: 'Add Friends',
            onBack: () => ref.read(panelStackProvider.notifier).pop(),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: TextField(
              controller: _controller,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'Search by username',
                prefixIcon: Icon(Icons.search),
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (v) => setState(() => _query = v.trim()),
            ),
          ),
          Expanded(
            child: _query.isEmpty
                ? const Center(child: Text('Search for people by username'))
                : results.when(
                    loading: () =>
                        const Center(child: CircularProgressIndicator()),
                    error: (_, _) =>
                        const Center(child: Text('Search failed')),
                    data: (users) => users.isEmpty
                        ? const Center(child: Text('No results'))
                        : ListView.builder(
                            controller: widget.scrollController,
                            itemCount: users.length,
                            itemBuilder: (_, i) =>
                                _SearchResultTile(user: users[i]),
                          ),
                  ),
          ),
        ],
      ),
    );
  }
}

// ── Search result tile ────────────────────────────────────────────────────────

class _SearchResultTile extends ConsumerWidget {
  const _SearchResultTile({required this.user});
  final UserCard user;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final relationship = ref.watch(relationshipProvider(user.id));

    return ListTile(
      leading: const CircleAvatar(child: Icon(Icons.person)),
      title: Text(user.displayName ?? user.username),
      subtitle: Text('@${user.username}'),
      trailing: _RelationshipButton(user: user, relationship: relationship),
    );
  }
}

class _RelationshipButton extends ConsumerWidget {
  const _RelationshipButton({
    required this.user,
    required this.relationship,
  });

  final UserCard user;
  final Relationship relationship;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return switch (relationship) {
      Relationship.friends => const Icon(Icons.people),
      Relationship.requestSent => const Icon(Icons.schedule),
      Relationship.requestReceived => IconButton(
          icon: const Icon(Icons.person_add_alt_1),
          tooltip: 'Accept request',
          onPressed: () {
            final graph = ref.read(friendGraphProvider).value;
            final request = graph?.incoming
                .where((r) => r.user.id == user.id)
                .firstOrNull;
            if (request != null) {
              ref.read(friendGraphProvider.notifier).acceptRequest(request);
            }
          },
        ),
      Relationship.none => IconButton(
          icon: const Icon(Icons.person_add),
          tooltip: 'Add friend',
          onPressed: () =>
              ref.read(friendGraphProvider.notifier).sendRequest(user),
        ),
    };
  }
}
