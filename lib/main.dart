import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;

void main() {
  runApp(const NtfyApp());
}

class NtfyApp extends StatelessWidget {
  const NtfyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ntfy Listener',
      theme: ThemeData(
        colorSchemeSeed: Colors.teal,
        useMaterial3: true,
      ),
      home: const NtfyHomePage(),
    );
  }
}

class NtfyMessage {
  final String id;
  final DateTime time;
  final String? title;
  final String message;

  NtfyMessage({
    required this.id,
    required this.time,
    required this.message,
    this.title,
  });
}

class NtfyHomePage extends StatefulWidget {
  const NtfyHomePage({super.key});

  @override
  State<NtfyHomePage> createState() => _NtfyHomePageState();
}

class _NtfyHomePageState extends State<NtfyHomePage> {
  final _serverController = TextEditingController(text: 'https://ntfy.sh');
  final _topicController = TextEditingController(text: 'test-ntfy');
  final _tokenController = TextEditingController();

  final List<NtfyMessage> _messages = [];
  final FlutterLocalNotificationsPlugin _notificationsPlugin =
      FlutterLocalNotificationsPlugin();

  http.Client? _streamClient;
  StreamSubscription<String>? _streamSub;
  String _connectionStatus = 'Disconnected';
  bool _notificationsReady = false;
  int _nextNotificationId = 0;

  bool get _isConnected =>
      _connectionStatus == 'Connected' || _connectionStatus == 'Connecting...';

  @override
  void initState() {
    super.initState();
    _initNotifications();
  }

  Future<void> _initNotifications() async {
    if (kIsWeb) return;
    try {
      const settings = InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        iOS: DarwinInitializationSettings(),
        macOS: DarwinInitializationSettings(),
        linux: LinuxInitializationSettings(
          defaultActionName: 'Open notification',
        ),
        windows: WindowsInitializationSettings(
          appName: 'ntfy_app',
          appUserModelId: 'com.example.ntfy_app',
          guid: 'd49b0314-ee7a-4626-bf79-97cdb8a991bb',
        ),
      );
      await _notificationsPlugin.initialize(settings);
      await _notificationsPlugin
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
      _notificationsReady = true;
    } catch (_) {
      // Abaikan jika platform/test environment tidak mendukung plugin notifikasi
    }
  }

  Future<void> _showLocalNotification(NtfyMessage msg) async {
    if (!_notificationsReady) return;
    try {
      const details = NotificationDetails(
        android: AndroidNotificationDetails(
          'ntfy_messages',
          'ntfy Messages',
          channelDescription: 'Notifikasi pesan masuk dari server ntfy',
          importance: Importance.max,
          priority: Priority.high,
        ),
        iOS: DarwinNotificationDetails(),
        macOS: DarwinNotificationDetails(),
        linux: LinuxNotificationDetails(),
        windows: WindowsNotificationDetails(),
      );
      final title = msg.title?.isNotEmpty == true
          ? msg.title!
          : 'ntfy: ${_topicController.text.trim()}';
      await _notificationsPlugin.show(
        _nextNotificationId++,
        title,
        msg.message,
        details,
      );
    } catch (_) {
      // Jangan gagalkan UI jika notifikasi lokal gagal ditampilkan
    }
  }

  @override
  void dispose() {
    _disconnect(keepStatus: true);
    _serverController.dispose();
    _topicController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  Uri? _buildTopicUri({String suffix = ''}) {
    final base = _serverController.text.trim().replaceAll(RegExp(r'/+$'), '');
    final topic = _topicController.text.trim().replaceAll(RegExp(r'^/+'), '');
    if (base.isEmpty || topic.isEmpty) return null;
    return Uri.tryParse('$base/$topic$suffix');
  }

  Map<String, String> _authHeaders() {
    final token = _tokenController.text.trim();
    if (token.isEmpty) return {};
    return {'Authorization': 'Bearer $token'};
  }

  Future<void> _toggleSubscribe() async {
    if (_isConnected) {
      _disconnect();
      return;
    }

    final uri = _buildTopicUri(suffix: '/json');
    if (uri == null) {
      setState(() => _connectionStatus = 'Server URL / Topic tidak valid');
      return;
    }

    setState(() => _connectionStatus = 'Connecting...');

    final client = http.Client();
    _streamClient = client;

    try {
      final request = http.Request('GET', uri);
      request.headers.addAll(_authHeaders());

      final response = await client.send(request);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        if (mounted) {
          setState(
            () => _connectionStatus = 'Error HTTP ${response.statusCode}',
          );
        }
        client.close();
        _streamClient = null;
        return;
      }

      if (mounted) {
        setState(() => _connectionStatus = 'Connected');
      }

      _streamSub = response.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
        _handleStreamLine,
        onError: (Object error) {
          if (mounted) {
            setState(() => _connectionStatus = 'Error: $error');
          }
          _disconnect(keepStatus: true);
        },
        onDone: () {
          if (mounted) {
            setState(() => _connectionStatus = 'Disconnected');
          }
          _disconnect(keepStatus: true);
        },
      );
    } catch (e) {
      if (mounted) {
        setState(() => _connectionStatus = 'Error: $e');
      }
      _disconnect(keepStatus: true);
    }
  }

  void _handleStreamLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return;

    try {
      final data = jsonDecode(trimmed);
      if (data is! Map<String, dynamic>) return;
      if (data['event'] != 'message') return;

      final timestampSec = data['time'] as int?;
      final time = timestampSec != null
          ? DateTime.fromMillisecondsSinceEpoch(timestampSec * 1000)
          : DateTime.now();

      final msg = NtfyMessage(
        id: (data['id'] ?? '').toString(),
        time: time,
        title: data['title'] as String?,
        message: (data['message'] ?? '').toString(),
      );

      if (mounted) {
        setState(() => _messages.insert(0, msg));
        _showLocalNotification(msg);
      }
    } catch (_) {
      // Abaikan baris non-JSON atau heartbeat yang tidak valid
    }
  }

  void _disconnect({bool keepStatus = false}) {
    _streamSub?.cancel();
    _streamSub = null;
    _streamClient?.close();
    _streamClient = null;
    if (!keepStatus && mounted) {
      setState(() => _connectionStatus = 'Disconnected');
    }
  }

  String _formatTime(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    final s = dt.second.toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('ntfy Listener'),
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _serverController,
              decoration: const InputDecoration(
                labelText: 'Server URL',
                hintText: 'https://ntfy.sh',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _topicController,
                    decoration: const InputDecoration(
                      labelText: 'Topic',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _tokenController,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Bearer Token (opsional)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            const Divider(height: 24),
            Row(
              children: [
                const Text(
                  'Subscribe',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _connectionStatus,
                    style: TextStyle(
                      fontSize: 13,
                      color: _connectionStatus == 'Connected'
                          ? Colors.green
                          : Colors.grey[700],
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                OutlinedButton(
                  onPressed: _toggleSubscribe,
                  child: Text(_isConnected ? 'Disconnect' : 'Subscribe'),
                ),
                const SizedBox(width: 6),
                IconButton(
                  tooltip: 'Clear messages',
                  onPressed: _messages.isEmpty
                      ? null
                      : () => setState(() => _messages.clear()),
                  icon: const Icon(Icons.delete_outline),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(
              child: _messages.isEmpty
                  ? const Center(
                      child: Text(
                        'Belum ada pesan masuk.\nKlik Subscribe lalu kirim pesan.',
                        textAlign: TextAlign.center,
                      ),
                    )
                  : ListView.separated(
                      itemCount: _messages.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final msg = _messages[index];
                        return ListTile(
                          dense: true,
                          title: Text(
                            msg.title?.isNotEmpty == true
                                ? msg.title!
                                : '(tanpa judul)',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(msg.message),
                          trailing: Text(
                            _formatTime(msg.time),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
