import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _ownerInk = Color(0xff090f20);
const _ownerPanel = Color(0xff141e34);
const _ownerMuted = Color(0xff9aa8c2);

class DriverPayoutScreen extends StatefulWidget {
  const DriverPayoutScreen({super.key});

  @override
  State<DriverPayoutScreen> createState() => _DriverPayoutScreenState();
}

class _DriverPayoutScreenState extends State<DriverPayoutScreen> {
  final db = Supabase.instance.client;
  bool loading = true;
  String error = '';
  List<Map<String, dynamic>> requests = [];
  Map<String, Map<String, dynamic>> drivers = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() { loading = true; error = ''; });
    try {
      final rows = List<Map<String, dynamic>>.from(await db
          .from('driver_payout_requests')
          .select('id,driver_id,amount,payout_destination,status,requested_at,payment_reference,rejection_reason')
          .order('requested_at', ascending: false)
          .limit(100));
      final ids = rows.map((r) => r['driver_id'].toString()).toSet().toList();
      final profiles = ids.isEmpty ? <Map<String, dynamic>>[] :
          List<Map<String, dynamic>>.from(await db.from('profiles')
              .select('id,full_name,phone').inFilter('id', ids));
      if (!mounted) return;
      setState(() {
        requests = rows;
        drivers = {for (final p in profiles) p['id'].toString(): p};
      });
    } catch (e) {
      if (mounted) setState(() => error = 'Could not load payout requests: $e');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> _process(Map<String, dynamic> request, String action) async {
    final reference = TextEditingController();
    final reason = TextEditingController();
    final isPaid = action == 'paid';
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _ownerPanel,
        title: Text(isPaid ? 'Confirm payout sent' : 'Reject payout request'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('₹${request['amount']} to ${request['payout_destination']}'),
          const SizedBox(height: 12),
          TextField(
            controller: isPaid ? reference : reason,
            decoration: InputDecoration(
              labelText: isPaid ? 'UPI UTR / transaction reference' : 'Reason for rejection',
            ),
          ),
          if (isPaid) const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Only confirm after the actual UPI transfer is complete.', style: TextStyle(color: Colors.orangeAccent, fontSize: 12)),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(isPaid ? 'Confirm paid' : 'Reject request')),
        ],
      ),
    );
    if (accepted != true) {
      reference.dispose();
      reason.dispose();
      return;
    }
    try {
      await db.rpc('admin_process_driver_payout', params: {
        'p_request_id': request['id'],
        'p_action': action,
        'p_payment_reference': isPaid ? reference.text.trim() : null,
        'p_rejection_reason': isPaid ? null : reason.text.trim(),
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(isPaid ? 'Payout marked paid.' : 'Request rejected; balance returned to driver.'),
        ));
      }
      await _load();
    } catch (e) {
      if (mounted) setState(() => error = 'Payout update failed: $e');
    } finally {
      reference.dispose();
      reason.dispose();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: _ownerInk,
    appBar: AppBar(
      backgroundColor: _ownerInk,
      foregroundColor: Colors.white,
      title: const Text('Driver payouts'),
      actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh_rounded))],
    ),
    body: loading ? const Center(child: CircularProgressIndicator()) :
      ListView(padding: const EdgeInsets.all(16), children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: const Color(0xff3c2d17), borderRadius: BorderRadius.circular(14)),
          child: const Text('Manual settlement only: send the UPI transfer outside Tip Car first. Enter the genuine UTR only after the transfer succeeds. This panel does not initiate bank transfers.', style: TextStyle(color: Color(0xffffdca3), height: 1.4)),
        ),
        if (error.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: Text(error, style: const TextStyle(color: Colors.redAccent))),
        if (requests.isEmpty) const Padding(
          padding: EdgeInsets.all(30),
          child: Text('No payout requests yet.', textAlign: TextAlign.center, style: TextStyle(color: _ownerMuted)),
        ),
        ...requests.map((r) {
          final d = drivers[r['driver_id']?.toString()] ?? {};
          final status = r['status']?.toString() ?? 'pending';
          final statusColor = status == 'paid' ? const Color(0xff53d9ad) : (status == 'rejected' ? Colors.redAccent : Colors.orangeAccent);
          return Card(
            color: _ownerPanel,
            child: Padding(
              padding: const EdgeInsets.all(15),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text(d['full_name']?.toString() ?? 'Driver', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
                  Text('₹${r['amount']}', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
                ]),
                const SizedBox(height: 5),
                Text('${d['phone'] ?? r['driver_id']} · UPI: ${r['payout_destination']}', style: const TextStyle(color: _ownerMuted)),
                Text('Requested: ${r['requested_at']}', style: const TextStyle(color: _ownerMuted, fontSize: 11)),
                const SizedBox(height: 8),
                Text('Status: ${status.toUpperCase()}', style: TextStyle(color: statusColor, fontWeight: FontWeight.w800)),
                if (r['payment_reference'] != null) Text('UTR: ${r['payment_reference']}', style: const TextStyle(color: _ownerMuted)),
                if (r['rejection_reason'] != null) Text('Reason: ${r['rejection_reason']}', style: const TextStyle(color: _ownerMuted)),
                if (status == 'pending') ...[
                  const SizedBox(height: 12),
                  Wrap(spacing: 8, children: [
                    FilledButton.icon(onPressed: () => _process(r, 'paid'), icon: const Icon(Icons.check_circle_outline), label: const Text('Mark paid')),
                    OutlinedButton.icon(onPressed: () => _process(r, 'rejected'), icon: const Icon(Icons.close), label: const Text('Reject')),
                  ]),
                ],
              ]),
            ),
          );
        }),
      ]),
  );
}
