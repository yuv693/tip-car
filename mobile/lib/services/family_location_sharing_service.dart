import 'dart:async';
import 'package:geolocator/geolocator.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Background-capable live family tracking. Android keeps a foreground
/// notification visible while location is being shared.
class TipCarFamilyLocationService {
  TipCarFamilyLocationService._();

  static StreamSubscription<Position>? _gps;
  static String? _shareId;

  static Future<void> start(String shareId) async {
    if (_shareId == shareId && _gps != null) return;
    await stopLocal();
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw Exception('Turn on GPS to share your live location.');
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      throw Exception('Allow location permission in Android settings.');
    }
    _shareId = shareId;
    final initial = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        timeLimit: Duration(seconds: 15),
      ),
    );
    await _publish(shareId, initial);
    _gps = Geolocator.getPositionStream(
      locationSettings: AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 15,
        intervalDuration: const Duration(seconds: 10),
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: 'Tip Car family location sharing',
          notificationText: 'Your live location is being shared with your chosen family contact.',
          notificationChannelName: 'Tip Car family safety',
          enableWakeLock: true,
          setOngoing: true,
        ),
      ),
    ).listen((position) {
      _publish(shareId, position);
    }, onError: (Object error) {
      // The foreground notification remains visible; the next GPS event can retry.
    });
  }

  static Future<void> _publish(String shareId, Position position) async {
    await Supabase.instance.client.rpc('update_family_location_share', params: {
      'p_share_id': shareId,
      'p_latitude': position.latitude,
      'p_longitude': position.longitude,
    });
  }

  static Future<void> stopLocal() async {
    await _gps?.cancel();
    _gps = null;
    _shareId = null;
  }

  static Future<void> stop(String shareId) async {
    await stopLocal();
    await Supabase.instance.client.rpc('stop_family_location_share', params: {
      'p_share_id': shareId,
    });
  }
}
