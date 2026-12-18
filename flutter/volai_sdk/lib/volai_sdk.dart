// volai_sdk - thin Dart layer over the native Volai libraries (ios/VolaiSDK,
// android volai-sdk). The protocol, audio and reconnect logic live in the
// native code; this file exposes the same shape as the other SDKs:
// VolaiClient, chat sessions and voice calls.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

const int sdkContractVersion = 1;

const MethodChannel _methods = MethodChannel('com.globitel.volai/sdk');
const EventChannel _events = EventChannel('com.globitel.volai/events');
Stream<Map<String, dynamic>>? _eventStream;

/// One broadcast stream of native events, shared by every session and call.
Stream<Map<String, dynamic>> _nativeEvents() {
  return _eventStream ??= _events
      .receiveBroadcastStream()
      .map((e) => _toMap(e))
      .asBroadcastStream();
}

Map<String, dynamic> _toMap(Object? value) {
  if (value is Map) {
    return value.map((k, v) => MapEntry(k.toString(), _convert(v)));
  }
  return <String, dynamic>{};
}

Object? _convert(Object? value) {
  if (value is Map) return _toMap(value);
  if (value is List) return value.map(_convert).toList();
  return value;
}

/// Thrown for API errors (non-2xx) and native failures.
class VolaiException implements Exception {
  VolaiException(this.code, this.message, {this.status, this.reason});
  final String code;
  final String message;
  final int? status;
  final String? reason;

  @override
  String toString() => 'VolaiException($code${status != null ? ' $status' : ''}): $message';
}

/// Thrown by [VolaiChatSession.submitForm] when the server refuses the
/// answers: [errors] holds one message per field key. Keep the form open and
/// show them.
class VolaiFormException implements Exception {
  VolaiFormException(this.message, this.errors);
  final String message;
  final Map<String, String> errors;

  @override
  String toString() => 'VolaiFormException: $message $errors';
}

VolaiException _wrap(PlatformException e) {
  final details = e.details;
  int? status;
  String? reason;
  if (details is Map) {
    status = (details['status'] as num?)?.toInt();
    reason = details['reason'] as String?;
  }
  return VolaiException(e.code, e.message ?? e.code, status: status, reason: reason);
}

Future<T> _call<T>(String method, [Map<String, Object?>? args]) async {
  try {
    return await _methods.invokeMethod<T>(method, args) as T;
  } on PlatformException catch (e) {
    throw _wrap(e);
  }
}

class SessionRequest {
  SessionRequest({
    required this.agentId,
    this.deviceId,
    this.callerName,
    this.callerPhone,
    this.callerEmail,
    this.context,
    this.verificationTokens,
    this.sessionGrant,
    this.publicLinkPassword,
    this.capabilities,
    this.language,
  });

  final String agentId;
  final String? deviceId;
  final String? callerName;
  final String? callerPhone;
  final String? callerEmail;
  final Map<String, Object?>? context;
  /// `{'phone': token}` or `{'phone': [tokens]}`, likewise `email`.
  final Map<String, Object?>? verificationTokens;
  /// Session grant minted by your backend with the secret key.
  final String? sessionGrant;
  final String? publicLinkPassword;
  /// Chat only. What the app draws itself: any of `interactive` (a question
  /// with options), `forms`, `cards`, `client_actions` (a step of a guided
  /// flow the app carries out). Each arrives as an event on
  /// [VolaiChatSession.events]; without the capability the same content
  /// arrives as plain text, so an app that sets nothing keeps working.
  final List<String>? capabilities;
  /// The language of the app's own screens, as a short tag (`ar`, `en`). When
  /// it is one of the agent's languages the conversation starts and stays in
  /// it: greeting, replies and translated forms. Anything else is ignored.
  final String? language;

  Map<String, Object?> toMap() => {
        'agentId': agentId,
        'deviceId': deviceId,
        'callerName': callerName,
        'callerPhone': callerPhone,
        'callerEmail': callerEmail,
        'context': context,
        'verificationTokens': verificationTokens,
        'sessionGrant': sessionGrant,
        'publicLinkPassword': publicLinkPassword,
        'capabilities': capabilities,
        'language': language,
      };
}

class PublicAgent {
  PublicAgent(this.raw);
  final Map<String, dynamic> raw;
  String get apiId => raw['api_id'] as String? ?? '';
  String get name => raw['name'] as String? ?? '';
  String? get agentArchitecture => raw['agentArchitecture'] as String?;
  List<String> get voiceTransports =>
      (raw['voiceTransports'] as List?)?.map((e) => e.toString()).toList() ?? const [];
  String get defaultVoiceTransport => raw['defaultVoiceTransport'] as String? ?? 'webrtc';
}

class ChatSessionInfo {
  ChatSessionInfo(Map<String, dynamic> m)
      : sessionId = m['sessionId'] as String,
        chatToken = m['chatToken'] as String,
        eventsUrl = m['eventsUrl'] as String,
        initialGreeting = m['initialGreeting'] is Map ? _toMap(m['initialGreeting']) : null;
  final String sessionId;
  final String chatToken;
  final String eventsUrl;
  /// `{'id': ..., 'content': ...}` when the agent greets first.
  final Map<String, dynamic>? initialGreeting;
}

/// A file attached to a chat message: the `attachment` map on `human_chat` /
/// `chat` events, and what [VolaiChatSession.uploadAttachment] returns.
/// [url] is portal-relative; [downloadUrl] is absolute when known.
class ChatAttachment {
  ChatAttachment({required this.url, required this.filename, required this.mimeType, required this.size, this.downloadUrl});

  /// Parses an event's `attachment` map; null when the event carries none.
  static ChatAttachment? fromEvent(Map<String, dynamic> event) {
    final raw = event['attachment'];
    if (raw is! Map) return null;
    final m = _toMap(raw);
    final url = m['url'] as String? ?? '';
    if (url.isEmpty) return null;
    return ChatAttachment(
      url: url,
      filename: m['filename'] as String? ?? 'file',
      mimeType: m['mimetype'] as String? ?? 'application/octet-stream',
      size: (m['size'] as num?)?.toInt() ?? 0,
      downloadUrl: m['downloadUrl'] as String?,
    );
  }

  final String url;
  final String filename;
  final String mimeType;
  final int size;
  final String? downloadUrl;

  /// The wire shape: the `attachment` field of a message body.
  Map<String, Object?> toMap() => {'url': url, 'filename': filename, 'mimetype': mimeType, 'size': size};
}

/// When a chat ends if nobody acts ([VolaiChatSession.status],
/// [VolaiChatSession.keepAlive]). Warn the customer before [idleExpiresAt] and
/// offer to stay (WCAG 2.1 SC 2.2.1).
class ChatSessionTimeouts {
  ChatSessionTimeouts({required this.idleTimeoutSeconds, this.idleExpiresAt, this.expiresAt});

  /// Parses the native answer (times as epoch milliseconds).
  factory ChatSessionTimeouts.fromMap(Map<String, dynamic> m) {
    DateTime? at(Object? ms) => ms is num ? DateTime.fromMillisecondsSinceEpoch(ms.toInt(), isUtc: true) : null;
    return ChatSessionTimeouts(
      idleTimeoutSeconds: (m['idleTimeoutSeconds'] as num?)?.toInt() ?? 0,
      idleExpiresAt: at(m['idleExpiresAt']),
      expiresAt: at(m['expiresAt']),
    );
  }

  /// The tenant's idle limit for this chat.
  final int idleTimeoutSeconds;

  /// When the chat closes without activity; null while a human agent is on it.
  final DateTime? idleExpiresAt;

  /// The chat's absolute limit, never extended.
  final DateTime? expiresAt;
}

/// Result of [VolaiChatSession.sendAttachment].
class SentAttachment {
  SentAttachment(this.messageId, this.attachment);
  final String messageId;
  final ChatAttachment attachment;
}

class VoiceCallInfo {
  VoiceCallInfo(Map<String, dynamic> m)
      : callId = m['callId'] as String,
        sessionId = m['sessionId'] as String,
        transport = m['transport'] as String,
        wsUrl = m['wsUrl'] as String,
        wsTokenExpiresIn = (m['wsTokenExpiresIn'] as num).toInt();
  final String callId;
  final String sessionId;
  final String transport;
  final String wsUrl;
  final int wsTokenExpiresIn;
}

class SessionReady {
  SessionReady(this.raw);
  final Map<String, dynamic> raw;
  String get sessionId => raw['session_id'] as String;
  int get epoch => (raw['epoch'] as num).toInt();
  String get resumeToken => raw['resume_token'] as String;
  int get graceMs => (raw['grace_ms'] as num).toInt();
  bool get resumed => raw['resumed'] == true;
  int get uplinkRate => ((raw['uplink'] as Map?)?['rate'] as num?)?.toInt() ?? 16000;
  int get downlinkRate => ((raw['downlink'] as Map?)?['rate'] as num?)?.toInt() ?? 24000;
}

enum VoiceMode { fullDuplex, halfDuplex }

enum VoiceState { idle, connecting, connected, reconnecting, ended }

VoiceState _voiceState(String? s) =>
    VoiceState.values.firstWhere((v) => v.name == s, orElse: () => VoiceState.idle);

/// One native voice event. `type` is one of: ready, state, transcript,
/// agentSpeaking, interrupted, system, message, error, ended.
class VoiceEvent {
  VoiceEvent(this.raw);
  final Map<String, dynamic> raw;
  String get type => raw['type'] as String? ?? '';
  SessionReady? get ready => type == 'ready' ? SessionReady(_toMap(raw['ready'])) : null;
  VoiceState? get state => type == 'state' ? _voiceState(raw['state'] as String?) : null;
  String? get side => raw['side'] as String?;
  String? get text => raw['text'] as String?;
  bool get speaking => raw['speaking'] == true;
  int? get epoch => (raw['epoch'] as num?)?.toInt();
  String? get reason => raw['reason'] as String?;
  String? get content => raw['content'] as String?;
  String? get code => raw['code'] as String?;
  String? get message => raw['message'] as String?;
  bool get fatal => raw['fatal'] == true;

  @override
  String toString() => 'VoiceEvent($raw)';
}

class VolaiChatSession {
  VolaiChatSession(this.info);
  final ChatSessionInfo info;
  final StreamController<Map<String, dynamic>> _controller = StreamController.broadcast();
  StreamSubscription<Map<String, dynamic>>? _subscription;
  bool closed = false;

  /// Chat events as delivered by the server (`type`: chat, chunk, chat_complete,
  /// typing, SESSION_ENDED, ...).
  ///
  /// With [SessionRequest.capabilities] set, also `interactive` (its
  /// `interactive` map is a question with options, a form or a card, by
  /// `kind`), `interactive_answered` (lock what was drawn) and `client_action`
  /// (a step the app carries out: `id`, `action`, `params`, `token`, `content`).
  ///
  /// A picture on a question or a card (`image`) may carry `alt`, what it
  /// shows in the conversation language: pass it as the image's
  /// `semanticLabel`. Without it, set `excludeFromSemantics: true`: the
  /// picture repeats the text beside it (WCAG 2.1 SC 1.1.1).
  Stream<Map<String, dynamic>> get events => _controller.stream;

  /// Opens the event stream. Idempotent.
  Future<void> start() async {
    if (_subscription != null) return;
    _subscription = _nativeEvents().listen((payload) {
      if (payload['kind'] != 'chat' || payload['sessionId'] != info.sessionId) return;
      final event = _toMap(payload['event']);
      if (!_controller.isClosed) _controller.add(event);
      if (event['type'] == 'SESSION_ENDED') closed = true;
    });
    await _call<void>('startChat', {'sessionId': info.sessionId});
  }

  /// Sends a message; returns its id.
  Future<String> send(String content, {String? messageId}) =>
      _call<String>('sendChatMessage', {'sessionId': info.sessionId, 'content': content, 'messageId': messageId});

  Future<String> _interactionReply(Map<String, Object?> reply, String? messageId) async {
    final raw = _toMap(await _call<Map<Object?, Object?>>('chatInteractionReply', {
      'sessionId': info.sessionId, 'reply': jsonEncode(reply), 'messageId': messageId,
    }));
    if (raw['invalidForm'] == true) {
      final errors = _toMap(raw['errors']).map((k, v) => MapEntry(k, v.toString()));
      throw VolaiFormException(raw['message'] as String? ?? 'Some answers need correcting', errors);
    }
    return raw['messageId'] as String;
  }

  /// Answers an `interactive` event with the options the customer tapped: a
  /// question's options, or a card's action. The reply arrives on [events].
  /// Throws a [VolaiException] with `status` 409 when it can no longer be
  /// answered. Returns the message id.
  Future<String> reply(String interactiveId, List<String> optionIds, {String? messageId}) =>
      _interactionReply({'interactive_id': interactiveId, 'option_ids': optionIds}, messageId);

  /// Sends a form's answers by field key (leave out fields hidden by
  /// `visible_when`). Throws [VolaiFormException] with one message per field
  /// when the server refuses them: show the messages and keep the form open.
  Future<String> submitForm(String interactiveId, Map<String, Object?> values, {String? messageId}) =>
      _interactionReply({'interactive_id': interactiveId, 'values': values}, messageId);

  /// Closes a form without sending it.
  Future<String> cancelForm(String interactiveId, {String? messageId}) =>
      _interactionReply({'interactive_id': interactiveId, 'cancelled': true}, messageId);

  /// Tells a guided flow that a `client_action` was cancelled by the customer
  /// or failed in the app ([outcome] is `cancelled` or `failed`). Success
  /// cannot be reported from the app: hand the event's `token` to your
  /// backend, which reports the result with the secret key.
  Future<void> reportClientAction(String actionId, String outcome) =>
      _call<void>('chatClientActionResult', {'sessionId': info.sessionId, 'actionId': actionId, 'outcome': outcome});

  /// Uploads a local file for this conversation, at any point of the chat.
  ///
  /// With a human agent on the chat the file reaches the agent; while the AI
  /// owns it the AI agent's Attachments setting answers (an automatic reply,
  /// optionally a transfer). Servers older than 1.3.104 throw a
  /// [VolaiException] with `status` 409 and `reason` `attachments_unavailable`
  /// before a transfer. One file of up to 10 MB: images, audio,
  /// mp4/webm/ogg, PDF, Office documents, text and CSV. [path] is a file path
  /// or `file://` URI (Android also accepts a `content://` URI); [filename]
  /// defaults to the file's own name and [mimeType] to a guess from it.
  Future<ChatAttachment> uploadAttachment(String path, {String? filename, String? mimeType}) async {
    final raw = await _call<Map<Object?, Object?>>('uploadChatAttachment', {
      'sessionId': info.sessionId, 'path': path, 'filename': filename, 'mimeType': mimeType,
    });
    return _attachmentFrom(_toMap(raw));
  }

  /// Uploads a file and sends it as a message; [content] defaults to
  /// "Sent a file: <name>".
  Future<SentAttachment> sendAttachment(String path, {String? filename, String? mimeType, String? content, String? messageId}) async {
    final raw = _toMap(await _call<Map<Object?, Object?>>('sendChatAttachment', {
      'sessionId': info.sessionId, 'path': path, 'filename': filename, 'mimeType': mimeType,
      'content': content, 'messageId': messageId,
    }));
    return SentAttachment(raw['messageId'] as String, _attachmentFrom(raw));
  }

  static ChatAttachment _attachmentFrom(Map<String, dynamic> raw) {
    final a = _toMap(raw['attachment']);
    return ChatAttachment(
      url: a['url'] as String? ?? '',
      filename: a['filename'] as String? ?? 'file',
      mimeType: a['mimetype'] as String? ?? 'application/octet-stream',
      size: (a['size'] as num?)?.toInt() ?? 0,
      downloadUrl: raw['downloadUrl'] as String?,
    );
  }

  Future<void> acknowledge(String messageId, String status) =>
      _call<void>('ackChatMessage', {'sessionId': info.sessionId, 'messageId': messageId, 'status': status});

  Future<void> typing() => _call<void>('chatTyping', {'sessionId': info.sessionId});

  /// When the chat ends if nobody acts; does not count as activity. Warn the
  /// customer about two minutes before [ChatSessionTimeouts.idleExpiresAt]
  /// and offer to stay with [keepAlive] (WCAG 2.1 SC 2.2.1). Throws a
  /// [VolaiException] with `status` 401 once the chat has ended.
  Future<ChatSessionTimeouts> status() async =>
      ChatSessionTimeouts.fromMap(_toMap(await _call<Map<Object?, Object?>>('chatStatus', {'sessionId': info.sessionId})));

  /// The customer chose to stay: the idle limit starts again.
  /// [ChatSessionTimeouts.expiresAt] never moves.
  Future<ChatSessionTimeouts> keepAlive() async =>
      ChatSessionTimeouts.fromMap(_toMap(await _call<Map<Object?, Object?>>('chatKeepAlive', {'sessionId': info.sessionId})));

  Future<void> close() async {
    if (closed) return;
    closed = true;
    await _subscription?.cancel();
    _subscription = null;
    try {
      await _call<void>('closeChat', {'sessionId': info.sessionId});
    } catch (_) {}
    await _controller.close();
  }
}

class VolaiVoiceCall {
  VolaiVoiceCall(this.info) {
    _subscription = _nativeEvents().listen((payload) {
      if (payload['kind'] != 'voice' || payload['callId'] != info.callId) return;
      final event = VoiceEvent(payload);
      if (event.type == 'state') state = event.state ?? state;
      if (event.type == 'ready') ready = event.ready;
      if (!_controller.isClosed) _controller.add(event);
      if (event.type == 'ended') {
        state = VoiceState.ended;
        _subscription?.cancel();
        _subscription = null;
        _controller.close();
      }
    });
  }

  final VoiceCallInfo info;
  VoiceState state = VoiceState.idle;
  SessionReady? ready;
  final StreamController<VoiceEvent> _controller = StreamController.broadcast();
  StreamSubscription<Map<String, dynamic>>? _subscription;

  Stream<VoiceEvent> get events => _controller.stream;

  /// Opens the call; completes with `session.ready`. Request microphone
  /// permission first (the native engine starts capturing on connect).
  Future<SessionReady> connect() async {
    final raw = await _call<Map<Object?, Object?>>('connectVoice', {'callId': info.callId});
    ready = SessionReady(_toMap(raw));
    return ready!;
  }

  Future<void> setMuted(bool muted) => _call<void>('setVoiceMuted', {'callId': info.callId, 'muted': muted});

  /// Silences local playback without stopping the stream.
  Future<void> setPlaybackMuted(bool muted) =>
      _call<void>('setVoicePlaybackMuted', {'callId': info.callId, 'muted': muted});

  Future<void> end({String reason = 'user_hangup'}) =>
      _call<void>('endVoice', {'callId': info.callId, 'reason': reason});

  /// Development only: rewrite the socket origin (e.g. a dev stack's separate WebSocket port).
  Future<void> setSocketUrlOverride(String? url) =>
      _call<void>('setSocketUrlOverride', {'callId': info.callId, 'url': url});
}

class VolaiClient {
  VolaiClient({required String baseUrl, required String appKey})
      : _configured = _call<void>('configure', {'baseUrl': baseUrl, 'appKey': appKey});

  final Future<void> _configured;

  Future<PublicAgent> getAgent(String agentId) async {
    await _configured;
    return PublicAgent(_toMap(await _call<Map<Object?, Object?>>('getAgent', {'agentId': agentId})));
  }

  Future<VolaiChatSession> createChat(SessionRequest request) async {
    await _configured;
    return VolaiChatSession(ChatSessionInfo(_toMap(await _call<Map<Object?, Object?>>('createChat', {'request': request.toMap()}))));
  }

  Future<VolaiVoiceCall> createVoice(SessionRequest request, {VoiceMode mode = VoiceMode.fullDuplex}) async {
    await _configured;
    final raw = await _call<Map<Object?, Object?>>('createVoice', {
      'request': request.toMap(),
      'mode': mode == VoiceMode.halfDuplex ? 'half_duplex' : 'full_duplex',
    });
    return VolaiVoiceCall(VoiceCallInfo(_toMap(raw)));
  }
}
