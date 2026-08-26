import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/media/post_image_resolver.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/network/health.dart';

/// A manifest built from a plain key list, standing in for the bundle's real
/// [AssetManifest] so provider tests never touch the gitignored placeholder
/// asset tree.
class _FakeAssetManifest implements AssetManifest {
  _FakeAssetManifest(this._keys);

  final List<String> _keys;

  @override
  List<String> listAssets() => _keys;

  @override
  List<AssetMetadata>? getAssetVariants(String key) => null;
}

void main() {
  const media = SignedMedia(key: 'posts/abc123.webp', token: 'tok_xyz');

  group('postImageResolverProvider — production (no dotenv init)', () {
    test(
      'resolves to CachedNetworkImageProvider with the variant URL and token header',
      () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final resolve = container.read(postImageResolverProvider);
        final provider = resolve(media, MediaVariant.postFull);

        expect(provider, isA<CachedNetworkImageProvider>());
        final cachedProvider = provider as CachedNetworkImageProvider;
        expect(
          cachedProvider.url,
          'https://media.joinpatina.app/posts/abc123.webp',
        );
        expect(cachedProvider.headers, {'X-Media-Token': 'tok_xyz'});
      },
    );

    test('different variants map to different transform URLs', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final resolve = container.read(postImageResolverProvider);
      final provider =
          resolve(media, MediaVariant.postThumb) as CachedNetworkImageProvider;

      expect(provider.url, mediaVariantUrl(media.key, MediaVariant.postThumb));
    });
  });

  group('postImageResolverProvider — dev placeholder gate', () {
    tearDown(() => dotenv.clean());

    test(
      'USE_PLACEHOLDERS=false falls back to production even with a manifest full of placeholder assets',
      () async {
        dotenv.loadFromString(envString: 'USE_PLACEHOLDERS=false\n');

        final container = ProviderContainer(
          overrides: [
            mediaAssetManifestProvider.overrideWith(
              (ref) async => _FakeAssetManifest(const [
                'assets/placeholder-photos/posts/abc123.webp',
              ]),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(mediaAssetManifestProvider.future);

        final resolve = container.read(postImageResolverProvider);
        final provider = resolve(media, MediaVariant.postFull);

        expect(provider, isA<CachedNetworkImageProvider>());
      },
    );

    test(
      'USE_PLACEHOLDERS=true but the manifest has not resolved yet falls back to production',
      () {
        dotenv.loadFromString(envString: 'USE_PLACEHOLDERS=true\n');

        final container = ProviderContainer(
          overrides: [
            mediaAssetManifestProvider.overrideWith(
              (ref) => Completer<AssetManifest>().future,
            ),
          ],
        );
        addTearDown(container.dispose);

        final resolve = container.read(postImageResolverProvider);
        final provider = resolve(media, MediaVariant.postFull);

        expect(provider, isA<CachedNetworkImageProvider>());
      },
    );

    test(
      'USE_PLACEHOLDERS=true with a resolved manifest containing no placeholder assets falls back to production',
      () async {
        dotenv.loadFromString(envString: 'USE_PLACEHOLDERS=true\n');

        final container = ProviderContainer(
          overrides: [
            mediaAssetManifestProvider.overrideWith(
              (ref) async => _FakeAssetManifest(const ['.env']),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(mediaAssetManifestProvider.future);

        final resolve = container.read(postImageResolverProvider);
        final provider = resolve(media, MediaVariant.postFull);

        expect(provider, isA<CachedNetworkImageProvider>());
      },
    );

    test(
      'USE_PLACEHOLDERS=true with a resolved manifest containing a matching placeholder asset resolves to it',
      () async {
        dotenv.loadFromString(envString: 'USE_PLACEHOLDERS=true\n');

        final container = ProviderContainer(
          overrides: [
            mediaAssetManifestProvider.overrideWith(
              (ref) async => _FakeAssetManifest(const [
                'assets/placeholder-photos/posts/abc123.webp',
              ]),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(mediaAssetManifestProvider.future);

        final resolve = container.read(postImageResolverProvider);
        final provider = resolve(media, MediaVariant.postFull);

        expect(provider, isA<AssetImage>());
        expect(
          (provider as AssetImage).assetName,
          'assets/placeholder-photos/posts/abc123.webp',
        );
      },
    );
  });

  group('postImageResolverProvider — USE_PLACEHOLDERS unset, server decides', () {
    setUp(() => dotenv.clean());

    test(
      'unset + server db kind prod (table row 3) resolves to production',
      () {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        container.read(networkHealthProvider.notifier).state =
            const NetworkHealth(dbKind: kDbKindProd);

        final resolve = container.read(postImageResolverProvider);
        final provider = resolve(media, MediaVariant.postFull);

        expect(provider, isA<CachedNetworkImageProvider>());
      },
    );

    test(
      'unset + server db kind dev (table row 4) resolves to a bundled placeholder',
      () async {
        final container = ProviderContainer(
          overrides: [
            mediaAssetManifestProvider.overrideWith(
              (ref) async => _FakeAssetManifest(const [
                'assets/placeholder-photos/posts/abc123.webp',
              ]),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(networkHealthProvider.notifier).state =
            const NetworkHealth(dbKind: kDbKindDev);
        await container.read(mediaAssetManifestProvider.future);

        final resolve = container.read(postImageResolverProvider);
        final provider = resolve(media, MediaVariant.postFull);

        expect(provider, isA<AssetImage>());
        expect(
          (provider as AssetImage).assetName,
          'assets/placeholder-photos/posts/abc123.webp',
        );
      },
    );

    test('unset + unknown server db kind (table row 5: no health response yet) '
        'resolves to a bundled placeholder', () async {
      final container = ProviderContainer(
        overrides: [
          mediaAssetManifestProvider.overrideWith(
            (ref) async => _FakeAssetManifest(const [
              'assets/placeholder-photos/posts/abc123.webp',
            ]),
          ),
        ],
      );
      addTearDown(container.dispose);
      // networkHealthProvider defaults to dbKind: null — no probe ever run.
      await container.read(mediaAssetManifestProvider.future);

      final resolve = container.read(postImageResolverProvider);
      final provider = resolve(media, MediaVariant.postFull);

      expect(provider, isA<AssetImage>());
    });

    test('unset + server db kind dev but no bundled placeholder assets falls '
        'through to production', () async {
      final container = ProviderContainer(
        overrides: [
          mediaAssetManifestProvider.overrideWith(
            (ref) async => _FakeAssetManifest(const ['.env']),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.read(networkHealthProvider.notifier).state =
          const NetworkHealth(dbKind: kDbKindDev);
      await container.read(mediaAssetManifestProvider.future);

      final resolve = container.read(postImageResolverProvider);
      final provider = resolve(media, MediaVariant.postFull);

      expect(provider, isA<CachedNetworkImageProvider>());
    });
  });

  group(
    'postImageResolverProvider — explicit USE_PLACEHOLDERS overrides the server',
    () {
      tearDown(() => dotenv.clean());

      test(
        "USE_PLACEHOLDERS=true (table row 1) forces placeholders even when the "
        "server db kind is prod",
        () async {
          dotenv.loadFromString(envString: 'USE_PLACEHOLDERS=true\n');

          final container = ProviderContainer(
            overrides: [
              mediaAssetManifestProvider.overrideWith(
                (ref) async => _FakeAssetManifest(const [
                  'assets/placeholder-photos/posts/abc123.webp',
                ]),
              ),
            ],
          );
          addTearDown(container.dispose);
          container.read(networkHealthProvider.notifier).state =
              const NetworkHealth(dbKind: kDbKindProd);
          await container.read(mediaAssetManifestProvider.future);

          final resolve = container.read(postImageResolverProvider);
          final provider = resolve(media, MediaVariant.postFull);

          expect(provider, isA<AssetImage>());
        },
      );

      test(
        "USE_PLACEHOLDERS=false (table row 2) forces production even when the "
        "server db kind is dev",
        () async {
          dotenv.loadFromString(envString: 'USE_PLACEHOLDERS=false\n');

          final container = ProviderContainer(
            overrides: [
              mediaAssetManifestProvider.overrideWith(
                (ref) async => _FakeAssetManifest(const [
                  'assets/placeholder-photos/posts/abc123.webp',
                ]),
              ),
            ],
          );
          addTearDown(container.dispose);
          container.read(networkHealthProvider.notifier).state =
              const NetworkHealth(dbKind: kDbKindDev);
          await container.read(mediaAssetManifestProvider.future);

          final resolve = container.read(postImageResolverProvider);
          final provider = resolve(media, MediaVariant.postFull);

          expect(provider, isA<CachedNetworkImageProvider>());
        },
      );
    },
  );

  group('PlaceholderPostImageResolver', () {
    test(
      'exact same-path match wins: postFull mirrors the master path directly',
      () {
        final resolver = PlaceholderPostImageResolver(const [
          'assets/placeholder-photos/posts/abc123.webp',
        ]);

        final image = resolver.resolve(media, MediaVariant.postFull);

        expect(image, isA<AssetImage>());
        expect(
          (image as AssetImage).assetName,
          'assets/placeholder-photos/posts/abc123.webp',
        );
      },
    );

    test(
      'exact same-path match wins: postThumb mirrors the transform directory',
      () {
        final thumbPath = mediaVariantPath(media.key, MediaVariant.postThumb);
        final resolver = PlaceholderPostImageResolver([
          'assets/placeholder-photos/$thumbPath',
        ]);

        final image = resolver.resolve(media, MediaVariant.postThumb);

        expect(image, isA<AssetImage>());
        expect(
          (image as AssetImage).assetName,
          'assets/placeholder-photos/$thumbPath',
        );
      },
    );

    test(
      'no exact match: falls back to a deterministic hash pick within the same variant directory',
      () {
        final resolver = PlaceholderPostImageResolver(const [
          'assets/placeholder-photos/posts/1.webp',
          'assets/placeholder-photos/posts/2.webp',
          'assets/placeholder-photos/posts/3.webp',
        ]);
        const noMatchMedia = SignedMedia(
          key: 'posts/no-match-key.webp',
          token: 'tok',
        );

        final first =
            resolver.resolve(noMatchMedia, MediaVariant.postFull) as AssetImage;
        final second =
            resolver.resolve(noMatchMedia, MediaVariant.postFull) as AssetImage;

        expect(first.assetName, second.assetName);
        expect(first.assetName, startsWith('assets/placeholder-photos/posts/'));
      },
    );

    test(
      'hash fallback only considers assets in the matching variant directory',
      () {
        // A thumb request must never resolve into the postFull masters directory.
        final thumbPath = mediaVariantPath(
          'posts/thumb.webp',
          MediaVariant.postThumb,
        );
        final resolver = PlaceholderPostImageResolver([
          'assets/placeholder-photos/posts/1.webp',
          'assets/placeholder-photos/$thumbPath',
        ]);
        const noMatchMedia = SignedMedia(
          key: 'posts/no-match-key.webp',
          token: 'tok',
        );

        final image =
            resolver.resolve(noMatchMedia, MediaVariant.postThumb)
                as AssetImage;

        expect(image.assetName, 'assets/placeholder-photos/$thumbPath');
      },
    );

    test(
      'different keys spread across at least two distinct assets in the variant directory',
      () {
        final resolver = PlaceholderPostImageResolver(const [
          'assets/placeholder-photos/posts/a.webp',
          'assets/placeholder-photos/posts/b.webp',
          'assets/placeholder-photos/posts/c.webp',
        ]);

        final resolvedKeys = List.generate(8, (i) => 'posts/key-$i.webp')
            .map(
              (key) =>
                  (resolver.resolve(
                            SignedMedia(key: key, token: 'tok'),
                            MediaVariant.postFull,
                          )
                          as AssetImage)
                      .assetName,
            )
            .toSet();

        expect(resolvedKeys.length, greaterThanOrEqualTo(2));
      },
    );

    test('empty manifest key list falls back to the production provider', () {
      final resolver = PlaceholderPostImageResolver(const []);

      final image = resolver.resolve(media, MediaVariant.postFull);

      expect(image, isA<CachedNetworkImageProvider>());
      final cachedProvider = image as CachedNetworkImageProvider;
      expect(
        cachedProvider.url,
        'https://media.joinpatina.app/posts/abc123.webp',
      );
      expect(cachedProvider.headers, {'X-Media-Token': 'tok_xyz'});
    });

    test('missing variant directory falls back to the production provider', () {
      final resolver = PlaceholderPostImageResolver(const [
        'assets/placeholder-photos/avatars/1.webp',
      ]);

      final image = resolver.resolve(media, MediaVariant.postFull);

      expect(image, isA<CachedNetworkImageProvider>());
    });
  });
}
