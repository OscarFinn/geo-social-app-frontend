import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../friend_request_view.dart';
import '../user_card.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import '../friend_graph_provider.dart';
import 'package:geo_social/core/navigation/panel_scaffold.dart';

class FriendsScreen extends ConsumerStatefulWidget {
  const FriendsScreen({super.key, this.scrollController});

  final ScrollController? scrollController;

  @override
  ConsumerState<FriendsScreen> createState() => _FriendsScreenState();
}

class _FriendsScreenState extends ConsumerState<FriendsScreen> {
  @override
  void initState() {
    super.initState();
    // The event this reacts to is the user looking, not a push — refresh on
    // every open so the requester side learns about acceptances that
    // happened while the screen was closed.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(friendGraphProvider.notifier).refresh();
    });
  }

  @override
  Widget build(BuildContext context) {
    final graphAsync = ref.watch(friendGraphProvider);

    return PanelScaffold(
      scrollController: widget.scrollController,
      title: 'Friends',
      trailing: IconButton(
        icon: const Icon(Icons.person_search),
        onPressed: () =>
            ref.read(panelStackProvider.notifier).push(const UserSearchEntry()),
      ),
      slivers: [
        ...graphAsync.when(
          loading: () => [
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: CircularProgressIndicator()),
            ),
          ],
          error: (_, _) => [
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: Text('Could not load friends')),
            ),
          ],
          data: (graph) => [
            if (graph.incoming.isNotEmpty || graph.outgoing.isNotEmpty)
              SliverToBoxAdapter(
                child: _RequestsSection(
                  incoming: graph.incoming,
                  outgoing: graph.outgoing,
                ),
              ),
            if (graph.friends.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: Text('No friends yet')),
              )
            else
              SliverList.builder(
                itemCount: graph.friends.length,
                itemBuilder: (_, i) => _FriendTile(friend: graph.friends[i]),
              ),
          ],
        ),
      ],
    );
  }
}

// ── Requests section ──────────────────────────────────────────────────────────

class _RequestsSection extends StatelessWidget {
  const _RequestsSection({required this.incoming, required this.outgoing});

  final List<FriendRequestView> incoming;
  final List<FriendRequestView> outgoing;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (incoming.isNotEmpty) ...[
          _SectionLabel('Received'),
          ...incoming.map((r) => _IncomingRequestTile(request: r)),
        ],
        if (outgoing.isNotEmpty) ...[
          _SectionLabel('Sent'),
          ...outgoing.map((r) => _OutgoingRequestTile(request: r)),
        ],
        const Divider(height: 1),
      ],
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
    child: Text(
      text.toUpperCase(),
      style: Theme.of(
        context,
      ).textTheme.labelSmall?.copyWith(letterSpacing: 1.2),
    ),
  );
}

class _IncomingRequestTile extends ConsumerWidget {
  const _IncomingRequestTile({required this.request});
  final FriendRequestView request;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(friendGraphProvider.notifier);
    return ListTile(
      leading: const CircleAvatar(child: Icon(Icons.person)),
      title: Text(request.user.displayName ?? request.user.username),
      subtitle: Text('@${request.user.username}'),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextButton(
            onPressed: () => notifier.acceptRequest(request),
            child: const Text('Accept'),
          ),
          TextButton(
            onPressed: () => notifier.declineRequest(request.requestId),
            child: const Text('Decline'),
          ),
        ],
      ),
    );
  }
}

class _OutgoingRequestTile extends ConsumerWidget {
  const _OutgoingRequestTile({required this.request});
  final FriendRequestView request;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      leading: const CircleAvatar(child: Icon(Icons.person)),
      title: Text(request.user.displayName ?? request.user.username),
      subtitle: Text('@${request.user.username}'),
      trailing: TextButton(
        onPressed: () => ref
            .read(friendGraphProvider.notifier)
            .cancelRequest(request.requestId),
        child: const Text('Cancel'),
      ),
    );
  }
}

// ── Friends list tile ─────────────────────────────────────────────────────────

class _FriendTile extends ConsumerWidget {
  const _FriendTile({required this.friend});
  final UserCard friend;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      leading: const CircleAvatar(child: Icon(Icons.person)),
      title: Text(friend.displayName ?? friend.username),
      subtitle: Text('@${friend.username}'),
      onTap: () => ref
          .read(panelStackProvider.notifier)
          .push(UserProfileEntry(friend.id)),
    );
  }
}
