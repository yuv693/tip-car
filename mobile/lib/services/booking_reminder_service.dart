import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

class TipCarBookingReminderService {
  TipCarBookingReminderService._();

  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  static bool _initialized = false;

  static Future<void> initialize() async {
    if (_initialized) return;
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('Asia/Kolkata'));
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    const settings = InitializationSettings(android: android);
    await _plugin.initialize(settings);
    await _plugin
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();
    _initialized = true;
  }

  static int _id(String bookingId, int offset) {
    final compact = bookingId.replaceAll('-', '');
    final prefix = compact.length >= 7 ? compact.substring(0, 7) : compact;
    return int.parse(prefix, radix: 16) + offset;
  }

  static Future<void> syncBooking({
    required String bookingId,
    required String route,
    required DateTime departure,
    required bool confirmed,
  }) async {
    await initialize();
    final firstId = _id(bookingId, 1);
    final secondId = _id(bookingId, 2);
    if (!confirmed) {
      await _plugin.cancel(id: firstId);
      await _plugin.cancel(id: secondId);
      return;
    }
    final localDeparture = departure.toLocal();
    final reminders = <({int id, DateTime time, String title})>[
      (id: firstId, time: localDeparture.subtract(const Duration(hours: 2)), title: 'Your Tip Car ride is in 2 hours'),
      (id: secondId, time: localDeparture.subtract(const Duration(minutes: 30)), title: 'Your Tip Car ride starts in 30 minutes'),
    ];
    for (final reminder in reminders) {
      if (!reminder.time.isAfter(DateTime.now())) {
        await _plugin.cancel(id: reminder.id);
        continue;
      }
      await _plugin.zonedSchedule(
        reminder.id,
        reminder.title,
        route,
        tz.TZDateTime.from(reminder.time, tz.local),
        const NotificationDetails(
          android: AndroidNotificationDetails(
            'tip_car_booking_reminders',
            'Tip Car booking reminders',
            channelDescription: 'Reminders before your confirmed Tip Car journey.',
            importance: Importance.high,
            priority: Priority.high,
          ),
        ),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        payload: bookingId,
      );
    }
  }

  static Future<void> cancelBooking(String bookingId) async {
    await initialize();
    await _plugin.cancel(id: _id(bookingId, 1));
    await _plugin.cancel(id: _id(bookingId, 2));
  }
}
