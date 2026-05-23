import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'router.dart';

void main() async {
  await dotenv.load();
  runApp(const ProviderScope(child: GeoSocialApp()));
}

class GeoSocialApp extends ConsumerWidget {
  const GeoSocialApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    return MaterialApp.router(
      title: 'Geo Social',
      routerConfig: router,
    );
  }
}
