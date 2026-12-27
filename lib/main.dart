import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

void main() => runApp(const OfflineSyncApp());

class TicketState {
  const TicketState({required this.total, required this.sold, required this.sales});
  final int total;
  final int sold;
  final List<String> sales;

  int get available => total - sold;

  Map<String, dynamic> toJson() => {
        'total': total,
        'sold': sold,
        'sales': sales,
      };

  factory TicketState.fromJson(Map<String, dynamic> json) => TicketState(
        total: (json['total'] as num?)?.toInt() ?? 0,
        sold: (json['sold'] as num?)?.toInt() ?? 0,
        sales: (json['sales'] as List<dynamic>? ?? const []).map((e) => e.toString()).toList(),
      );
}

class OfflineSyncApp extends StatelessWidget {
  const OfflineSyncApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Offline Ticket Sync',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF365CF5)),
          useMaterial3: true,
          scaffoldBackgroundColor: const Color(0xFFF6F7FB),
        ),
        home: const CounterHome(),
      );
}

class CounterHome extends StatefulWidget {
  const CounterHome({super.key});

  @override
  State<CounterHome> createState() => _CounterHomeState();
}

class _CounterHomeState extends State<CounterHome> {
  HttpServer? _server;
  WebSocketChannel? _channel;
  StreamSubscription? _subscription;
  final _ipController = TextEditingController();
  final _totalController = TextEditingController(text: '100');
  TicketState _state = const TicketState(total: 0, sold: 0, sales: []);
  String _status = 'Not connected';
  String? _hostAddress;
  bool _isHost = false;
  bool _busy = false;

  @override
  void dispose() {
    _subscription?.cancel();
    _channel?.sink.close();
    _server?.close(force: true);
    _ipController.dispose();
    _totalController.dispose();
    super.dispose();
  }

  Future<void> _saveState() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('ticket_state', jsonEncode(_state.toJson()));
  }

  Future<TicketState> _loadState() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('ticket_state');
    if (raw == null) return const TicketState(total: 0, sold: 0, sales: []);
    try {
      return TicketState.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return const TicketState(total: 0, sold: 0, sales: []);
    }
  }

  Future<void> _createCounter() async {
    final total = int.tryParse(_totalController.text.trim());
    if (total == null || total < 1) {
      _message('Enter a valid ticket quantity.');
      return;
    }
    setState(() {
      _busy = true;
      _status = 'Starting local counter…';
    });
    try {
      await _server?.close(force: true);
      _state = TicketState(total: total, sold: 0, sales: []);
      await _saveState();
      _server = await HttpServer.bind(InternetAddress.anyIPv4, 4040, shared: true);
      final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
      String? address;
      for (final interface in interfaces) {
        for (final addr in interface.addresses) {
          if (!addr.isLoopback && addr.address.startsWith('192.168.') ||
              (!addr.isLoopback && addr.address.startsWith('10.')) ||
              (!addr.isLoopback && RegExp(r'^172\\.(1[6-9]|2[0-9]|3[0-1])\\.').hasMatch(addr.address))) {
            address = addr.address;
            break;
          }
        }
        if (address != null) break;
      }
      if (address == null && interfaces.isNotEmpty && interfaces.first.addresses.isNotEmpty) {
        address = interfaces.first.addresses.first.address;
      }
      _hostAddress = address;
      _isHost = true;
      _server!.listen(_handleRequest);
      if (mounted) {
        setState(() {
          _status = address == null ? 'Counter running; find device IP in Wi-Fi settings' : 'Hosting on $address:4040';
          _busy = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() { _status = 'Could not start: $e'; _busy = false; });
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    if (request.uri.path != '/ws' || !WebSocketTransformer.isUpgradeRequest(request)) {
      request.response
        ..statusCode = HttpStatus.notFound
        ..write('Offline Ticket Sync')
        ..close();
      return;
    }
    final socket = await WebSocketTransformer.upgrade(request);
    socket.add(jsonEncode({'type': 'state', 'state': _state.toJson()}));
    socket.listen((raw) async {
      try {
        final message = jsonDecode(raw as String) as Map<String, dynamic>;
        if (message['type'] == 'sell') {
          // All sales are processed sequentially by the host event loop.
          if (_state.available > 0) {
            final saleId = DateTime.now().toIso8601String();
            _state = TicketState(
              total: _state.total,
              sold: _state.sold + 1,
              sales: [saleId, ..._state.sales].take(20).toList(),
            );
            await _saveState();
            _broadcastState();
          } else {
            socket.add(jsonEncode({'type': 'error', 'message': 'No tickets available.'}));
          }
        }
      } catch (_) {
        socket.add(jsonEncode({'type': 'error', 'message': 'Invalid request.'}));
      }
    }, onDone: () {});
  }

  final List<WebSocket> _clients = [];

  void _broadcastState() {
    final payload = jsonEncode({'type': 'state', 'state': _state.toJson()});
    for (final client in List<WebSocket>.from(_clients)) {
      if (client.readyState == WebSocket.open) client.add(payload);
    }
    if (mounted) setState(() {});
  }

  Future<void> _joinCounter() async {
    final ip = _ipController.text.trim();
    if (ip.isEmpty) {
      _message('Enter the host device IP address.');
      return;
    }
    setState(() { _busy = true; _status = 'Connecting…'; });
    try {
      await _subscription?.cancel();
      await _channel?.sink.close();
      final channel = WebSocketChannel.connect(Uri.parse('ws://$ip:4040/ws'));
      _channel = channel;
      await channel.ready.timeout(const Duration(seconds: 8));
      _subscription = channel.stream.listen((raw) {
        final message = jsonDecode(raw as String) as Map<String, dynamic>;
        if (message['type'] == 'state') {
          final next = TicketState.fromJson(message['state'] as Map<String, dynamic>);
          if (mounted) setState(() { _state = next; _status = 'Connected to $ip'; _busy = false; });
        } else if (message['type'] == 'error') {
          _message(message['message'].toString());
        }
      }, onError: (Object error) {
        if (mounted) setState(() { _status = 'Connection lost'; _busy = false; });
      }, onDone: () {
        if (mounted) setState(() { _status = 'Disconnected'; });
      });
      if (mounted) setState(() { _isHost = false; _status = 'Connected to $ip'; _busy = false; });
    } catch (e) {
      if (mounted) setState(() { _status = 'Connection failed. Check Wi-Fi and IP.'; _busy = false; });
    }
  }

  void _sellTicket() {
    if (_state.available <= 0) {
      _message('No tickets available.');
      return;
    }
    if (_isHost) {
      // Host is the authority; the next broadcast updates every connected seller.
      _state = TicketState(
        total: _state.total,
        sold: _state.sold + 1,
        sales: [DateTime.now().toIso8601String(), ..._state.sales].take(20).toList(),
      );
      _saveState();
      _broadcastState();
    } else {
      _channel?.sink.add(jsonEncode({'type': 'sell'}));
    }
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Offline Ticket Sync', style: TextStyle(fontWeight: FontWeight.w700)),
        centerTitle: false,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            _connectionCard(),
            const SizedBox(height: 18),
            Row(children: [
              Expanded(child: _statCard('Available', _state.available, const Color(0xFF16865B))),
              const SizedBox(width: 12),
              Expanded(child: _statCard('Sold', _state.sold, const Color(0xFF365CF5))),
            ]),
            const SizedBox(height: 18),
            SizedBox(
              height: 56,
              child: FilledButton.icon(
                onPressed: _state.available > 0 && (_isHost || _channel != null) ? _sellTicket : null,
                icon: const Icon(Icons.confirmation_number_outlined),
                label: const Text('Sell 1 ticket', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              ),
            ),
            const SizedBox(height: 22),
            const Text('Recent activity', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 10),
            if (_state.sales.isEmpty)
              const Card(child: Padding(padding: EdgeInsets.all(18), child: Text('No tickets sold yet.')))
            else
              ..._state.sales.take(8).map((sale) => Card(
                    child: ListTile(
                      leading: const CircleAvatar(child: Icon(Icons.check)),
                      title: const Text('1 ticket sold'),
                      subtitle: Text(_formatTime(sale)),
                    ),
                  )),
          ],
        ),
      ),
    );
  }

  Widget _connectionCard() => Card(
        elevation: 0,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Connect sellers', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Row(children: [
              Icon(_isHost ? Icons.wifi_tethering : Icons.wifi, size: 18, color: Colors.green),
              const SizedBox(width: 8),
              Expanded(child: Text(_status, style: const TextStyle(fontSize: 13))),
            ]),
            if (_hostAddress != null && _isHost) ...[
              const SizedBox(height: 12),
              SelectableText('Host IP: $_hostAddress:4040', style: const TextStyle(fontWeight: FontWeight.w700)),
              const Text('Enter this address on the second device.', style: TextStyle(color: Colors.black54, fontSize: 12)),
            ],
            const SizedBox(height: 14),
            TextField(
              controller: _totalController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Total tickets (host only)', border: OutlineInputBorder(), isDense: true),
            ),
            const SizedBox(height: 10),
            SizedBox(width: double.infinity, child: OutlinedButton(
              onPressed: _busy ? null : _createCounter,
              child: const Text('Create counter on this device'),
            )),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 10),
              child: Divider(),
            ),
            TextField(
              controller: _ipController,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(labelText: 'Host IP address', hintText: '192.168.1.10', border: OutlineInputBorder(), isDense: true),
            ),
            const SizedBox(height: 10),
            SizedBox(width: double.infinity, child: FilledButton.tonal(
              onPressed: _busy ? null : _joinCounter,
              child: const Text('Join existing counter'),
            )),
            const SizedBox(height: 4),
            const Text('Both devices must be on the same Wi-Fi. Keep the host app open.', style: TextStyle(color: Colors.black54, fontSize: 12)),
          ]),
        ),
      );

  Widget _statCard(String label, int value, Color color) => Card(
        elevation: 0,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: const TextStyle(color: Colors.black54)),
            const SizedBox(height: 8),
            Text('$value', style: TextStyle(fontSize: 32, fontWeight: FontWeight.w800, color: color)),
          ]),
        ),
      );

  String _formatTime(String value) {
    final date = DateTime.tryParse(value)?.toLocal();
    if (date == null) return value;
    final hour = date.hour % 12 == 0 ? 12 : date.hour % 12;
    final minute = date.minute.toString().padLeft(2, '0');
    return '${date.day}/${date.month}/${date.year} • $hour:$minute ${date.hour >= 12 ? 'PM' : 'AM'}';
  }
}
