import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../relationship.dart';
import '../user_card.dart';
import '../relationship_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/auth/guest_gate_helper.dart';
import '../friend_graph_provider.dart';
import '../user_search_provider.dart';
import 'package:geo_social/core/navigation/panel_header.dart';
import 'package:geo_social/core/navigation/panel_scaffold.dart';

class UserSearchScreen extends ConsumerStatefulWidget {
  const UserSearchScreen({super.key, this.scrollController});

  final ScrollController? scrollController;

  @override
  ConsumerState<UserSearchScreen> createState() => _UserSearchScreenState();
}

class _UserSearchScreenState extends ConsumerState<UserSearchScreen> {
  final _textController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  Widget _buildContent(AsyncValue<List<UserCard>> results) {
    if (_query.isEmpty) {
      return const SliverFillRemaining(
        hasScrollBody: false,
        child: Center(child: Text('Search for people by username')),
      );
    }
    return results.when(
      loading: () => const SliverFillRemaining(
        hasScrollBody: false,
        child: Center(child: CircularProgressIndicator()),
      ),
      error: (_, _) => const SliverFillRemaining(
        hasScrollBody: false,
        child: Center(child: Text('Search failed')),
      ),
      data: (users) => users.isEmpty
          ? const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: Text('No results')),
            )
          : SliverList.builder(
              itemCount: users.length,
              itemBuilder: (_, i) => _SearchResultTile(user: users[i]),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final results = ref.watch(userSearchProvider(_query));

    return PanelScaffold(
      scrollController: widget.scrollController,
      header: PanelHeader(
        title: 'Add Friends',
        onBack: () => ref.read(panelStackProvider.notifier).pop(),
      ),
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: TextField(
              controller: _textController,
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
        ),
        _buildContent(results),
      ],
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
          onPressed: () async {
            final ok = await requireAuth(ref, reason: 'add friends');
            if (!ok) return;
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
          onPressed: () async {
            final ok = await requireAuth(ref, reason: 'add friends');
            if (ok) ref.read(friendGraphProvider.notifier).sendRequest(user);
          },
        ),
    };
  }
}
