import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/observability/instrumentation.dart';
import 'package:geo_social/app/router.dart';

void main() async {
  await dotenv.load();
  profilingObserver.startTimer();
  runApp(ProviderScope(
    observers: [profilingObserver],
    child: const GeoSocialApp(),
  ));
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
