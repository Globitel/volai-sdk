// @volai/react-native-sdk — thin JavaScript layer over the native Volai
// libraries (ios/VolaiSDK, android volai-sdk). The protocol, audio and
// reconnect logic live in the native code; this file exposes the same shape
// as the other SDKs: VolaiClient, chat sessions and voice calls.
import { NativeEventEmitter, NativeModules, Platform } from 'react-native';

type Json = Record<string, unknown>;

interface NativeVolaiSdk {
  configure(baseUrl: string, appKey: string): Promise<void>;
  getAgent(agentId: string): Promise<Json>;
  createChat(request: Json): Promise<Json>;
  startChat(sessionId: string): Promise<void>;
  sendChatMessage(sessionId: string, content: string, messageId: string | null): Promise<string>;
  uploadChatAttachment(sessionId: string, path: string, filename: string | null, mimeType: string | null): Promise<Json>;
  sendChatAttachment(sessionId: string, path: string, filename: string | null, mimeType: string | null, content: string | null, messageId: string | null): Promise<Json>;
  ackChatMessage(sessionId: string, messageId: string, status: string): Promise<void>;
  chatInteractionReply(sessionId: string, reply: string, messageId: string | null): Promise<Json>;
  chatClientActionResult(sessionId: string, actionId: string, outcome: string): Promise<void>;
  chatTyping(sessionId: string): Promise<void>;
  chatStatus(sessionId: string): Promise<Json>;
  chatKeepAlive(sessionId: string): Promise<Json>;
  closeChat(sessionId: string): Promise<void>;
  createVoice(request: Json, mode: string): Promise<Json>;
  connectVoice(callId: string): Promise<Json>;
  setVoiceMuted(callId: string, muted: boolean): Promise<void>;
  setVoicePlaybackMuted(callId: string, muted: boolean): Promise<void>;
  endVoice(callId: string, reason: string): Promise<void>;
  setSocketUrlOverride(callId: string, url: string | null): Promise<void>;
}

const native: NativeVolaiSdk | undefined = NativeModules.VolaiSdk;
if (!native) {
  throw new Error(
    `@volai/react-native-sdk: native module not found. Rebuild the app after installing the package (${Platform.OS}).`,
  );
}
const emitter = new NativeEventEmitter(NativeModules.VolaiSdk);

export interface SessionRequest {
  agentId: string;
  deviceId?: string;
  callerName?: string;
  callerPhone?: string;
  callerEmail?: string;
  context?: Record<string, string | number | boolean>;
  verificationTokens?: { phone?: string | string[]; email?: string | string[] };
  sessionGrant?: string;
  publicLinkPassword?: string;
  /**
   * Chat only. What the app draws itself. Each arrives as an event on the chat
   * session; without the capability the same content arrives as plain text, so
   * an app that sets nothing keeps working.
   * - `interactive`: a question with options (`interactive` event, InteractiveMessage)
   * - `forms`: a form (`interactive` event of kind `form`, InteractiveForm)
   * - `cards`: structured information (`interactive` event of kind `card`, InteractiveCard)
   * - `client_actions`: a step of a guided flow the app carries out (`client_action` event, ClientAction)
   */
  capabilities?: Array<'interactive' | 'forms' | 'cards' | 'client_actions'>;
  /**
   * The language of the app's own screens, as a short tag ('ar', 'en'). When it
   * is one of the agent's languages the conversation starts and stays in it:
   * greeting, replies and translated forms. Anything else is ignored.
   */
  language?: string;
}

/**
 * A picture on a question, an option or a card. `alt` says what it shows, in
 * the conversation language: set it as the image's `accessibilityLabel`.
 * Without it the picture repeats the text beside it: mark it decorative
 * (`accessible={false}`) (WCAG 2.1 SC 1.1.1).
 */
export interface InteractiveImage {
  url: string;
  alt?: string;
}

export interface InteractiveOption {
  id: string;
  title: string;
  description?: string;
  image?: InteractiveImage;
}

/**
 * When a chat ends if nobody acts (`status()`, `keepAlive()`); times are epoch
 * milliseconds. Warn the customer before `idleExpiresAt` and offer to stay
 * (WCAG 2.1 SC 2.2.1).
 */
export interface ChatSessionTimeouts {
  /** The tenant's idle limit. */
  idleTimeoutSeconds: number;
  /** When the chat closes without activity; null while a human agent is on it. */
  idleExpiresAt: number | null;
  /** The chat's absolute limit, never extended. */
  expiresAt: number | null;
}

/** A question with options to draw: `event.interactive` of an `interactive` event. Answer with `reply`. */
export interface InteractiveMessage {
  id: string;
  kind: 'choices';
  text: string;
  /** A hint: 'buttons' (up to three short options), 'list', or 'cards' (options with pictures). */
  layout: 'buttons' | 'list' | 'cards';
  multi: boolean;
  options: InteractiveOption[];
  image?: InteractiveImage;
  button_label: string;
}

/** Structured information to draw (kind 'card'). `template` and `data` name the app's own card; answer an action with `reply(id, [actionId])`. */
export interface InteractiveCard {
  id: string;
  kind: 'card';
  text: string;
  body?: string;
  image?: InteractiveImage;
  fields: { label: string; value: string; progress?: number }[];
  actions: { id: string; title: string }[];
  template?: string;
  data?: Record<string, unknown>;
}

export interface InteractiveFormField {
  key: string;
  label: string;
  type: 'text' | 'textarea' | 'number' | 'select' | 'multiselect' | 'date' | 'checkbox' | 'rating' | 'scale' | 'tags';
  required?: boolean;
  options?: { value: string; label: string }[];
  max_length?: number;
  pattern?: string;
  pattern_hint?: string;
  help?: string;
  sensitive?: boolean;
  visible_when?: { field: string; equals: string | boolean };
}

/** A form to draw (kind 'form'), labels in the conversation language. Answer with `submitForm` or `cancelForm`. */
export interface InteractiveForm {
  id: string;
  kind: 'form';
  text: string;
  form_key: string;
  language: string;
  form: { title: string; submit_label: string; intro?: string; fields: InteractiveFormField[] };
  prefill: Record<string, unknown>;
}

/**
 * A `client_action` event: a step of a guided flow the app carries out in its
 * own screens (a login, a payment). Give `token` to your backend, which reports
 * the result with the secret key; the app can only report `cancelled` or
 * `failed` with `reportClientAction`.
 */
export interface ClientAction {
  type: 'client_action';
  id: string;
  action: string;
  params: Record<string, unknown>;
  token: string;
  content: string;
}

/** Thrown by `submitForm` when the server refuses the answers: one message per field key. */
export class VolaiFormError extends Error {
  readonly errors: Record<string, string>;
  constructor(message: string, errors: Record<string, string>) {
    super(message);
    this.name = 'VolaiFormError';
    this.errors = errors;
  }
}

export interface PublicAgent {
  api_id: string;
  name: string;
  agentArchitecture?: string;
  embedMode?: string;
  voiceTransports: string[];
  defaultVoiceTransport: string;
  [key: string]: unknown;
}

export interface ChatSessionInfo {
  sessionId: string;
  chatToken: string;
  eventsUrl: string;
  initialGreeting: { id: string; content: string } | null;
}

/** A file attached to a chat message (`attachment` on `human_chat` / `chat` events). `url` is portal-relative. */
export interface ChatAttachment {
  url: string;
  filename: string;
  mimetype: string;
  size: number;
}

export interface UploadedAttachment {
  attachment: ChatAttachment;
  /** Absolute URL of the uploaded file. */
  downloadUrl: string | null;
}

/** A local file to send: a `file://` URI, a plain path, or (Android) a `content://` URI. */
export interface AttachmentFile {
  path: string;
  /** Defaults to the file's own name. */
  filename?: string;
  /** Defaults to a guess from the file name. */
  mimeType?: string;
}

export interface VoiceCallInfo {
  callId: string;
  sessionId: string;
  transport: string;
  wsUrl: string;
  wsTokenExpiresIn: number;
}

export interface SessionReady {
  session_id: string;
  epoch: number;
  resume_token: string;
  grace_ms: number;
  resumed?: boolean;
  uplink?: { rate: number; frame_ms: number };
  downlink?: { rate: number; frame_ms: number };
}

export type VoiceState = 'idle' | 'connecting' | 'connected' | 'reconnecting' | 'ended';

export type VoiceEvent =
  | { type: 'ready'; ready: SessionReady }
  | { type: 'state'; state: VoiceState }
  | { type: 'transcript'; side: string; text: string; raw: Json }
  | { type: 'agentSpeaking'; speaking: boolean }
  | { type: 'interrupted'; epoch: number; reason: string }
  | { type: 'system'; content: string }
  | { type: 'message'; raw: Json }
  | { type: 'error'; code: string | null; message: string; fatal: boolean }
  | { type: 'ended'; reason: string };

export class VolaiChatSession {
  readonly info: ChatSessionInfo;
  private subscription: { remove(): void } | null = null;
  private listeners = new Set<(event: Json) => void>();
  closed = false;

  constructor(info: ChatSessionInfo) {
    this.info = info;
  }

  onEvent(listener: (event: Json) => void): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  /** Opens the event stream. Idempotent. */
  async start(): Promise<void> {
    if (this.subscription) return;
    this.subscription = emitter.addListener('VolaiChatEvent', (raw: unknown) => {
      const payload = raw as { sessionId: string; event: Json };
      if (payload.sessionId !== this.info.sessionId) return;
      this.listeners.forEach((fn) => { try { fn(payload.event); } catch (e) { console.error('[volai] chat listener', e); } });
      if (payload.event.type === 'SESSION_ENDED') this.closed = true;
    });
    await native!.startChat(this.info.sessionId);
  }

  send(content: string, messageId?: string): Promise<string> {
    return native!.sendChatMessage(this.info.sessionId, content, messageId ?? null);
  }

  private async interactionReply(reply: Json, messageId?: string): Promise<string> {
    const result = await native!.chatInteractionReply(this.info.sessionId, JSON.stringify(reply), messageId ?? null);
    if (result.invalidForm) {
      throw new VolaiFormError(String(result.message || 'Some answers need correcting'), (result.errors || {}) as Record<string, string>);
    }
    return String(result.messageId);
  }

  /**
   * Answer an `interactive` event with the options the customer tapped: a
   * question's options, or a card's action. The reply arrives as events.
   * Rejects with code `api_409` when it can no longer be answered.
   */
  reply(interactiveId: string, optionIds: string[], messageId?: string): Promise<string> {
    return this.interactionReply({ interactive_id: interactiveId, option_ids: optionIds }, messageId);
  }

  /**
   * Send a form's answers by field key (leave out fields hidden by
   * `visible_when`). Throws `VolaiFormError` with one message per field when
   * the server refuses them: show the messages and keep the form open.
   */
  submitForm(interactiveId: string, values: Record<string, unknown>, messageId?: string): Promise<string> {
    return this.interactionReply({ interactive_id: interactiveId, values }, messageId);
  }

  /** Close a form without sending it. */
  cancelForm(interactiveId: string, messageId?: string): Promise<string> {
    return this.interactionReply({ interactive_id: interactiveId, cancelled: true }, messageId);
  }

  /**
   * Tell a guided flow that a `client_action` was cancelled by the customer or
   * failed in the app. Success cannot be reported from the app: your backend
   * reports it with the secret key and the event's `token`.
   */
  reportClientAction(actionId: string, outcome: 'cancelled' | 'failed'): Promise<void> {
    return native!.chatClientActionResult(this.info.sessionId, actionId, outcome);
  }

  /**
   * Upload a file for this conversation, at any point of the chat. With a
   * human agent on the chat the file reaches the agent; while the AI owns it
   * the AI agent's Attachments setting answers (an automatic reply, optionally
   * a transfer). Servers older than 1.3.104 reject with code `api_409` and
   * reason `attachments_unavailable` before a transfer. One file of up to
   * 10 MB: images, audio, mp4/webm/ogg, PDF, Office documents, text and CSV.
   */
  async uploadAttachment(file: AttachmentFile): Promise<UploadedAttachment> {
    return (await native!.uploadChatAttachment(this.info.sessionId, file.path, file.filename ?? null, file.mimeType ?? null)) as unknown as UploadedAttachment;
  }

  /** Upload a file and send it as a message; `content` defaults to "Sent a file: <name>". */
  async sendAttachment(file: AttachmentFile, options: { content?: string; messageId?: string } = {}): Promise<UploadedAttachment & { messageId: string }> {
    return (await native!.sendChatAttachment(this.info.sessionId, file.path, file.filename ?? null, file.mimeType ?? null, options.content ?? null, options.messageId ?? null)) as unknown as UploadedAttachment & { messageId: string };
  }

  acknowledge(messageId: string, status: 'delivered' | 'read'): Promise<void> {
    return native!.ackChatMessage(this.info.sessionId, messageId, status);
  }

  typing(): Promise<void> {
    return native!.chatTyping(this.info.sessionId);
  }

  /**
   * When the chat ends if nobody acts; does not count as activity. Warn the
   * customer about two minutes before `idleExpiresAt` and offer to stay with
   * `keepAlive()` (WCAG 2.1 SC 2.2.1). Rejects (status 401) once the chat has ended.
   */
  async status(): Promise<ChatSessionTimeouts> {
    return (await native!.chatStatus(this.info.sessionId)) as unknown as ChatSessionTimeouts;
  }

  /** The customer chose to stay: the idle limit starts again. `expiresAt` never moves. */
  async keepAlive(): Promise<ChatSessionTimeouts> {
    return (await native!.chatKeepAlive(this.info.sessionId)) as unknown as ChatSessionTimeouts;
  }

  async close(): Promise<void> {
    if (this.closed) return;
    this.closed = true;
    this.subscription?.remove();
    this.subscription = null;
    await native!.closeChat(this.info.sessionId).catch(() => undefined);
  }
}

export class VolaiVoiceCall {
  readonly info: VoiceCallInfo;
  state: VoiceState = 'idle';
  ready: SessionReady | null = null;
  private subscription: { remove(): void } | null;
  private listeners = new Set<(event: VoiceEvent) => void>();

  constructor(info: VoiceCallInfo) {
    this.info = info;
    this.subscription = emitter.addListener('VolaiVoiceEvent', (raw: unknown) => {
      const payload = raw as { callId: string } & VoiceEvent;
      if (payload.callId !== this.info.callId) return;
      const { callId: _ignored, ...event } = payload;
      if (event.type === 'state') this.state = event.state;
      if (event.type === 'ready') this.ready = event.ready;
      this.listeners.forEach((fn) => { try { fn(event as VoiceEvent); } catch (e) { console.error('[volai] voice listener', e); } });
      if (event.type === 'ended') { this.subscription?.remove(); this.subscription = null; }
    });
  }

  onEvent(listener: (event: VoiceEvent) => void): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  /** Opens the call; resolves with session.ready. Request microphone permission first. */
  async connect(): Promise<SessionReady> {
    const ready = (await native!.connectVoice(this.info.callId)) as unknown as SessionReady;
    this.ready = ready;
    return ready;
  }

  setMuted(muted: boolean): Promise<void> {
    return native!.setVoiceMuted(this.info.callId, muted);
  }

  setPlaybackMuted(muted: boolean): Promise<void> {
    return native!.setVoicePlaybackMuted(this.info.callId, muted);
  }

  end(reason = 'user_hangup'): Promise<void> {
    return native!.endVoice(this.info.callId, reason);
  }

  /** Development only: rewrite the socket origin (e.g. a dev stack's separate WebSocket port). */
  setSocketUrlOverride(url: string | null): Promise<void> {
    return native!.setSocketUrlOverride(this.info.callId, url);
  }
}

export class VolaiClient {
  private readonly configured: Promise<void>;

  constructor(options: { baseUrl: string; appKey: string }) {
    this.configured = native!.configure(options.baseUrl, options.appKey);
  }

  async getAgent(agentId: string): Promise<PublicAgent> {
    await this.configured;
    return (await native!.getAgent(agentId)) as unknown as PublicAgent;
  }

  async createChat(request: SessionRequest): Promise<VolaiChatSession> {
    await this.configured;
    const info = (await native!.createChat(request as unknown as Json)) as unknown as ChatSessionInfo;
    return new VolaiChatSession(info);
  }

  async createVoice(request: SessionRequest, mode: 'full_duplex' | 'half_duplex' = 'full_duplex'): Promise<VolaiVoiceCall> {
    await this.configured;
    const info = (await native!.createVoice(request as unknown as Json, mode)) as unknown as VoiceCallInfo;
    return new VolaiVoiceCall(info);
  }
}

export const SDK_CONTRACT_VERSION = 1;
