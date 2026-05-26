import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:geo_social/models/post.dart';
import 'package:geo_social/models/post_stats.dart';
import 'package:geo_social/widgets/posts/card_stack.dart';

final _placeholderPosts = List.generate(
  5,
  (i) => Post(
    id: '$i',
    userId: 'u$i',
    username: 'user$i',
    body: 'Placeholder post $i — lorem ipsum dolor sit amet consectetur.',
    lat: 51.5074,
    lng: -0.1278,
    createdAt: DateTime.now().subtract(Duration(hours: i * 3)),
    mediaUrls: const [],
  ),
);

final _placeholderStats = {
  for (var i = 0; i < 5; i++)
    '$i': PostStats(
      postId: '$i',
      upvotes: i * 3,
      downvotes: i,
      commentCount: i * 2,
    ),
};

class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  final _controller = CardStackController();
  bool _stackVisible = false;

  @override
  Widget build(BuildContext context) {
    final apiKey = dotenv.env['MAPTILER_API_KEY']!;
    final styleUrl =
        'https://api.maptiler.com/maps/streets-v2/style.json?key=$apiKey';

    return Scaffold(
      key: const Key('map-screen'),
      body: Stack(
        children: [
          MapLibreMap(
            styleString: styleUrl,
            initialCameraPosition: const CameraPosition(
              target: LatLng(51.5074, -0.1278),
              zoom: 14,
            ),
            trackCameraPosition: true,
          ),
          // Placeholder post marker — will be replaced by real hex/cluster markers
          Center(
            child: GestureDetector(
              onTap: () => setState(() => _stackVisible = true),
              child: Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: Colors.black,
                  border: Border.all(color: Colors.white, width: 2),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Center(
                  child: Text('5',
                      style: TextStyle(
                          color: Colors.white, fontWeight: FontWeight.bold)),
                ),
              ),
            ),
          ),
          if (_stackVisible)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: MediaQuery.of(context).size.height * 0.7,
              child: CardStack(
                posts: _placeholderPosts,
                stats: _placeholderStats,
                controller: _controller,
                onDismiss: () => setState(() => _stackVisible = false),
              ),
            ),
        ],
      ),
    );
  }
}
