/// Human label for a moment in the past.
///
/// Within two days it is a RELATIVE age ("just now", "19 minutes ago", "3 hours
/// ago", "yesterday"); older than that it becomes an absolute date ("Jun 26",
/// and with the year once it is not this year).
///
/// Extracted from the activity feed's label so the launcher hero and the feed
/// word time the same way — there were six near-identical formatters in the tree
/// and this is the one that spells the unit out.
library;

import '../services/i18n/core_i18n.dart';

const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// [now] is injectable so the boundaries can be tested without sleeping.
///
/// Said in the person's language (`common.ago.*`, `common.month.*`) once the
/// tables are loaded; the English words before that, so a line written
/// during boot (or in a test with no tables) still reads as a time.
String timeAgo(DateTime dt, {DateTime? now}) {
  final ref = now ?? DateTime.now();
  final diff = ref.difference(dt);
  final secs = diff.inSeconds;
  final say = CoreI18n.instance.ready;
  // Future-skew: the author's clock (or ours) is wrong. Don't say "in 3 hours".
  if (secs < -60) return say ? tr('common.ago.now') : 'now';
  // Under a minute, or "0 minutes ago" (seconds 45 to 59).
  if (secs < 60) return say ? tr('common.ago.just_now') : 'just now';
  final mins = diff.inMinutes;
  if (mins < 60) {
    return say
        ? trn('common.ago.minutes', mins)
        : '$mins minute${mins == 1 ? '' : 's'} ago';
  }
  final hours = diff.inHours;
  if (hours < 24) {
    return say
        ? trn('common.ago.hours', hours)
        : '$hours hour${hours == 1 ? '' : 's'} ago';
  }
  final days = diff.inDays;
  if (days < 2) return say ? tr('common.ago.yesterday') : 'yesterday';
  final sameYear = dt.year == ref.year;
  if (!say) {
    final mon = _months[dt.month - 1];
    return sameYear ? '$mon ${dt.day}' : '$mon ${dt.day} ${dt.year}';
  }
  return tr(sameYear ? 'common.ago.date' : 'common.ago.date_year', {
    'mon': tr('common.month.${dt.month}'),
    'day': dt.day,
    'year': dt.year,
  });
}
