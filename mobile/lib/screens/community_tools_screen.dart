import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/family_location_sharing_service.dart';

class CommunityToolsScreen extends StatefulWidget {
  const CommunityToolsScreen({super.key});

  @override
  State<CommunityToolsScreen> createState() => _CommunityToolsScreenState();
}

class _CommunityToolsScreenState extends State<CommunityToolsScreen> {
  final _db = Supabase.instance.client;
  final _familyPhone = TextEditingController();
  final _lostItem = TextEditingController();
  bool _loading = true;
  bool _busy = false;
  String _message = '';
  String _referralCode = '';
  String? _activeFamilyShareId;
  String _activeFamilyShareLink = '';
  List<Map<String, dynamic>> _bookings = [];
  List<Map<String, dynamic>> _lostReports = [];
  List<Map<String, dynamic>> _earnings = [];

  String get _userId => _db.auth.currentUser!.id;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final user = _db.auth.currentUser;
      if (user == null) throw Exception('Please sign in first.');
      final code = await _db.from('referral_codes').select('code')
          .eq('user_id', user.id).maybeSingle();
      final bookings = await _db.from('bookings')
          .select('id,created_at,ride_id,passenger_id,seats,total_amount,status,r:rides!inner(driver_id,origin,destination,departure_at)')
          .or('passenger_id.eq.${user.id},r.driver_id.eq.${user.id}')
          .order('created_at', ascending: false).limit(50);
      final reports = await _db.from('lost_found_reports')
          .select('id,booking_id,item_description,status,created_at')
          .order('created_at', ascending: false).limit(30);
      final commissionRows = await _db.from('driver_commissions')
          .select('amount,status,booking_id,created_at')
          .eq('driver_id', user.id).order('created_at', ascending: false).limit(200);
      if (!mounted) return;
      setState(() {
        _referralCode = code?['code']?.toString() ?? '';
        _bookings = List<Map<String, dynamic>>.from(bookings);
        _lostReports = List<Map<String, dynamic>>.from(reports);
        _earnings = List<Map<String, dynamic>>.from(commissionRows);
      });
    } catch (e) {
      if (mounted) setState(() => _message = 'Could not load tools: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _createReferral() async {
    setState(() { _busy = true; _message = ''; });
    try {
      final random = Random.secure();
      const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
      final code = List.generate(8, (_) => chars[random.nextInt(chars.length)]).join();
      await _db.from('referral_codes').upsert({'user_id': _userId, 'code': code});
      if (mounted) setState(() { _referralCode = code; _message = 'Referral code created. Share it with friends.'; });
    } catch (e) {
      if (mounted) setState(() => _message = 'Referral code could not be created: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _shareFamilyLocation() async {
    final phone = _familyPhone.text.trim().replaceAll(RegExp(r'[^0-9+]'), '');
    if (phone.replaceAll(RegExp(r'[^0-9]'), '').length < 10) {
      setState(() => _message = 'Enter a valid family mobile number.');
      return;
    }
    setState(() { _busy = true; _message = ''; });
    String? createdShareId;
    try {
      const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
      final random = Random.secure();
      final token = List.generate(48, (_) => chars[random.nextInt(chars.length)]).join();
      final result = await _db.rpc('create_family_location_share', params: {'p_token': token});
      createdShareId = result.toString();
      await TipCarFamilyLocationService.start(createdShareId);
      final link = 'https://yuv693.github.io/tip-car/?track=1&token=${Uri.encodeComponent(token)}';
      final uri = Uri(scheme: 'sms', path: phone, queryParameters: {
        'body': 'Live Tip Car location (available for up to 24 hours): $link',
      });
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        throw Exception('SMS app could not be opened. Share link: $link');
      }
      if (mounted) setState(() {
        _activeFamilyShareId = createdShareId;
        _activeFamilyShareLink = link;
        _message = 'Live family tracking is active for up to 24 hours. Review and send the SMS link. Android shows a location-sharing notification.';
      });
    } catch (e) {
      if (createdShareId != null) {
        try { await _db.rpc('stop_family_location_share', params: {'p_share_id': createdShareId}); } catch (_) {}
        await TipCarFamilyLocationService.stopLocal();
      }
      if (mounted) setState(() => _message = 'Live family sharing could not start: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stopFamilyLocation() async {
    final id = _activeFamilyShareId;
    if (id == null) return;
    setState(() { _busy = true; _message = ''; });
    try {
      await TipCarFamilyLocationService.stop(id);
      if (mounted) setState(() {
        _activeFamilyShareId = null;
        _activeFamilyShareLink = '';
        _message = 'Family live location sharing stopped.';
      });
    } catch (e) {
      if (mounted) setState(() => _message = 'Could not stop sharing: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rateBooking(Map<String, dynamic> booking) async {
    final ride = Map<String, dynamic>.from(booking['r'] as Map);
    final passengerId = booking['passenger_id'].toString();
    final driverId = ride['driver_id'].toString();
    final otherUser = passengerId == _userId ? driverId : passengerId;
    var stars = 5;
    final comment = TextEditingController();
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setDialog) => AlertDialog(
        title: const Text('Rate your ride'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('How was your experience?'),
          const SizedBox(height: 10),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: List.generate(5, (i) => IconButton(
            onPressed: () => setDialog(() => stars = i + 1),
            icon: Icon(i < stars ? Icons.star : Icons.star_border, color: Colors.amber, size: 30),
          ))),
          TextField(controller: comment, maxLength: 500, decoration: const InputDecoration(labelText: 'Comment (optional)')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Submit rating')),
        ],
      )),
    );
    if (accepted != true) { comment.dispose(); return; }
    try {
      await _db.from('ride_ratings').insert({
        'booking_id': booking['id'], 'from_user': _userId, 'to_user': otherUser,
        'stars': stars, 'comment': comment.text.trim(),
      });
      if (mounted) setState(() => _message = 'Thank you. Your ride rating was saved.');
    } catch (e) {
      if (mounted) setState(() => _message = 'Rating could not be saved (you may have already rated): $e');
    } finally {
      comment.dispose();
    }
  }

  Future<void> _reportLostItem(Map<String, dynamic> booking) async {
    _lostItem.clear();
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Lost & found report'),
        content: TextField(
          controller: _lostItem, maxLength: 500, maxLines: 3,
          decoration: const InputDecoration(labelText: 'Describe the missing item', hintText: 'e.g. black wallet on back seat'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Submit report')),
        ],
      ),
    );
    if (accepted != true) return;
    if (_lostItem.text.trim().length < 3) {
      setState(() => _message = 'Please describe the item.');
      return;
    }
    try {
      await _db.from('lost_found_reports').insert({
        'booking_id': booking['id'], 'reporter_id': _userId,
        'item_description': _lostItem.text.trim(),
      });
      await _load();
      if (mounted) setState(() => _message = 'Lost item report saved against this booking.');
    } catch (e) {
      if (mounted) setState(() => _message = 'Could not save lost item report: $e');
    }
  }

  @override
  void dispose() {
    _familyPhone.dispose();
    _lostItem.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final totalCommission = _earnings.fold<double>(0, (sum, row) => sum + (double.tryParse(row['amount']?.toString() ?? '') ?? 0));
    final activeCommission = _earnings.where((row) => row['status']?.toString() != 'reversed')
        .fold<double>(0, (sum, row) => sum + (double.tryParse(row['amount']?.toString() ?? '') ?? 0));
    final driverBookedValue = _bookings.where((b) => b['r'] is Map && (b['r'] as Map)['driver_id']?.toString() == _userId)
        .fold<double>(0, (sum, b) => sum + (double.tryParse(b['total_amount']?.toString() ?? '') ?? 0));
    return Scaffold(
      appBar: AppBar(title: const Text('Tip Car — More Features')),
      body: _loading ? const Center(child: CircularProgressIndicator()) : RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: const EdgeInsets.all(16), children: [
          _section('Family live safety tracking', Icons.shield_outlined, [
            const Text('Create a private live-location link for your family. It updates while GPS and mobile data are on, expires after 24 hours, and can be stopped anytime.'),
            const SizedBox(height: 10),
            TextField(controller: _familyPhone, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Family mobile number')),
            const SizedBox(height: 8),
            if (_activeFamilyShareId == null)
              FilledButton.icon(onPressed: _busy ? null : _shareFamilyLocation, icon: const Icon(Icons.location_on), label: const Text('Start live family sharing'))
            else ...[
              SelectableText(_activeFamilyShareLink),
              FilledButton.icon(onPressed: _busy ? null : () => Clipboard.setData(ClipboardData(text: _activeFamilyShareLink)), icon: const Icon(Icons.copy), label: const Text('Copy tracking link')),
              OutlinedButton.icon(onPressed: _busy ? null : _stopFamilyLocation, icon: const Icon(Icons.stop_circle_outlined), label: const Text('Stop live sharing')),
            ],
          ]),
          _section('Driver booking value & commission', Icons.account_balance_wallet_outlined, [
            Text('Booked fare value (all booking statuses): ₹${driverBookedValue.toStringAsFixed(2)}', style: const TextStyle(fontWeight: FontWeight.w700)),
            Text('Commission records: ${_earnings.length}', style: const TextStyle(fontWeight: FontWeight.w700)),
            Text('Recorded commission total: ₹${totalCommission.toStringAsFixed(2)}'),
            Text('Net after reversed entries: ₹${activeCommission.toStringAsFixed(2)}'),
            const Text('Booked fare value is not confirmed cash income. Commission figures come from saved commission records; Tip Car does not process driver payouts.', style: TextStyle(fontSize: 12, color: Colors.blueGrey)),
          ]),
          _section('Referral code', Icons.card_giftcard_outlined, [
            if (_referralCode.isNotEmpty) SelectableText(_referralCode, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w900, letterSpacing: 2)),
            const Text('Referral tracking code only. No cash reward is promised or paid by this feature.'),
            const SizedBox(height: 8),
            if (_referralCode.isNotEmpty)
              OutlinedButton.icon(
                onPressed: () => Clipboard.setData(ClipboardData(text: _referralCode)),
                icon: const Icon(Icons.copy),
                label: const Text('Copy referral code'),
              ),
            OutlinedButton.icon(onPressed: _busy ? null : _createReferral, icon: const Icon(Icons.add_link), label: Text(_referralCode.isEmpty ? 'Create my referral code' : 'Create a new code')),
          ]),
          _section('My bookings — rate & lost property', Icons.receipt_long_outlined, [
            if (_bookings.isEmpty) const Text('No bookings found yet.'),
            ..._bookings.map((b) {
              final ride = b['r'] is Map ? Map<String, dynamic>.from(b['r'] as Map) : <String, dynamic>{};
              final route = '${ride['origin'] ?? 'Pickup'} → ${ride['destination'] ?? 'Destination'}';
              return Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(route, style: const TextStyle(fontWeight: FontWeight.w800)),
                Text('Booking: ${b['id']}'),
                Text('Status: ${b['status']} · ₹${b['total_amount']}'),
                Wrap(spacing: 8, children: [
                  if (b['status']?.toString() == 'completed')
                    TextButton.icon(onPressed: () => _rateBooking(b), icon: const Icon(Icons.star_outline), label: const Text('Rate ride')),
                  if (b['status']?.toString() == 'confirmed' || b['status']?.toString() == 'completed')
                    TextButton.icon(onPressed: () => _reportLostItem(b), icon: const Icon(Icons.search), label: const Text('Lost item')),
                ]),
              ])));
            }),
          ]),
          _section('My lost & found reports', Icons.find_in_page_outlined, [
            if (_lostReports.isEmpty) const Text('No lost item reports yet.'),
            ..._lostReports.map((r) => ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(r['item_description'].toString()),
              subtitle: Text('Booking ${r['booking_id']} · ${r['status']}'),
            )),
          ]),
          if (_message.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Text(_message, style: const TextStyle(color: Colors.blueGrey))),
        ]),
      ),
    );
  }

  Widget _section(String title, IconData icon, List<Widget> children) => Card(
    margin: const EdgeInsets.only(bottom: 14),
    child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [Icon(icon, color: const Color(0xff15b5b3)), const SizedBox(width: 8), Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16)))]),
      const SizedBox(height: 12),
      ...children,
    ])),
  );
}
