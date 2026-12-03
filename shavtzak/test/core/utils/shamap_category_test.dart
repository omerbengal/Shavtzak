import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/utils/shamap_change_rules.dart';
import 'package:shavtzak/data/models/category_model.dart';
import 'package:shavtzak/domain/entities/category.dart';

void main() {
  final now = DateTime(2026, 12, 3);
  Category cat(String id, {bool track = false, bool archived = false}) => Category(
        id: id,
        name: id,
        sortOrder: 0,
        isArchived: archived,
        trackShamapChanges: track,
        createdAt: now,
        updatedAt: now,
      );

  group('categoryTracksShamap', () {
    final categories = [cat('on', track: true), cat('off'), cat('arch', track: true, archived: true)];

    test('reads the switch of the event category', () {
      expect(categoryTracksShamap(categories, 'on'), isTrue);
      expect(categoryTracksShamap(categories, 'off'), isFalse);
      // The backend does not care whether the category is archived.
      expect(categoryTracksShamap(categories, 'arch'), isTrue);
    });

    test('no category or an unknown one = not tracked by a category', () {
      expect(categoryTracksShamap(categories, null), isFalse);
      expect(categoryTracksShamap(categories, ''), isFalse);
      expect(categoryTracksShamap(categories, 'missing'), isFalse);
    });
  });

  group('Category.trackShamapChanges', () {
    test('defaults to off and survives copyWith and the JSON round trip', () {
      expect(cat('a').trackShamapChanges, isFalse);
      final on = cat('a').copyWith(trackShamapChanges: true);
      expect(on.trackShamapChanges, isTrue);
      expect(on.copyWith(name: 'b').trackShamapChanges, isTrue);
      expect(on, isNot(cat('a')));

      final json = CategoryModel.fromEntity(on).toJson();
      expect(json['trackShamapChanges'], isTrue);
      expect(CategoryModel.fromJson(json).toEntity().trackShamapChanges, isTrue);
    });

    test('a stored category without the key reads as off', () {
      final json = CategoryModel.fromEntity(cat('a')).toJson()..remove('trackShamapChanges');
      expect(CategoryModel.fromJson(json).toEntity().trackShamapChanges, isFalse);
    });
  });
}
