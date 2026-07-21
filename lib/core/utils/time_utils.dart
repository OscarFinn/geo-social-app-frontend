const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

String formatRelative(DateTime dateTime, {DateTime? now}) {
  final ref = now ?? DateTime.now();
  final diff = ref.difference(dateTime);

  if (diff.inSeconds < 60) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';

  final days = _calendarDayCount(dateTime, ref);
  if (days < 1) return '${diff.inHours}h ago';
  if (!_yearOrMoreHasPassed(dateTime, ref)) return '${days}d ago';
  return '${_fullYears(dateTime, ref)}y ago';
}

String formatAbsolute(DateTime dateTime) {
  final h = dateTime.hour.toString().padLeft(2, '0');
  final m = dateTime.minute.toString().padLeft(2, '0');
  return '${dateTime.day} ${_months[dateTime.month - 1]} ${dateTime.year} $h:$m';
}

// Pure calendar arithmetic — converts a date to a day number with no
// involvement of elapsed time, so DST and timezone offsets cannot affect it.
int _dayNumber(int year, int month, int day) {
  if (month <= 2) {
    year--;
    month += 12;
  }
  return 365 * year +
      year ~/ 4 -
      year ~/ 100 +
      year ~/ 400 +
      (153 * month + 2) ~/ 5 +
      day;
}

int _calendarDayCount(DateTime post, DateTime now) {
  final raw =
      _dayNumber(now.year, now.month, now.day) -
      _dayNumber(post.year, post.month, post.day);
  return _timeReached(post, now) ? raw : raw - 1;
}

bool _yearOrMoreHasPassed(DateTime post, DateTime now) {
  if (now.year < post.year + 1) return false;
  if (now.year > post.year + 1) return true;
  return _calendarPassed(post, now);
}

// Compares month → day → time, ignoring year.
bool _calendarPassed(DateTime post, DateTime now) {
  if (now.month != post.month) return now.month > post.month;
  if (now.day != post.day) return now.day > post.day;
  return _timeReached(post, now);
}

bool _timeReached(DateTime post, DateTime now) {
  if (now.hour != post.hour) return now.hour > post.hour;
  if (now.minute != post.minute) return now.minute > post.minute;
  return now.second >= post.second;
}

int _fullYears(DateTime post, DateTime now) {
  final years = now.year - post.year;
  return _calendarPassed(post, now) ? years : years - 1;
}
