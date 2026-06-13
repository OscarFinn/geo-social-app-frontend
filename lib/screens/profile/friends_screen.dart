import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/sources/friend_graph_provider.dart';

class FriendsScreen extends ConsumerWidget {
  const FriendsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(friendGraphProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Friends')),
      body: state.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => const Center(child: Text('Could not load friends')),
        data: (graph) => graph.friends.isEmpty
            ? const Center(child: Text('No friends yet'))
            : ListView.builder(
                itemCount: graph.friends.length,
                itemBuilder: (_, i) => ListTile(
                  title: Text(graph.friends[i].displayName ??
                      graph.friends[i].username),
                ),
              ),
      ),
    );
  }
}
