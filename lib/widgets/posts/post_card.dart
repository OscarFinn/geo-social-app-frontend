import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/post.dart';
import '../../providers/post_stats_provider.dart';
import '../../utils/time_utils.dart';

class PostCard extends ConsumerWidget {
  const PostCard({super.key, required this.post});

  final Post post;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(postStatsProvider(post.id));
    final score = stats?.score ?? 0;
    final vote = stats?.userVote;
    final commentCount = stats?.commentCount ?? 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Header(username: post.username),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(post.body),
        ),
        _Timestamp(createdAt: post.createdAt),
        _VoteRow(
          score: score,
          vote: vote,
          commentCount: commentCount,
          onVote: (direction) =>
              ref.read(postStatsProvider(post.id).notifier).vote(direction),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.username});

  final String username;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          const CircleAvatar(radius: 16, child: Icon(Icons.person, size: 16)),
          const SizedBox(width: 8),
          Text(username, style: const TextStyle(fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }
}

class _Timestamp extends StatefulWidget {
  const _Timestamp({required this.createdAt});

  final DateTime createdAt;

  @override
  State<_Timestamp> createState() => _TimestampState();
}

class _TimestampState extends State<_Timestamp> {
  bool _showAbsolute = false;

  @override
  Widget build(BuildContext context) {
    final label = _showAbsolute
        ? formatAbsolute(widget.createdAt)
        : formatRelative(widget.createdAt);

    return GestureDetector(
      onTap: () => setState(() => _showAbsolute = !_showAbsolute),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Text(label,
            style: TextStyle(fontSize: 12, color: Colors.grey[600])),
      ),
    );
  }
}

class _VoteRow extends StatelessWidget {
  const _VoteRow({
    required this.score,
    required this.vote,
    required this.commentCount,
    required this.onVote,
  });

  final int score;
  final String? vote;
  final int commentCount;
  final void Function(String direction) onVote;

  @override
  Widget build(BuildContext context) {
    final activeColor = Theme.of(context).colorScheme.primary;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          IconButton(
            key: const Key('upvote-button'),
            icon: Icon(
              Icons.arrow_upward,
              color: vote == 'up' ? activeColor : null,
            ),
            onPressed: () => onVote('up'),
          ),
          Text('$score'),
          IconButton(
            key: const Key('downvote-button'),
            icon: Icon(
              Icons.arrow_downward,
              color: vote == 'down' ? activeColor : null,
            ),
            onPressed: () => onVote('down'),
          ),
          const Spacer(),
          Icon(Icons.comment_outlined, size: 16, color: Colors.grey[600]),
          const SizedBox(width: 4),
          Text('$commentCount',
              style: TextStyle(fontSize: 12, color: Colors.grey[600])),
          const SizedBox(width: 8),
        ],
      ),
    );
  }
}
