/// The restaurant runs on Spain time (CET/CEST), whatever the phone is set to.
/// Results are UTC-flagged [DateTime]s whose fields hold Spain wall-clock
/// values: use them to show or compare dates, not as moments in time.
DateTime toSpain(DateTime time) {
  final utc = time.toUtc();
  DateTime lastSunday(int month) {
    final last = DateTime.utc(utc.year, month + 1, 0);
    // EU clocks change at 01:00 UTC.
    return DateTime.utc(utc.year, month, last.day - last.weekday % 7, 1);
  }

  final summer = !utc.isBefore(lastSunday(3)) && utc.isBefore(lastSunday(10));
  return utc.add(Duration(hours: summer ? 2 : 1));
}

/// 'YYYY-MM-DD' in Spain, the form the server's date filters take.
String spainDate(DateTime time) => toSpain(time).toIso8601String().substring(0, 10);
