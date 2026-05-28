import 'package:flutter/material.dart';
import 'package:geo_social/api/posts_api.dart' as posts_api;
import 'package:geo_social/models/post.dart';
import 'package:geo_social/models/post_stats.dart';
import 'package:geo_social/utils/time_utils.dart';

class PostCard extends StatefulWidget {
  const PostCard({super.key, required this.post, required this.stats});

  final Post post;
  final PostStats stats;

  @override
  State<PostCard> createState() => _PostCardState();
}

class _PostCardState extends State<PostCard> {
  late String? _vote;
  late int _score;

  @override
  void initState() {
    super.initState();
    _vote = widget.stats.userVote;
    _score = widget.stats.upvotes - widget.stats.downvotes;
  }

  void _handleVote(String direction) {
    final removing = _vote == direction;
    final delta = removing
        ? (direction == 'up' ? -1 : 1)
        : _vote == null
            ? (direction == 'up' ? 1 : -1)
            : (direction == 'up' ? 2 : -2);

    final previousVote = _vote;
    final previousScore = _score;

    setState(() {
      _vote = removing ? null : direction;
      _score += delta;
    });

    _callApi(direction, removing, previousVote, previousScore);
  }

  Future<void> _callApi(String direction, bool removing, String? previousVote, int previousScore) async {
    try {
      if (removing) {
        await posts_api.removeVote(widget.post.id);
      } else {
        await posts_api.vote(id: widget.post.id, direction: direction);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _vote = previousVote;
          _score = previousScore;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Header(username: widget.post.username),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(widget.post.body),
        ),
        _Timestamp(createdAt: widget.post.createdAt),
        _VoteRow(
          score: _score,
          vote: _vote,
          commentCount: widget.stats.commentCount,
          onVote: _handleVote,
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
