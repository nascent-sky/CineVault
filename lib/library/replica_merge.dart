import '../models/watchlist_item.dart';

bool sameRecord(Object? a, Object? b) {
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!sameRecord(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map<String, dynamic> && b is Map<String, dynamic>) {
    return a.length == b.length &&
        a.keys.every((k) => b.containsKey(k) && sameRecord(a[k], b[k]));
  }
  return a == b;
}

String _combine(String first, String second) {
  if (first.isEmpty) return second;
  bool containsBlock(String text, String block) =>
      '\n\n$text\n\n'.contains('\n\n$block\n\n');
  if (second.isEmpty || containsBlock(first, second)) return first;
  if (containsBlock(second, first)) return second;
  return '$first\n\n$second';
}

/// A new title on both devices (or a guest copy) has no common ancestor.
/// Fill gaps, keep the strongest reaction and retain both sets of annotations.
/// For concurrent edits only the fields actually edited locally are replayed.
Map<String, dynamic> mergeRecord(
  Map<String, dynamic>? base,
  Map<String, dynamic> local,
  Map<String, dynamic> remote,
) {
  final result = {...remote};
  for (final field in local.keys) {
    final ours = local[field];
    final theirs = remote[field];
    if (sameRecord(ours, theirs) ||
        (base != null && sameRecord(ours, base[field]))) {
      continue;
    }
    if ((field == 'notes' || field == 'review' || field == 'description') &&
        (base == null || theirs != base[field])) {
      result[field] = _combine(theirs as String, ours as String);
    } else if (base != null ||
        theirs == null ||
        theirs == '' ||
        (theirs is List && theirs.isEmpty)) {
      result[field] = ours;
    } else if (field == 'status' &&
        WatchStatus.tryParse(ours)!.index >
            WatchStatus.tryParse(theirs)!.index) {
      result[field] = ours;
    }
  }
  return result;
}
