import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

const _prefServerKey = 'ntfy_server_url';
const _prefTopicKey = 'ntfy_topic';
const _prefTokenKey = 'ntfy_token';

bool get _isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

String? extractNtfyImageUrl(Map<String, dynamic> data) {
  final attachment = data['attachment'];
  if (attachment is Map<String, dynamic>) {
    final url = attachment['url'] as String?;
    final type = (attachment['type'] ?? '').toString().toLowerCase();
    final name = (attachment['name'] ?? '').toString();
    if (url != null && url.isNotEmpty) {
      if (type.isNotEmpty) {
        return type.startsWith('image/') ? url : null;
      }
      final hasImageExt = RegExp(
        r'\.(png|jpe?g|gif|webp)(\?.*)?$',
        caseSensitive: false,
      );
      if (hasImageExt.hasMatch(url) || hasImageExt.hasMatch(name) || name.isEmpty) {
        return url;
      }
    }
  }
  return null;
}

NtfyMessage parseNtfyMessage(Map<String, dynamic> data) {
  final rawTime = data['time'];
  final timestampSec = rawTime is int ? rawTime : int.tryParse(rawTime?.toString() ?? '');
  final time = timestampSec != null
      ? DateTime.fromMillisecondsSinceEpoch(timestampSec * 1000)
      : DateTime.now();

  final actions = <NtfyAction>[];
  final rawActions = data['actions'];
  if (rawActions is List) {
    for (var i = 0; i < rawActions.length; i++) {
      final item = rawActions[i];
      if (item is Map<String, dynamic>) {
        actions.add(NtfyAction.fromJson(item, i));
      }
    }
  }

  return NtfyMessage(
    id: (data['id'] ?? '').toString(),
    time: time,
    title: data['title'] as String?,
    message: (data['message'] ?? '').toString(),
    clickUrl: data['click'] as String?,
    imageUrl: extractNtfyImageUrl(data),
    iconUrl: data['icon'] as String?,
    actions: actions,
  );
}

Future<Uint8List?> downloadImageBytes(
  String? url, {
  String? serverHost,
  Map<String, String> authHeaders = const {},
}) async {
  if (url == null || url.isEmpty) return null;
  final uri = Uri.tryParse(url);
  if (uri == null) return null;
  try {
    final headers = (serverHost != null && uri.host == serverHost)
        ? authHeaders
        : <String, String>{};
    final response = await http
        .get(uri, headers: headers)
        .timeout(const Duration(seconds: 8));
    final contentType =
        (response.headers['content-type'] ?? '').toLowerCase();
    final isImage = contentType.isEmpty ||
        contentType.startsWith('image/') ||
        contentType.startsWith('application/octet-stream');
    if (response.statusCode >= 200 &&
        response.statusCode < 300 &&
        isImage &&
        response.bodyBytes.isNotEmpty) {
      return response.bodyBytes;
    }
  } catch (_) {
    // Abaikan jika gagal download gambar notifikasi
  }
  return null;
}

Future<void> showNtfyLocalNotification(
  FlutterLocalNotificationsPlugin plugin,
  NtfyMessage msg, {
  required String fallbackTopic,
  required int notificationId,
  String? serverHost,
  Map<String, String> authHeaders = const {},
}) async {
  final androidActions = msg.actions
      .where((a) => a.action == 'view' || a.action == 'http')
      .map(
        (a) => AndroidNotificationAction(
          a.id,
          a.label,
          showsUserInterface: a.action == 'view',
        ),
      )
      .toList();

  final title =
      msg.title?.isNotEmpty == true ? msg.title! : 'ntfy: $fallbackTopic';

  final imageBytes = await downloadImageBytes(
    msg.imageUrl,
    serverHost: serverHost,
    authHeaders: authHeaders,
  );
  final iconBytes = await downloadImageBytes(
    msg.iconUrl,
    serverHost: serverHost,
    authHeaders: authHeaders,
  );

  final styleInfo = imageBytes != null
      ? BigPictureStyleInformation(
          ByteArrayAndroidBitmap(imageBytes),
          largeIcon:
              iconBytes != null ? ByteArrayAndroidBitmap(iconBytes) : null,
          contentTitle: title,
          summaryText: msg.message,
        )
      : null;

  final details = NotificationDetails(
    android: AndroidNotificationDetails(
      'ntfy_messages',
      'ntfy Messages',
      channelDescription: 'Notifikasi pesan masuk dari server ntfy',
      importance: Importance.max,
      priority: Priority.high,
      largeIcon: iconBytes != null ? ByteArrayAndroidBitmap(iconBytes) : null,
      styleInformation: styleInfo,
      actions: androidActions.isEmpty ? null : androidActions,
    ),
    iOS: const DarwinNotificationDetails(),
    macOS: const DarwinNotificationDetails(),
    linux: const LinuxNotificationDetails(),
    windows: const WindowsNotificationDetails(),
  );

  final payload = jsonEncode({
    'click': msg.clickUrl,
    'actions': msg.actions.map((a) => a.toJson()).toList(),
  });

  await plugin.show(
    notificationId,
    title,
    msg.message,
    details,
    payload: payload,
  );
}

@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(
    RemoteMessage remoteMessage) async {
  try {
    await Firebase.initializeApp();
  } catch (_) {}

  final data = remoteMessage.data;
  final prefs = await SharedPreferences.getInstance();
  final serverUrl = (prefs.getString(_prefServerKey) ?? '')
      .trim()
      .replaceAll(RegExp(r'/+$'), '');
  final topic = (data['topic'] ?? prefs.getString(_prefTopicKey) ?? '')
      .toString()
      .trim()
      .replaceAll(RegExp(r'^/+'), '');
  final token = (prefs.getString(_prefTokenKey) ?? '').trim();

  if (topic.isEmpty) return;

  final authHeaders =
      token.isEmpty ? <String, String>{} : {'Authorization': 'Bearer $token'};
  NtfyMessage? resolvedMsg;

  // Poll server ntfy agar mendapat payload lengkap (attachment, actions, click)
  final msgId = (data['id'] ?? '').toString();
  if (serverUrl.isNotEmpty) {
    final pollUri = Uri.tryParse('$serverUrl/$topic/json?poll=1&since=10m');
    if (pollUri != null) {
      try {
        final res = await http
            .get(pollUri, headers: authHeaders)
            .timeout(const Duration(seconds: 8));
        if (res.statusCode >= 200 && res.statusCode < 300) {
          for (final line in const LineSplitter().convert(res.body)) {
            if (line.trim().isEmpty) continue;
            final decoded = jsonDecode(line);
            if (decoded is Map<String, dynamic> &&
                decoded['event'] == 'message') {
              if (msgId.isEmpty || decoded['id']?.toString() == msgId) {
                resolvedMsg = parseNtfyMessage(decoded);
                if (msgId.isNotEmpty) break;
              }
            }
          }
        }
      } catch (_) {
        // Fallback ke data FCM langsung jika server lokal tidak terjangkau
      }
    }
  }

  resolvedMsg ??= parseNtfyMessage(Map<String, dynamic>.from(data));
  if (resolvedMsg.message.isEmpty && (resolvedMsg.title ?? '').isEmpty) {
    return;
  }

  final plugin = FlutterLocalNotificationsPlugin();
  await plugin.initialize(
    const InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
    ),
  );

  final notifId = resolvedMsg.id.isNotEmpty
      ? resolvedMsg.id.hashCode & 0x7fffffff
      : DateTime.now().millisecondsSinceEpoch & 0x7fffffff;

  await showNtfyLocalNotification(
    plugin,
    resolvedMsg,
    fallbackTopic: topic,
    notificationId: notifId,
    serverHost: Uri.tryParse(serverUrl)?.host,
    authHeaders: authHeaders,
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (_isAndroid) {
    try {
      await Firebase.initializeApp();
      FirebaseMessaging.onBackgroundMessage(
          _firebaseMessagingBackgroundHandler);
    } catch (_) {
      // Abaikan jika environment test atau google-services.json belum tersedia
    }
  }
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

class NtfyAction {
  final String id;
  final String action;
  final String label;
  final String? url;
  final String method;
  final Map<String, String> headers;
  final String? body;

  NtfyAction({
    required this.id,
    required this.action,
    required this.label,
    this.url,
    this.method = 'POST',
    this.headers = const {},
    this.body,
  });

  factory NtfyAction.fromJson(Map<String, dynamic> json, int index) {
    final rawHeaders = json['headers'];
    final headers = <String, String>{};
    if (rawHeaders is Map) {
      for (final entry in rawHeaders.entries) {
        headers[entry.key.toString()] = entry.value.toString();
      }
    }
    return NtfyAction(
      id: (json['id'] ?? 'action_$index').toString(),
      action: (json['action'] ?? '').toString(),
      label: (json['label'] ?? 'Action').toString(),
      url: json['url'] as String?,
      method: (json['method'] ?? 'POST').toString().toUpperCase(),
      headers: headers,
      body: json['body'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'action': action,
        'label': label,
        'url': url,
        'method': method,
        'headers': headers,
        'body': body,
      };
}

class NtfyMessage {
  final String id;
  final DateTime time;
  final String? title;
  final String message;
  final String? clickUrl;
  final String? imageUrl;
  final String? iconUrl;
  final List<NtfyAction> actions;

  NtfyMessage({
    required this.id,
    required this.time,
    required this.message,
    this.title,
    this.clickUrl,
    this.imageUrl,
    this.iconUrl,
    this.actions = const [],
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
    _loadSavedPrefs();
    _initNotifications();
  }

  Future<void> _loadSavedPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      final savedServer = prefs.getString(_prefServerKey);
      final savedTopic = prefs.getString(_prefTopicKey);
      final savedToken = prefs.getString(_prefTokenKey);
      setState(() {
        if (savedServer != null && savedServer.isNotEmpty) {
          _serverController.text = savedServer;
        }
        if (savedTopic != null && savedTopic.isNotEmpty) {
          _topicController.text = savedTopic;
        }
        if (savedToken != null && savedToken.isNotEmpty) {
          _tokenController.text = savedToken;
        }
      });
    } catch (_) {
      // Abaikan di environment widget test
    }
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
      await _notificationsPlugin.initialize(
        settings,
        onDidReceiveNotificationResponse: _onNotificationResponse,
      );
      await _notificationsPlugin
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
      _notificationsReady = true;
    } catch (_) {
      // Abaikan jika platform/test environment tidak mendukung plugin notifikasi
    }
  }

  void _onNotificationResponse(NotificationResponse response) {
    final payload = response.payload;
    if (payload == null || payload.isEmpty) return;

    try {
      final data = jsonDecode(payload);
      if (data is! Map<String, dynamic>) return;

      final actionId = response.actionId;
      if (actionId != null && actionId.isNotEmpty) {
        final rawActions = data['actions'];
        if (rawActions is List) {
          for (var i = 0; i < rawActions.length; i++) {
            final item = rawActions[i];
            if (item is Map<String, dynamic>) {
              final action = NtfyAction.fromJson(item, i);
              if (action.id == actionId) {
                _executeAction(action);
                return;
              }
            }
          }
        }
      }

      final clickUrl = data['click'] as String?;
      if (clickUrl != null && clickUrl.isNotEmpty) {
        _openUrl(clickUrl);
      }
    } catch (_) {
      // Abaikan payload yang tidak valid
    }
  }

  Future<void> _openUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null) return;
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Gagal membuka URL: $rawUrl')),
      );
    }
  }

  Future<void> _executeAction(NtfyAction action) async {
    if (action.action == 'view' && action.url != null) {
      await _openUrl(action.url!);
      return;
    }

    if (action.action == 'http' && action.url != null) {
      final uri = Uri.tryParse(action.url!.trim());
      if (uri == null) return;
      try {
        final request = http.Request(action.method, uri);
        request.headers.addAll(action.headers);
        if (action.body != null) {
          request.body = action.body!;
        }
        final streamed = await request.send();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                '${action.label}: HTTP ${streamed.statusCode}',
              ),
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('${action.label} gagal: $e')),
          );
        }
      }
    }
  }

  Future<void> _showLocalNotification(NtfyMessage msg) async {
    if (!_notificationsReady) return;
    try {
      await showNtfyLocalNotification(
        _notificationsPlugin,
        msg,
        fallbackTopic: _topicController.text.trim(),
        notificationId: _nextNotificationId++,
        serverHost: _buildTopicUri()?.host,
        authHeaders: _authHeaders(),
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

  Future<void> _savePrefsAndSubscribeFcm() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final topic = _topicController.text.trim().replaceAll(RegExp(r'^/+'), '');
      await prefs.setString(_prefServerKey, _serverController.text.trim());
      await prefs.setString(_prefTopicKey, topic);
      await prefs.setString(_prefTokenKey, _tokenController.text.trim());

      if (_isAndroid && topic.isNotEmpty) {
        await FirebaseMessaging.instance.subscribeToTopic(topic);
      }
    } catch (_) {
      // Abaikan jika Firebase/Prefs tidak tersedia di environment test
    }
  }

  Future<void> _unsubscribeFcm() async {
    if (!_isAndroid) return;
    try {
      final topic = _topicController.text.trim().replaceAll(RegExp(r'^/+'), '');
      if (topic.isNotEmpty) {
        await FirebaseMessaging.instance.unsubscribeFromTopic(topic);
      }
    } catch (_) {}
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
    await _savePrefsAndSubscribeFcm();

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

      final msg = parseNtfyMessage(data);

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
    if (!keepStatus) {
      _unsubscribeFcm();
    }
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
                          leading: msg.iconUrl?.isNotEmpty == true
                              ? ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: Image.network(
                                    msg.iconUrl!,
                                    width: 40,
                                    height: 40,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) =>
                                        const Icon(Icons.notifications),
                                  ),
                                )
                              : null,
                          onTap: msg.clickUrl?.isNotEmpty == true
                              ? () => _openUrl(msg.clickUrl!)
                              : null,
                          title: Text(
                            msg.title?.isNotEmpty == true
                                ? msg.title!
                                : '(tanpa judul)',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(msg.message),
                              if (msg.imageUrl?.isNotEmpty == true)
                                Padding(
                                  padding: const EdgeInsets.only(top: 8),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(8),
                                    child: Image.network(
                                      msg.imageUrl!,
                                      height: 180,
                                      width: double.infinity,
                                      fit: BoxFit.cover,
                                      headers: Uri.tryParse(msg.imageUrl!)
                                                  ?.host ==
                                              _buildTopicUri()?.host
                                          ? _authHeaders()
                                          : null,
                                      errorBuilder: (_, __, ___) =>
                                          const Text('Gagal memuat gambar'),
                                    ),
                                  ),
                                ),
                              if (msg.clickUrl?.isNotEmpty == true)
                                Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Text(
                                    msg.clickUrl!,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .primary,
                                    ),
                                  ),
                                ),
                              if (msg.actions.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Wrap(
                                    spacing: 8,
                                    runSpacing: 4,
                                    children: msg.actions
                                        .where((a) =>
                                            a.action == 'view' ||
                                            a.action == 'http')
                                        .map(
                                          (a) => ActionChip(
                                            label: Text(a.label),
                                            onPressed: () => _executeAction(a),
                                          ),
                                        )
                                        .toList(),
                                  ),
                                ),
                            ],
                          ),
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
