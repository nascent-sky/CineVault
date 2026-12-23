import '../catalogue/catalogue_repository.dart';
import '../catalogue/entity_ref.dart';
import '../models/media.dart';
import '../models/watchlist_item.dart';

enum SocialView { activity, picks, compare }

enum ComparisonShelf { shared, favorites, mine, theirs }

class TasteComparison {
  const TasteComparison({
    required this.shared,
    required this.watched,
    required this.favorites,
    required this.favoriteUnion,
    required this.mineOnly,
    required this.theirsOnly,
  });
  TasteComparison.fromRow(Map<String, dynamic> row)
    : this(
        shared: row['shared'],
        watched: row['watched'],
        favorites: row['favorites'],
        favoriteUnion: row['favorites_union'],
        mineOnly: row['mine_only'],
        theirsOnly: row['theirs_only'],
      );
  final int shared, watched, favorites, favoriteUnion, mineOnly, theirsOnly;

  // Jaccard similarity over two sets of signals: watching and favoriting.
  int? get score => watched == 0
      ? null
      : (100 * (shared + favorites) / (watched + favoriteUnion)).round();
}

Media sharedMedia(Map<String, dynamic> row) => Media(
  id: row['tmdb_id'],
  type: row['media_type'],
  title: row['title'],
  posterPath: row['poster'],
  releaseDate: row['release_year'] == null
      ? null
      : DateTime(row['release_year']),
);

class SocialTitle implements CatalogueItem {
  SocialTitle.fromRow(Map<String, dynamic> row)
    : media = sharedMedia(row),
      username = row['username'],
      displayName = row['display_name'],
      reaction = WatchStatus.tryParse(row['status']),
      date = DateTime.tryParse(row['reacted_at'] ?? '')?.toLocal(),
      likes = row['likes'] ?? 0,
      loves = row['loves'] ?? 0;
  final Media media;
  final String? username, displayName;
  final WatchStatus? reaction;
  final DateTime? date;
  final int likes, loves;
  @override
  String get key => date == null ? media.key : '$username-${media.key}';
}

typedef SocialResults = ({
  CataloguePage<SocialTitle> page,
  TasteComparison? comparison,
});
