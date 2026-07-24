import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/features/map/patina_pipeline_provider.dart';

void main() {
  group('resolvePatinaPipeline', () {
    test('vector resolves to PatinaPipeline.vector', () {
      expect(resolvePatinaPipeline('vector'), PatinaPipeline.vector);
    });

    test('off resolves to PatinaPipeline.off', () {
      expect(resolvePatinaPipeline('off'), PatinaPipeline.off);
    });

    test('bitmap resolves to PatinaPipeline.bitmap', () {
      expect(resolvePatinaPipeline('bitmap'), PatinaPipeline.bitmap);
    });

    test('an unrecognised value falls back to PatinaPipeline.bitmap', () {
      expect(resolvePatinaPipeline('nonsense'), PatinaPipeline.bitmap);
    });

    test('an empty value falls back to PatinaPipeline.bitmap', () {
      expect(resolvePatinaPipeline(''), PatinaPipeline.bitmap);
    });
  });
}
