import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../friend_request_view.dart';
import '../relationship.dart';
import '../user_card.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/auth/guest_gate_helper.dart';
import '../friend_graph_provider.dart';
import '../../profile/me_posts_provider.dart';
import '../../profile/me_profile_provider.dart';
import '../user_profile_provider.dart';
import '../user_posts_provider.dart';
import 'package:geo_social/core/navigation/panel_header.dart';
import 'package:geo_social/core/navigation/panel_scaffold.dart';
import '../../posts/ui/post_list_item.dart';

class UserProfileScreen extends ConsumerStatefulWidget {
  const UserProfileScreen({
    super.key,
    required this.userId,
    this.scrollController,
  });

  final String userId;
  final ScrollController? scrollController;

  @override
  ConsumerState<UserProfileScreen> createState() => _UserProfileScreenState();
}

class _UserProfileScreenState extends ConsumerState<UserProfileScreen> {
  @override
  Widget build(BuildContext context) {
    final myId = ref.watch(authProvider)?.userId;
    final isSelf = myId != null && widget.userId == myId;

    if (isSelf) {
      return _SelfProfileView(scrollController: widget.scrollController);
    }
    return _OtherProfileView(
      userId: widget.userId,
      scrollController: widget.scrollController,
    );
  }
}

// ── Self profile ──────────────────────────────────────────────────────────────

class _SelfProfileView extends ConsumerWidget {
  const _SelfProfileView({this.scrollController});

  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profileAsync = ref.watch(meProfileProvider);
    final postsAsync = ref.watch(mePostsProvider);
    final stack = ref.read(panelStackProvider.notifier);

    return profileAsync.when(
      loading: () => PanelScaffold(
        scrollController: scrollController,
        header: const PanelHeader(),
        slivers: const [
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: CircularProgressIndicator()),
          ),
        ],
      ),
      error: (_, _) => PanelScaffold(
        scrollController: scrollController,
        header: const PanelHeader(),
        slivers: const [
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: Text('Could not load profile')),
          ),
        ],
      ),
      data: (profile) {
        final name = profile.displayName ?? profile.username;
        final posts = postsAsync.value ?? [];

        return PanelScaffold(
          scrollController: scrollController,
          header: PanelHeader(
            onClose: () => stack.pop(),
          ),
          slivers: [
            SliverToBoxAdapter(
              child: _IdentityHeader(
                name: name,
                username: profile.username,
                bio: profile.bio,
              ),
            ),
            const SliverToBoxAdapter(child: Divider(height: 1)),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    Tooltip(
                      message: 'Friends',
                      child: IconButton(
                        icon: const Icon(Icons.people_outline),
                        onPressed: () => stack.push(const FriendsEntry()),
                      ),
                    ),
                    Tooltip(
                      message: 'Drafts',
                      child: IconButton(
                        icon: const Icon(Icons.drafts_outlined),
                        onPressed: () => stack.push(const DraftsEntry()),
                      ),
                    ),
                    Tooltip(
                      message: 'Edit Profile',
                      child: IconButton(
                        icon: const Icon(Icons.edit_outlined),
                        onPressed: () => stack.push(const EditProfileEntry()),
                      ),
                    ),
                    Tooltip(
                      message: 'Recently Deleted',
                      child: IconButton(
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => stack.push(const RecentlyDeletedEntry()),
                      ),
                    ),
                    Tooltip(
                      message: 'Log out',
                      child: IconButton(
                        key: const Key('logout-button'),
                        icon: const Icon(Icons.logout),
                        onPressed: () =>
                            ref.read(authProvider.notifier).logout(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SliverToBoxAdapter(child: Divider(height: 1)),
            if (posts.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: Text('No posts yet')),
              )
            else
              SliverList.builder(
                itemCount: posts.length,
                itemBuilder: (_, i) => PostListItem(
                  post: posts[i],
                  onTap: () {},
                  onDeleted: (id) =>
                      ref.read(mePostsProvider.notifier).removePost(id),
                  onEdited: (p) =>
                      ref.read(mePostsProvider.notifier).updatePost(p),
                ),
              ),
          ],
        );
      },
    );
  }
}

// ── Other user profile ────────────────────────────────────────────────────────

class _OtherProfileView extends ConsumerWidget {
  const _OtherProfileView({
    required this.userId,
    this.scrollController,
  });

  final String userId;
  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profileAsync = ref.watch(userProfileProvider(userId));
    final postsAsync = ref.watch(userPostsProvider(userId));
    final graphAsync = ref.watch(friendGraphProvider);

    return profileAsync.when(
      loading: () => PanelScaffold(
        scrollController: scrollController,
        header: PanelHeader(
          onBack: () => ref.read(panelStackProvider.notifier).pop(),
        ),
        slivers: const [
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: CircularProgressIndicator()),
          ),
        ],
      ),
      error: (_, _) => PanelScaffold(
        scrollController: scrollController,
        header: PanelHeader(
          onBack: () => ref.read(panelStackProvider.notifier).pop(),
        ),
        slivers: const [
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: Text('Could not load profile')),
          ),
        ],
      ),
      data: (profile) {
        final name = profile.displayName ?? profile.username;
        final posts = postsAsync.value ?? [];
        final graph = graphAsync.value;

        // Derive live relationship + request objects from the graph.
        Relationship relationship = Relationship.none;
        FriendRequestView? incomingRequest;
        String? outgoingRequestId;
        if (graph != null) {
          if (graph.friends.any((u) => u.id == userId)) {
            relationship = Relationship.friends;
          } else if (graph.incoming.any((r) => r.user.id == userId)) {
            relationship = Relationship.requestReceived;
            incomingRequest =
                graph.incoming.firstWhere((r) => r.user.id == userId);
          } else if (graph.outgoing.any((r) => r.user.id == userId)) {
            relationship = Relationship.requestSent;
            outgoingRequestId =
                graph.outgoing.firstWhere((r) => r.user.id == userId).requestId;
          }
        }

        return PanelScaffold(
          scrollController: scrollController,
          header: PanelHeader(
            onBack: () => ref.read(panelStackProvider.notifier).pop(),
          ),
          slivers: [
            SliverToBoxAdapter(
              child: _IdentityHeader(
                name: name,
                username: profile.username,
                bio: profile.bio,
              ),
            ),
            SliverToBoxAdapter(
              child: _FriendActionBar(
                userId: userId,
                username: profile.username,
                relationship: relationship,
                incomingRequest: incomingRequest,
                outgoingRequestId: outgoingRequestId,
              ),
            ),
            const SliverToBoxAdapter(child: Divider(height: 1)),
            // Sort in-range posts first (have publishedAt) before out-of-range.
            if (posts.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: Text('Get within 500 m to see their posts')),
              )
            else
              SliverList.builder(
                itemCount: posts.length,
                itemBuilder: (_, i) => PostListItem(
                  post: posts[i],
                  onTap: () {},
                ),
              ),
          ],
        );
      },
    );
  }
}

// ── Shared sub-widgets ────────────────────────────────────────────────────────

class _IdentityHeader extends StatelessWidget {
  const _IdentityHeader({
    required this.name,
    required this.username,
    this.bio,
  });

  final String name;
  final String username;
  final String? bio;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const CircleAvatar(
                radius: 32,
                child: Icon(Icons.person, size: 32),
              ),
              const SizedBox(width: 16),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name,
                      style: Theme.of(context).textTheme.titleLarge),
                  Text(
                    '@$username',
                    style: Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.copyWith(color: Colors.grey[600]),
                  ),
                ],
              ),
            ],
          ),
          if (bio != null && bio!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(bio!),
          ],
        ],
      ),
    );
  }
}

class _FriendActionBar extends ConsumerWidget {
  const _FriendActionBar({
    required this.userId,
    required this.username,
    required this.relationship,
    this.incomingRequest,
    this.outgoingRequestId,
  });

  final String userId;
  final String username;
  final Relationship relationship;
  final FriendRequestView? incomingRequest;
  final String? outgoingRequestId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(friendGraphProvider.notifier);

    final buttons = switch (relationship) {
      Relationship.none => [
          Tooltip(
            message: 'Add friend',
            child: IconButton(
              icon: const Icon(Icons.person_add_outlined),
              onPressed: () async {
                final ok = await requireAuth(ref, reason: 'add friends');
                if (ok) {
                  notifier.sendRequest(UserCard(id: userId, username: username));
                }
              },
            ),
          ),
        ],
      Relationship.requestSent => [
          Tooltip(
            message: 'Cancel request',
            child: IconButton(
              icon: const Icon(Icons.cancel_outlined),
              onPressed: outgoingRequestId != null
                  ? () => notifier.cancelRequest(outgoingRequestId!)
                  : null,
            ),
          ),
        ],
      Relationship.requestReceived => [
          Tooltip(
            message: 'Accept',
            child: IconButton(
              icon: const Icon(Icons.check_circle_outline),
              onPressed: incomingRequest != null
                  ? () async {
                      final ok = await requireAuth(ref, reason: 'add friends');
                      if (ok) notifier.acceptRequest(incomingRequest!);
                    }
                  : null,
            ),
          ),
          Tooltip(
            message: 'Decline',
            child: IconButton(
              icon: const Icon(Icons.cancel_outlined),
              onPressed: incomingRequest != null
                  ? () => notifier.declineRequest(incomingRequest!.requestId)
                  : null,
            ),
          ),
        ],
      Relationship.friends => [
          Tooltip(
            message: 'Remove friend',
            child: IconButton(
              icon: const Icon(Icons.person_remove_outlined),
              onPressed: () async {
                final ok = await requireAuth(ref, reason: 'add friends');
                if (ok) notifier.removeFriend(userId);
              },
            ),
          ),
        ],
    };

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: buttons),
    );
  }
}
