# Building an accessible chat with the Volai SDKs

The SDKs draw nothing. Your app owns the screens, so it also owns their conformance with WCAG 2.1 AA. This page lists what the contract gives you and what your screens have to do with it. The Volai website widget does all of it and is a working reference.

## What the contract gives you

| Your screen needs | The contract gives |
|---|---|
| A text alternative for voice | `speech` (both sides) and `chunk` events on the voice socket: show a live transcript |
| Replies a screen reader can announce | `chat`, `chat_complete`, `human_chat` and `system` events, each a finished message |
| Typing and hand-off status | `typing`, `LIVE_AGENT_CONNECTED`, `LIVE_AGENT_DISCONNECTED` |
| Descriptions of pictures | `image.alt` on questions with options and on cards (`InteractiveImage`) |
| Labelled form fields with their errors | `InteractiveForm` fields carry `label`; a refused submit is 422 with `errors` by field key |
| An alternative to every tap | Every question also arrives as numbered text in `content`; the customer can type the number or the title |
| A warning before a time limit | `status()` and `keepAlive()` on the chat session |

## Checklist for your screens

1. **Announce each finished reply once**, not each streamed `chunk`. Web: a polite live region. iOS: `UIAccessibility.post(notification: .announcement, argument:)`. Android: `announceForAccessibility`, or `LiveRegionMode.Polite` in Compose. React Native: `AccessibilityInfo.announceForAccessibility`. Flutter: `SemanticsService.announce`. (SC 4.1.3)
2. **Name every control** in the conversation language: send, attach, end chat, mute, video. An icon-only button needs a label. (SC 4.1.2)
3. **Describe pictures.** Use `image.alt` as the accessible name: `alt` on the web, `accessibilityLabel` on iOS and React Native, `contentDescription` on Android, `semanticLabel` in Flutter. When it is absent the picture repeats the text beside it: mark it decorative. (SC 1.1.1)
4. **Draw options as buttons** named by their titles, and mark the chosen one as selected after `interactive_answered`. (SC 4.1.2)
5. **Label form fields** with visible labels, tie each error message to its field, and mark required fields with more than colour. (SC 1.3.1, 3.3.1, 3.3.2)
6. **Keep contrast** at 4.5:1 for text and 3:1 for controls and field outlines, including on your brand colour. Never tell states apart by colour alone, such as delivered and read ticks. (SC 1.4.1, 1.4.3, 1.4.11)
7. **Move focus deliberately.** Opening the chat puts focus in the message box; closing it returns focus to what opened it; a confirmation dialog keeps focus inside it until dismissed. On the web everything works with the keyboard alone. (SC 2.1.1, 2.4.3, 2.4.7)
8. **Warn before a time limit.** A chat closes after the tenant's idle limit without a message. Call `status()` when a chat starts or resumes and after each message, and show a warning about two minutes before `idle_expires_at` (at least 20 seconds) with a **Stay in chat** button that calls `keepAlive()`. `idle_expires_at` is null while a human agent is on the chat, which does not idle-expire. `expires_at` is a hard limit that `keepAlive()` does not move: warn without the button when it comes first. (SC 2.2.1)
9. **Give voice a text alternative.** Offer the transcript during a call, and chat for customers who cannot speak or hear. Show the mute state in the button's name. (SC 1.1.1, 4.1.2)
10. **Set the language and direction** of the conversation view (`lang` and `dir` on the web, the locale and layout direction in native apps), so screen readers pronounce Arabic and English correctly. (SC 3.1.1, 3.1.2)
11. **Let text grow** to 200% (Dynamic Type, font scale) without clipping messages or buttons. (SC 1.4.4)

## Time limit example (web)

```ts
const WARN_MS = 2 * 60 * 1000;
let timer: ReturnType<typeof setTimeout> | undefined;

async function watchIdle(chat: VolaiChatSession) {
  clearTimeout(timer);
  const t = await chat.status();
  const idle = t.idle_expires_at ? Date.parse(t.idle_expires_at) : Infinity;
  const endsAt = Math.min(idle, Date.parse(t.expires_at));
  if (!Number.isFinite(endsAt)) { timer = setTimeout(() => watchIdle(chat), 5 * 60 * 1000); return; }
  const warnIn = endsAt - WARN_MS - Date.now();
  if (warnIn > 0) { timer = setTimeout(() => watchIdle(chat), warnIn); return; }
  showWarning({ canStay: idle <= Date.parse(t.expires_at), onStay: async () => { await chat.keepAlive(); hideWarning(); watchIdle(chat); } });
}
```

Call `watchIdle(chat)` after `start()` and after every `send()`. The other SDKs expose the same `status()` and `keepAlive()`, with times as `Date` (iOS), epoch milliseconds (Android, React Native) or `DateTime` (Flutter).
